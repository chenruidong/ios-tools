import CoreGraphics
import Foundation

/// Display zoom presets optimizing remote Mac legibility on iPhone and iPad.
public enum DisplayScaleMode: String, CaseIterable, Codable, Sendable {
    /// Device-optimized readable font size (~13pt native macOS text on iPad/iPhone).
    case readable
    /// Extra-large comfortable reading scale (~17.5pt text).
    case largeText
    /// Fills the entire device screen with zero black letterbox bars.
    case fill
    /// Fits the entire Mac desktop into view.
    case fit

    public var title: String {
        switch self {
        case .readable: return "Readable"
        case .largeText: return "Large Text"
        case .fill: return "Fill Screen"
        case .fit: return "Fit Whole Screen"
        }
    }

    public var shortLabel: String {
        switch self {
        case .readable: return "Readable"
        case .largeText: return "Large"
        case .fill: return "Fill"
        case .fit: return "Fit"
        }
    }

    public var systemImage: String {
        switch self {
        case .readable: return "textformat.size"
        case .largeText: return "textformat.size.larger"
        case .fill: return "rectangle.arrowtriangle.2.outward"
        case .fit: return "viewfinder"
        }
    }
}

/// Pure viewport geometry calculations for scaling a remote Mac framebuffer cleanly onto iPhone/iPad.
public enum DisplayViewportMath {
    /// Estimates whether the remote framebuffer is HiDPI 2x (e.g. 3840x2160 or 4096x2304) vs 1x logical pixels.
    public static func estimatedBackingScale(for remoteSize: CGSize) -> CGFloat {
        (remoteSize.width >= 3000 || remoteSize.height >= 1800) ? 2.0 : 1.0
    }

    /// Scale at which the entire remote desktop fits inside `viewportSize`.
    public static func fitScale(remoteSize: CGSize, viewportSize: CGSize) -> CGFloat {
        guard remoteSize.width > 0, remoteSize.height > 0,
              viewportSize.width > 0, viewportSize.height > 0 else { return 1.0 }
        return min(viewportSize.width / remoteSize.width, viewportSize.height / remoteSize.height)
    }

    /// Scale at which the remote desktop fills `viewportSize` with no black bars.
    public static func fillScale(remoteSize: CGSize, viewportSize: CGSize) -> CGFloat {
        guard remoteSize.width > 0, remoteSize.height > 0,
              viewportSize.width > 0, viewportSize.height > 0 else { return 1.0 }
        return max(viewportSize.width / remoteSize.width, viewportSize.height / remoteSize.height)
    }

    /// Maximum comfortable zoom scale (6x fit or at least 4x native logical).
    public static func maxZoomScale(remoteSize: CGSize, viewportSize: CGSize) -> CGFloat {
        let fit = fitScale(remoteSize: remoteSize, viewportSize: viewportSize)
        return max(fit * 6.0, 4.0)
    }

    /// Computes the target `UIScrollView.zoomScale` for a given `DisplayScaleMode` and device class.
    public static func targetScale(
        mode: DisplayScaleMode,
        remoteSize: CGSize,
        viewportSize: CGSize,
        isCompactPhone: Bool
    ) -> CGFloat {
        let fit = fitScale(remoteSize: remoteSize, viewportSize: viewportSize)
        let fill = fillScale(remoteSize: remoteSize, viewportSize: viewportSize)
        let maxScale = maxZoomScale(remoteSize: remoteSize, viewportSize: viewportSize)
        let backing = estimatedBackingScale(for: remoteSize)

        let raw: CGFloat
        switch mode {
        case .fit:
            raw = fit
        case .fill:
            raw = fill
        case .readable:
            // Target ~13pt macOS text on iPad (1.0 pt/logical-px) and slightly larger ~14pt on iPhone (1.1 pt/logical-px).
            let readableNative = (isCompactPhone ? 1.10 : 1.00) / backing
            raw = max(fit, readableNative)
        case .largeText:
            // Target ~17.5pt macOS text for effortless reading from a distance.
            let largeNative = (isCompactPhone ? 1.45 : 1.35) / backing
            raw = max(fill, largeNative)
        }

        return max(fit, min(maxScale, raw))
    }

    /// Computes the initial top-center scroll offset so the menu bar & active center windows are immediately visible.
    public static func initialContentOffset(
        remoteSize: CGSize,
        zoomScale: CGFloat,
        viewportSize: CGSize
    ) -> CGPoint {
        let scaledW = remoteSize.width * zoomScale
        let scaledH = remoteSize.height * zoomScale
        let offsetX = max(0, (scaledW - viewportSize.width) * 0.5)
        // Bias toward top-center (20% down) so the macOS menu bar & main center window are immediately in view.
        let offsetY = max(0, (scaledH - viewportSize.height) * 0.20)
        return CGPoint(x: offsetX, y: offsetY)
    }
}

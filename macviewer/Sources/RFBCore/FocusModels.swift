import CoreGraphics
import Foundation

// MARK: - Companion Wire Models (shared between iOS app and optional Mac companion)

public struct CompanionCapabilities: Codable, Equatable, Sendable {
    public let accessibilityTrusted: Bool
    public let supportsWindowFocus: Bool
    public let supportsTextExtraction: Bool
    public let supportsPTY: Bool
    public let supportsWindowControls: Bool
    public let supportsScreenLock: Bool

    public init(
        accessibilityTrusted: Bool,
        supportsWindowFocus: Bool,
        supportsTextExtraction: Bool,
        supportsPTY: Bool = false,
        supportsWindowControls: Bool = false,
        supportsScreenLock: Bool = false
    ) {
        self.accessibilityTrusted = accessibilityTrusted
        self.supportsWindowFocus = supportsWindowFocus
        self.supportsTextExtraction = supportsTextExtraction
        self.supportsPTY = supportsPTY
        self.supportsWindowControls = supportsWindowControls
        self.supportsScreenLock = supportsScreenLock
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        accessibilityTrusted = try c.decode(Bool.self, forKey: .accessibilityTrusted)
        supportsWindowFocus = try c.decode(Bool.self, forKey: .supportsWindowFocus)
        supportsTextExtraction = try c.decode(Bool.self, forKey: .supportsTextExtraction)
        supportsPTY = try c.decodeIfPresent(Bool.self, forKey: .supportsPTY) ?? false
        supportsWindowControls = try c.decodeIfPresent(Bool.self, forKey: .supportsWindowControls) ?? false
        supportsScreenLock = try c.decodeIfPresent(Bool.self, forKey: .supportsScreenLock) ?? false
    }
}

public struct ScreenLockResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let error: String?

    public init(ok: Bool, error: String? = nil) {
        self.ok = ok
        self.error = error
    }
}

public struct CompanionStatus: Codable, Equatable, Sendable {
    public let ok: Bool
    public let version: String
    public let sessionID: String
    public let hostName: String
    public let screenLocked: Bool
    public let capabilities: CompanionCapabilities

    public init(
        ok: Bool = true,
        version: String,
        sessionID: String,
        hostName: String,
        screenLocked: Bool = false,
        capabilities: CompanionCapabilities
    ) {
        self.ok = ok
        self.version = version
        self.sessionID = sessionID
        self.hostName = hostName
        self.screenLocked = screenLocked
        self.capabilities = capabilities
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? true
        version = try c.decode(String.self, forKey: .version)
        sessionID = try c.decode(String.self, forKey: .sessionID)
        hostName = try c.decode(String.self, forKey: .hostName)
        screenLocked = try c.decodeIfPresent(Bool.self, forKey: .screenLocked) ?? false
        capabilities = try c.decode(CompanionCapabilities.self, forKey: .capabilities)
    }
}

public struct DesktopDisplayInfo: Codable, Equatable, Sendable {
    public let id: UInt32
    public let bounds: CGRect
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let isMain: Bool

    public init(id: UInt32, bounds: CGRect, pixelWidth: Int, pixelHeight: Int, isMain: Bool) {
        self.id = id
        self.bounds = bounds
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.isMain = isMain
    }
}

public struct RemoteWindowInfo: Codable, Identifiable, Equatable, Hashable, Sendable {
    public let id: UInt32 // CGWindowID
    public let pid: Int32
    public let bundleID: String?
    public let appName: String
    public let title: String
    public let bounds: CGRect // macOS global screen points (top-left origin of main display)
    public let zIndex: Int
    public let isFocused: Bool
    public let canRaise: Bool

    public init(
        id: UInt32,
        pid: Int32,
        bundleID: String?,
        appName: String,
        title: String,
        bounds: CGRect,
        zIndex: Int,
        isFocused: Bool,
        canRaise: Bool = true
    ) {
        self.id = id
        self.pid = pid
        self.bundleID = bundleID
        self.appName = appName
        self.title = title
        self.bounds = bounds
        self.zIndex = zIndex
        self.isFocused = isFocused
        self.canRaise = canRaise
    }

    public var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? appName : trimmed
    }

    public var prefersCodeReader: Bool {
        ReaderPresentationKind.infer(appName: appName, bundleID: bundleID, text: "") == .code
    }

    public var isTerminalApp: Bool {
        TerminalAppDetector.isTerminal(appName: appName, bundleID: bundleID)
    }
}

public enum TerminalAppDetector {
    private static let terminalBundlePrefixes = [
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "com.mitchellh.ghostty",
        "dev.warp.Warp-Stable",
        "net.kovidgoyal.kitty",
        "org.alacritty",
        "com.github.wez.wezterm"
    ]

    private static let terminalAppNames: Set<String> = [
        "terminal", "iterm2", "iterm", "ghostty", "warp", "kitty", "alacritty", "wezterm"
    ]

    public static func isTerminal(appName: String, bundleID: String?) -> Bool {
        if let bundleID {
            for prefix in terminalBundlePrefixes where bundleID.hasPrefix(prefix) {
                return true
            }
        }
        return terminalAppNames.contains(appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }
}

public enum TerminalBufferCleaner {
    /// Trims empty viewport padding rows below the active prompt and bounds line count
    /// so live iPhone terminal rendering stays fast and anchored to the active prompt.
    public static func clean(_ raw: String, maxLines: Int = 260) -> String {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var lines = normalized.components(separatedBy: "\n")

        // Drop trailing blank padding rows emitted by terminal viewports
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
            lines.removeLast()
        }
        // Drop leading blank padding rows
        while let first = lines.first, first.trimmingCharacters(in: .whitespaces).isEmpty {
            lines.removeFirst()
        }
        if lines.count > maxLines {
            lines = Array(lines.suffix(maxLines))
        }
        return lines.joined(separator: "\n")
    }
}

public struct DesktopSnapshot: Codable, Equatable, Sendable {
    public let sessionID: String
    public let revision: UInt64
    public let screenLocked: Bool
    public let displays: [DesktopDisplayInfo]
    public let windows: [RemoteWindowInfo]
    public let capabilities: CompanionCapabilities

    public init(
        sessionID: String,
        revision: UInt64,
        screenLocked: Bool = false,
        displays: [DesktopDisplayInfo],
        windows: [RemoteWindowInfo],
        capabilities: CompanionCapabilities
    ) {
        self.sessionID = sessionID
        self.revision = revision
        self.screenLocked = screenLocked
        self.displays = displays
        self.windows = windows
        self.capabilities = capabilities
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = try c.decode(String.self, forKey: .sessionID)
        revision = try c.decode(UInt64.self, forKey: .revision)
        screenLocked = try c.decodeIfPresent(Bool.self, forKey: .screenLocked) ?? false
        displays = try c.decode([DesktopDisplayInfo].self, forKey: .displays)
        windows = try c.decode([RemoteWindowInfo].self, forKey: .windows)
        capabilities = try c.decode(CompanionCapabilities.self, forKey: .capabilities)
    }
}

public struct FocusWindowResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let window: RemoteWindowInfo?
    public let message: String?

    public init(ok: Bool, window: RemoteWindowInfo?, message: String? = nil) {
        self.ok = ok
        self.window = window
        self.message = message
    }
}

public enum ReaderContentSource: String, Codable, Equatable, Sendable {
    case accessibility
    case visionOCR

    public var badgeLabel: String {
        switch self {
        case .accessibility: return "Live AX"
        case .visionOCR: return "Vision OCR"
        }
    }
}

public enum ReaderPresentationKind: String, Codable, Equatable, Sendable {
    case document
    case code

    private static let codeBundlePrefixes = [
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "com.mitchellh.ghostty",
        "dev.warp.Warp-Stable",
        "com.microsoft.VSCode",
        "com.todesktop.230313mzl4w4u92", // Cursor
        "com.apple.dt.Xcode",
        "net.kovidgoyal.kitty",
        "org.alacritty",
        "com.github.wez.wezterm",
        "com.jetbrains."
    ]

    private static let codeAppNames: Set<String> = [
        "terminal", "iterm2", "iterm", "ghostty", "warp", "kitty", "alacritty", "wezterm",
        "code", "visual studio code", "cursor", "xcode", "zed", "windsurf"
    ]

    public static func infer(appName: String, bundleID: String?, text: String) -> ReaderPresentationKind {
        if let bundleID {
            for prefix in codeBundlePrefixes where bundleID.hasPrefix(prefix) {
                return .code
            }
        }
        if codeAppNames.contains(appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) {
            return .code
        }
        // Heuristic for OCR fallback without app metadata
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        guard lines.count >= 3 else { return .document }
        var codeSignals = 0
        for line in lines.prefix(24) {
            let s = line.trimmingCharacters(in: .whitespaces)
            if s.hasPrefix("$ ") || s.hasPrefix("% ") || s.hasPrefix("> ") ||
                s.contains("func ") || s.contains("def ") || s.contains("import ") ||
                s.contains("->") || s.contains("===") || s.contains("/{") ||
                s.hasPrefix("at ") || s.contains("error:") || s.contains("warning:") {
                codeSignals += 1
            }
        }
        return codeSignals >= 2 ? .code : .document
    }
}

public struct ReadWindowResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let windowID: UInt32?
    public let appName: String
    public let title: String
    public let source: ReaderContentSource
    public let kind: ReaderPresentationKind
    public let text: String
    public let truncated: Bool
    public let capturedAt: Date
    public let message: String?

    public init(
        ok: Bool,
        windowID: UInt32?,
        appName: String,
        title: String,
        source: ReaderContentSource,
        kind: ReaderPresentationKind,
        text: String,
        truncated: Bool = false,
        capturedAt: Date = Date(),
        message: String? = nil
    ) {
        self.ok = ok
        self.windowID = windowID
        self.appName = appName
        self.title = title
        self.source = source
        self.kind = kind
        self.text = text
        self.truncated = truncated
        self.capturedAt = capturedAt
        self.message = message
    }
}

public struct InputFocusResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let isTextInput: Bool
    public let isSecure: Bool
    public let role: String?
    public let subrole: String?
    public let appName: String?
    public let elementBounds: CGRect?
    public let message: String?

    public init(
        ok: Bool,
        isTextInput: Bool,
        isSecure: Bool = false,
        role: String? = nil,
        subrole: String? = nil,
        appName: String? = nil,
        elementBounds: CGRect? = nil,
        message: String? = nil
    ) {
        self.ok = ok
        self.isTextInput = isTextInput
        self.isSecure = isSecure
        self.role = role
        self.subrole = subrole
        self.appName = appName
        self.elementBounds = elementBounds
        self.message = message
    }
}

public enum InputFocusClassifier {
    /// Determines whether an inspected macOS Accessibility element represents an editable text/password
    /// input that should automatically bring up the iOS/iPadOS keyboard when clicked.
    public static func isEditableTextInput(
        role: String?,
        subrole: String?,
        isEnabled: Bool,
        isValueSettable: Bool,
        isEditable: Bool?,
        isTerminalApp: Bool
    ) -> (isTextInput: Bool, isSecure: Bool) {
        guard isEnabled, let role, !role.isEmpty else {
            return (false, false)
        }
        let sub = subrole ?? ""
        let isSecure = (sub == "AXSecureTextField")

        switch role {
        case "AXTextField", "AXSearchField", "AXComboBox":
            return (true, isSecure)
        case "AXTextArea":
            if isValueSettable || isEditable == true || isTerminalApp {
                return (true, isSecure)
            }
            return (false, false)
        case "AXWebArea", "AXGroup", "AXGenericElement", "AXStaticText":
            if isEditable == true {
                return (true, isSecure)
            }
            return (false, false)
        default:
            if isSecure {
                return (true, true)
            }
            if isEditable == true && isValueSettable {
                return (true, false)
            }
            return (false, false)
        }
    }
}

// MARK: - Coordinate Mapping (Mac Points <-> RFB Framebuffer Pixels)

public enum DesktopCoordinateMap {
    public static func unifiedDesktopBounds(
        displays: [DesktopDisplayInfo],
        framebufferSize: CGSize
    ) -> CGRect? {
        guard framebufferSize.width > 0, framebufferSize.height > 0 else { return nil }
        let desktopBounds: CGRect
        if displays.isEmpty {
            let backing = DisplayViewportMath.estimatedBackingScale(for: framebufferSize)
            desktopBounds = CGRect(
                x: 0,
                y: 0,
                width: framebufferSize.width / backing,
                height: framebufferSize.height / backing
            )
        } else if displays.count == 1 {
            desktopBounds = displays[0].bounds
        } else {
            let unionBounds = displays.reduce(displays[0].bounds) { $0.union($1.bounds) }
            if let main = displays.first(where: { $0.isMain }) ?? displays.first {
                let mainAspect = main.bounds.width / max(1, main.bounds.height)
                let unionAspect = unionBounds.width / max(1, unionBounds.height)
                let fbAspect = framebufferSize.width / max(1, framebufferSize.height)
                desktopBounds = abs(fbAspect - mainAspect) <= abs(fbAspect - unionAspect)
                    ? main.bounds
                    : unionBounds
            } else {
                desktopBounds = unionBounds
            }
        }
        guard desktopBounds.width > 0, desktopBounds.height > 0 else { return nil }
        return desktopBounds
    }

    /// Returns the ratio of RFB framebuffer pixels per macOS logical point (e.g. 2.0 on Retina, 1.0 on 1x displays).
    public static func framebufferBackingScale(
        displays: [DesktopDisplayInfo],
        framebufferSize: CGSize
    ) -> CGFloat {
        guard framebufferSize.width > 0, framebufferSize.height > 0,
              let desktopBounds = unifiedDesktopBounds(displays: displays, framebufferSize: framebufferSize),
              desktopBounds.height > 0 else {
            return DisplayViewportMath.estimatedBackingScale(for: framebufferSize)
        }
        let scale = framebufferSize.height / desktopBounds.height
        return max(0.5, min(4.0, scale))
    }

    /// Maps an RFB framebuffer pixel coordinate back into macOS global desktop points.
    public static func desktopPoint(
        forFramebufferPoint point: CGPoint,
        displays: [DesktopDisplayInfo],
        framebufferSize: CGSize
    ) -> CGPoint? {
        guard let desktopBounds = unifiedDesktopBounds(displays: displays, framebufferSize: framebufferSize) else {
            return nil
        }
        let x = desktopBounds.minX + (point.x / framebufferSize.width) * desktopBounds.width
        let y = desktopBounds.minY + (point.y / framebufferSize.height) * desktopBounds.height
        return CGPoint(x: x, y: y)
    }

    /// Maps a macOS global screen rectangle (points, top-left origin of main display)
    /// into RFB framebuffer pixel coordinates.
    public static func framebufferRect(
        for windowBounds: CGRect,
        displays: [DesktopDisplayInfo],
        framebufferSize: CGSize
    ) -> CGRect? {
        guard framebufferSize.width > 0, framebufferSize.height > 0,
              windowBounds.width > 0, windowBounds.height > 0,
              let desktopBounds = unifiedDesktopBounds(displays: displays, framebufferSize: framebufferSize) else {
            return nil
        }

        let scaleX = framebufferSize.width / desktopBounds.width
        let scaleY = framebufferSize.height / desktopBounds.height

        let raw = CGRect(
            x: (windowBounds.minX - desktopBounds.minX) * scaleX,
            y: (windowBounds.minY - desktopBounds.minY) * scaleY,
            width: windowBounds.width * scaleX,
            height: windowBounds.height * scaleY
        )

        let fbBounds = CGRect(origin: .zero, size: framebufferSize)
        let clamped = raw.intersection(fbBounds)
        guard !clamped.isNull, clamped.width >= 16, clamped.height >= 16 else { return nil }
        return clamped
    }

    /// Hit-tests which front-most companion window contains a framebuffer pixel tap point.
    public static func hitTestWindow(
        atFramebufferPoint point: CGPoint,
        windows: [RemoteWindowInfo],
        displays: [DesktopDisplayInfo],
        framebufferSize: CGSize
    ) -> RemoteWindowInfo? {
        let sorted = windows.sorted { $0.zIndex < $1.zIndex }
        for window in sorted {
            if let rect = framebufferRect(for: window.bounds, displays: displays, framebufferSize: framebufferSize),
               rect.contains(point) {
                return window
            }
        }
        return nil
    }
}

// MARK: - Window Framing Viewport Math

public struct ViewportPlacement: Equatable, Sendable {
    public let zoomScale: CGFloat
    public let contentOffset: CGPoint

    public init(zoomScale: CGFloat, contentOffset: CGPoint) {
        self.zoomScale = zoomScale
        self.contentOffset = contentOffset
    }
}

public enum WindowViewportMath {
    /// Computes an ideal zoom scale and scroll offset to frame `targetRect` (in framebuffer pixels)
    /// cleanly inside `viewportSize`, prioritizing reading legibility while eliminating horizontal hunting.
    public static func placement(
        forTargetRect targetRect: CGRect,
        remoteSize: CGSize,
        viewportSize: CGSize,
        bottomChromeInset: CGFloat = 0,
        isCompactPhone: Bool = true
    ) -> ViewportPlacement {
        let fit = DisplayViewportMath.fitScale(remoteSize: remoteSize, viewportSize: viewportSize)
        let maxScale = DisplayViewportMath.maxZoomScale(remoteSize: remoteSize, viewportSize: viewportSize)
        let usableHeight = max(140, viewportSize.height - bottomChromeInset)

        // Fit the window width cleanly across the phone screen (with tiny 4pt breathing margin),
        // without exceeding readable max or zooming out past desktop fit.
        let widthFitScale = max(40, viewportSize.width - 8) / max(1, targetRect.width)
        let heightFitScale = max(80, usableHeight - 16) / max(1, targetRect.height)

        let desiredScale: CGFloat
        if isCompactPhone {
            // Prefer width-fit so text lines span edge-to-edge cleanly on iPhone;
            // if a window is very narrow/tall, don't zoom absurdly past largeText scale.
            let largeCap = DisplayViewportMath.targetScale(
                mode: .largeText,
                remoteSize: remoteSize,
                viewportSize: viewportSize,
                isCompactPhone: true
            )
            desiredScale = min(max(widthFitScale, fit), max(largeCap, widthFitScale * 0.95))
        } else {
            desiredScale = min(widthFitScale, heightFitScale)
        }

        let zoom = max(fit, min(maxScale, desiredScale))

        // Align top-left/center of target window cleanly inside the visible area above bottom chrome.
        let scaledRemoteW = remoteSize.width * zoom
        let scaledRemoteH = remoteSize.height * zoom
        let targetCenterX = targetRect.midX * zoom
        let targetTopY = targetRect.minY * zoom

        let rawOffsetX: CGFloat
        if targetRect.width * zoom <= viewportSize.width {
            rawOffsetX = targetCenterX - viewportSize.width * 0.5
        } else {
            rawOffsetX = targetRect.minX * zoom
        }

        let rawOffsetY: CGFloat
        if targetRect.height * zoom <= usableHeight {
            rawOffsetY = targetRect.midY * zoom - usableHeight * 0.5
        } else {
            // Bias near top of window so title bar & leading content are immediately visible.
            rawOffsetY = targetTopY - 8
        }

        let maxOffsetX = max(0, scaledRemoteW - viewportSize.width)
        let maxOffsetY = max(0, scaledRemoteH - usableHeight)

        return ViewportPlacement(
            zoomScale: zoom,
            contentOffset: CGPoint(
                x: max(0, min(maxOffsetX, rawOffsetX)),
                y: max(0, min(maxOffsetY, rawOffsetY))
            )
        )
    }

    /// Computes a smart crop rectangle around a tapped point when no companion window bounds are available.
    public static func smartTapRegion(
        around point: CGPoint,
        remoteSize: CGSize
    ) -> CGRect {
        guard remoteSize.width > 0, remoteSize.height > 0 else { return .zero }
        let backing = DisplayViewportMath.estimatedBackingScale(for: remoteSize)
        // Roughly one desktop window column (~760x640 logical pt)
        let cropW = min(remoteSize.width, 760 * backing)
        let cropH = min(remoteSize.height, 640 * backing)
        let x = max(0, min(remoteSize.width - cropW, point.x - cropW * 0.5))
        let y = max(0, min(remoteSize.height - cropH, point.y - cropH * 0.45))
        return CGRect(x: x, y: y, width: cropW, height: cropH)
    }
}

// MARK: - OCR Text Block Reconstruction

public struct RecognizedTextFragment: Equatable, Sendable {
    public let text: String
    /// Normalized bounding box in top-left origin coordinates (`0...1` for x, y, width, height).
    public let normalizedRect: CGRect

    public init(text: String, normalizedRect: CGRect) {
        self.text = text
        self.normalizedRect = normalizedRect
    }
}

public enum TextBlockFormatter {
    private typealias Fragment = RecognizedTextFragment

    // Require repeated, vertically concurrent text on both sides of a gutter.
    // A paragraph indent or a single split heading cannot establish a pane.
    private static func readingPane(_ input: [Fragment]) -> [Fragment] {
        guard input.count >= 4 else { return input }
        let heights = input.map(\.normalizedRect.height).sorted()
        let h = max(0.005, heights[heights.count / 2])
        // A tight crop can start or end in the middle of a paragraph. Keep
        // edge rows that continue a nearby column at normal line spacing.
        let top = min(0.055, 2 * h)
        let bottom = 1 - min(0.04, 1.5 * h)
        let interior = input.filter { $0.normalizedRect.midY > top && $0.normalizedRect.midY < bottom }
        guard interior.count >= 3 else { return input }
        var body = input.filter { item in
            let r = item.normalizedRect
            if r.midY > top && r.midY < bottom { return true }
            return interior.contains {
                let neighbor = $0.normalizedRect
                return abs(r.minX - neighbor.minX) < 0.015 && abs(r.midY - neighbor.midY) < 1.8 * h
                    && r.height >= 0.85 * h
            }
        }

        // A floating corner card can cross an otherwise continuous gutter.
        // Multiple stacked labels can overlap underlying text. For a single
        // label, require a horizontal gap from other text in the same band.
        let corner = body.filter { $0.normalizedRect.minX > 0.68 }
        let card = bounds(corner)
        if !corner.isEmpty, card.maxY < 0.22, card.height < 0.16 {
            let neighbors = body.filter {
                let r = $0.normalizedRect
                return r.minX < card.minX && r.maxY > card.minY - h && r.minY < card.maxY + h
            }
            if card.height > 1.8 * h || (!neighbors.isEmpty && bounds(neighbors).maxX + 0.035 < card.minX) {
                body.removeAll { $0.normalizedRect.minX >= card.minX }
            }
        }

        // Compute horizontal column gutters using interior rows, ignoring any single wide
        // bottom input/toolbar element so it cannot merge a sidebar and main pane together.
        let columnCandidates = body.filter { !($0.normalizedRect.minY > 0.88 && $0.normalizedRect.width > 0.45) }
        let sorted = (columnCandidates.count >= 4 ? columnCandidates : body).sorted { $0.normalizedRect.minX < $1.normalizedRect.minX }
        var columns: [[Fragment]] = []
        var right: CGFloat = -1
        for item in sorted {
            if columns.isEmpty || item.normalizedRect.minX - right > 0.018 { columns.append([]) }
            columns[columns.count - 1].append(item)
            right = max(right, item.normalizedRect.maxX)
        }
        func bounds(_ items: [Fragment]) -> CGRect {
            items.reduce(CGRect.null) { $0.union($1.normalizedRect) }
        }
        func richness(_ items: [Fragment]) -> Double {
            let rect = bounds(items)
            let volume = items.reduce(0.0) { sum, item in
                let length = Double(item.text.count)
                return sum + length * (item.text.contains(" ") ? 1.5 : 1)
            }
            return volume * (0.15 + rect.width) * (0.5 + rect.height)
        }
        guard columns.count > 1,
              let main = columns.map({ ($0, richness($0)) }).max(by: { $0.1 < $1.1 })?.0,
              bounds(main).height > 2 * h, bounds(main).width > 0.22 else { return body }
        let area = bounds(main)
        return columns.flatMap { column -> [Fragment] in
            let r = bounds(column)
            let overlap = min(area.maxY, r.maxY) - max(area.minY, r.minY)
            if column.allSatisfy({ startsListItem($0.text + " ") }) { return column }
            if r == area || overlap < h || r.height < 2 * h { return column }
            return []
        }
    }

    private static func startsListItem(_ text: String) -> Bool {
        text.hasPrefix("•") || text.hasPrefix("- ") || text.hasPrefix("* ")
            || (text.first?.isNumber == true && text.drop(while: { $0.isNumber }).hasPrefix(". "))
    }

    /// Reconstructs clean reading-order text from Vision OCR fragments (top-to-bottom, left-to-right).
    public static func format(
        fragments: [RecognizedTextFragment],
        kind: ReaderPresentationKind
    ) -> String {
        let cleaned = fragments.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !cleaned.isEmpty else { return "" }

        // Group fragments into visual lines using vertical midpoint overlap.
        let sortedByY = readingPane(cleaned).sorted { lhs, rhs in
            if abs(lhs.normalizedRect.midY - rhs.normalizedRect.midY) > 0.0001 {
                return lhs.normalizedRect.midY < rhs.normalizedRect.midY
            }
            return lhs.normalizedRect.minX < rhs.normalizedRect.minX
        }

        var lines: [[RecognizedTextFragment]] = []
        for frag in sortedByY {
            if let lastIdx = lines.indices.last {
                let refRect = lines[lastIdx][0].normalizedRect
                let lineTolerance = max(0.008, min(refRect.height, frag.normalizedRect.height) * 0.6)
                if abs(frag.normalizedRect.midY - refRect.midY) <= lineTolerance {
                    lines[lastIdx].append(frag)
                    continue
                }
            }
            lines.append([frag])
        }

        var renderedLines: [(text: String, rect: CGRect)] = []
        for line in lines {
            let ordered = line.sorted { $0.normalizedRect.minX < $1.normalizedRect.minX }
            var combined = ""
            var unionRect = ordered[0].normalizedRect
            for (idx, item) in ordered.enumerated() {
                if idx > 0 {
                    let prev = ordered[idx - 1].normalizedRect
                    let gap = item.normalizedRect.minX - prev.maxX
                    combined += (kind == .code && gap > 0.06) ? "  " : " "
                }
                combined += item.text.trimmingCharacters(in: .whitespaces)
                unionRect = unionRect.union(item.normalizedRect)
            }
            renderedLines.append((combined, unionRect))
        }

        if kind == .code {
            let origin = renderedLines.map(\.rect.minX).min() ?? 0
            let pitches = renderedLines.filter { $0.text.count >= 4 }
                .map { $0.rect.width / CGFloat($0.text.count) }.sorted()
            let pitch = pitches.isEmpty ? 0.01 : max(0.001, pitches[pitches.count / 2])
            return renderedLines.map { line in
                let spaces = min(80, Int(((line.rect.minX - origin) / pitch).rounded()))
                return String(repeating: " ", count: spaces) + line.text
            }.joined(separator: "\n")
        }

        // Document mode: use line spacing and type size to distinguish blocks.
        let avgHeight = renderedLines.map(\.rect.height).reduce(0, +) / CGFloat(max(1, renderedLines.count))
        var paragraphs: [String] = []
        var current = ""

        for (idx, line) in renderedLines.enumerated() {
            if idx == 0 {
                current = line.text
                continue
            }
            let prev = renderedLines[idx - 1]
            let verticalGap = line.rect.minY - prev.rect.maxY
            let heading = max(prev.rect.height, line.rect.height) > avgHeight * 1.15
            let isParagraphBreak = verticalGap > avgHeight * 0.55 || startsListItem(line.text) || heading

            if isParagraphBreak {
                paragraphs.append(current)
                current = line.text
            } else if current.hasSuffix("-") && !current.hasSuffix(" -") {
                current = String(current.dropLast()) + line.text
            } else {
                current += " " + line.text
            }
        }
        if !current.isEmpty {
            paragraphs.append(current)
        }
        return paragraphs.joined(separator: "\n\n")
    }
}

// MARK: - Accessibility DOM Chunk Assembler (shared & unit-tested)

public struct AXTextChunk: Equatable, Sendable {
    public let path: [Int]
    public let block: [Int]?
    public let role: String
    public let frame: CGRect
    public let text: String

    public init(path: [Int], block: [Int]?, role: String, frame: CGRect, text: String) {
        self.path = path
        self.block = block
        self.role = role
        self.frame = frame
        self.text = text
    }
}

public enum AXTextAssembler {
    /// Reconstructs clean, readable paragraphs, headings, and lists from ordered macOS Accessibility text chunks,
    /// joining inline bold/code/link spans without breaking every styled word onto its own line.
    public static func assemble(_ ordered: [AXTextChunk], kind: ReaderPresentationKind) -> String {
        let filtered = ordered.filter {
            let trimmed = $0.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return !trimmed.isEmpty && trimmed != "(opens in external browser)"
        }
        guard !filtered.isEmpty else { return "" }
        if kind == .code {
            return filtered.map(\.text).joined(separator: "\n").trimmingCharacters(in: .newlines)
        }

        let closingPunct: Set<Character> = [")", "]", "}", ",", ".", ":", ";", "!", "?", "/"]
        let openingPunct: Set<Character> = ["(", "[", "{", "/", "—", "–", "•"]
        var output = ""
        var prev: AXTextChunk?

        for chunk in filtered {
            let text = chunk.text
            if let p = prev {
                let sameBlock = (chunk.block != nil && chunk.block == p.block)
                let bothHaveFrames = p.frame.height > 2 && chunk.frame.height > 2
                let lineH = bothHaveFrames ? max(12, min(p.frame.height, chunk.frame.height)) : 18
                let yMidDiff = abs(chunk.frame.midY - p.frame.midY)
                let yGap = chunk.frame.minY - p.frame.maxY
                let sameVisualLine = bothHaveFrames && yMidDiff <= lineH * 0.72 && chunk.frame.minX >= p.frame.minX - 6

                let trimmedP = p.text.trimmingCharacters(in: .newlines)
                let trimmedC = text.trimmingCharacters(in: .newlines)
                let prevEndsSpace = trimmedP.hasSuffix(" ")
                let prevEndsOpen = trimmedP.last.map { openingPunct.contains($0) } ?? false
                let currStartsSpace = trimmedC.hasPrefix(" ")
                let currStartsClose = trimmedC.first.map { closingPunct.contains($0) } ?? false
                let prevWasBullet = trimmedP == "•" || trimmedP == "-" || trimmedP == "*"
                    || (trimmedP.hasSuffix(".") && trimmedP.dropLast().allSatisfy(\.isNumber))
                let currStartsBullet = trimmedC.hasPrefix("•") || trimmedC.hasPrefix("- ") || trimmedC.hasPrefix("* ")
                    || (trimmedC.first?.isNumber == true && trimmedC.drop(while: \.isNumber).hasPrefix("."))
                let isTurnHeader = trimmedC == "You said" || trimmedC == "Agent said" || trimmedP == "You said" || trimmedP == "Agent said"

                let wrappedInlineContinuation = (!currStartsBullet && !isTurnHeader)
                    && (prevEndsSpace || prevEndsOpen || currStartsSpace || currStartsClose || prevWasBullet)
                    && (!bothHaveFrames || (yGap >= -lineH && yGap <= lineH * 0.9))

                let isInline = !isTurnHeader && (sameBlock || sameVisualLine || wrappedInlineContinuation)

                if isInline {
                    let alreadySpaced = output.hasSuffix(" ") || currStartsSpace || prevEndsOpen || currStartsClose
                    output += alreadySpaced ? text : (" " + text)
                } else {
                    let bigGap = bothHaveFrames && yGap > lineH * 0.85
                    let isHeading = chunk.role == "AXHeading" || p.role == "AXHeading"
                    output += (bigGap || isHeading || isTurnHeader) ? "\n\n" : "\n"
                    output += String(text.drop(while: { $0 == " " || $0 == "\t" }))
                }
            } else {
                output = String(text.drop(while: { $0 == " " || $0 == "\t" }))
            }
            prev = chunk
        }

        let cleaned = output
            .replacingOccurrences(of: " ():", with: ":")
            .replacingOccurrences(of: " ()", with: "")
            .replacingOccurrences(of: "\n\n\n+", with: "\n\n", options: .regularExpression)
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Companion Endpoint Resolution

public enum CompanionEndpointResolver {
    public static let defaultPort: UInt16 = 8848

    /// Resolves the Companion HTTPS base URL for a Mac host profile.
    /// Tailscale Serve TLS certificates require a `.ts.net` FQDN (never raw IP or bare short name).
    public static func resolveBaseURL(
        rfbHost: String,
        companionHost: String,
        companionPort: UInt16
    ) -> URL? {
        let explicit = companionHost.trimmingCharacters(in: .whitespacesAndNewlines)
        if !explicit.isEmpty {
            if explicit.hasPrefix("https://") || explicit.hasPrefix("http://") {
                return URL(string: explicit.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
            }
            return URL(string: "https://\(explicit):\(companionPort)")
        }

        let trimmedHost = rfbHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty else { return nil }
        // Auto-derive HTTPS companion URL when the user entered a Tailscale MagicDNS FQDN or localhost.
        if trimmedHost.lowercased().hasSuffix(".ts.net") {
            return URL(string: "https://\(trimmedHost):\(companionPort)")
        }
        if trimmedHost == "127.0.0.1" || trimmedHost.lowercased() == "localhost" {
            return URL(string: "http://127.0.0.1:\(companionPort)")
        }
        return nil
    }
}

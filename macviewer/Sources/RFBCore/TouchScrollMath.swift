import CoreGraphics
import Foundation

/// Accumulates touch drag deltas into discrete RFB scroll wheel steps with gentle axis stabilization
/// so vertical 1-finger scrolling in Mac apps doesn't drift horizontally on minor finger wobble.
public struct TouchScrollStepAccumulator: Sendable {
    public let verticalThreshold: CGFloat
    public let horizontalThreshold: CGFloat
    public let axisDominanceRatio: CGFloat

    private var remainderY: CGFloat = 0
    private var remainderX: CGFloat = 0

    public init(
        verticalThreshold: CGFloat = 14,
        horizontalThreshold: CGFloat = 18,
        axisDominanceRatio: CGFloat = 2.2
    ) {
        self.verticalThreshold = max(4, verticalThreshold)
        self.horizontalThreshold = max(4, horizontalThreshold)
        self.axisDominanceRatio = max(1.0, axisDominanceRatio)
    }

    public mutating func reset() {
        remainderX = 0
        remainderY = 0
    }

    /// Consumes a gesture delta `(dx, dy)` and returns discrete `(verticalSteps, horizontalSteps)`.
    /// Positive `dy` (finger dragging down) emits positive `verticalSteps` (natural scrolling).
    public mutating func consume(dx: CGFloat, dy: CGFloat) -> (verticalSteps: Int, horizontalSteps: Int) {
        let absX = abs(dx)
        let absY = abs(dy)

        let suppressX = absY >= absX * axisDominanceRatio && absY > 0.5
        let suppressY = absX >= absY * axisDominanceRatio && absX > 0.5

        if !suppressY {
            remainderY += dy
        }
        if !suppressX {
            remainderX += dx
        }

        var vSteps = 0
        while abs(remainderY) >= verticalThreshold {
            if remainderY > 0 {
                vSteps += 1
                remainderY -= verticalThreshold
            } else {
                vSteps -= 1
                remainderY += verticalThreshold
            }
        }

        var hSteps = 0
        while abs(remainderX) >= horizontalThreshold {
            if remainderX > 0 {
                hSteps += 1
                remainderX -= horizontalThreshold
            } else {
                hSteps -= 1
                remainderX += horizontalThreshold
            }
        }

        return (vSteps, hSteps)
    }
}

/// Pure geometry helpers for tapping the dark margin outside the remote Mac screen
/// to reveal a floating Close Connection button.
public enum OutsideCloseOverlayMath {
    /// Returns true when a tap in `screenView` coordinates falls outside the Mac display frame
    /// (or when no remote frame has been received yet).
    public static func isOutsideRemoteScreen(
        localPoint: CGPoint,
        remoteSize: CGSize,
        edgeTolerance: CGFloat = 8
    ) -> Bool {
        guard remoteSize.width > 0, remoteSize.height > 0 else {
            return true
        }
        return localPoint.x < -edgeTolerance
            || localPoint.y < -edgeTolerance
            || localPoint.x > remoteSize.width + edgeTolerance
            || localPoint.y > remoteSize.height + edgeTolerance
    }

    /// Computes a clamped center point inside the viewport so the floating Close button appears
    /// right where the user tapped in black space without clipping behind edges, notch, or bottom dock.
    public static func clampedCenter(
        tapPoint: CGPoint,
        viewportSize: CGSize,
        buttonSize: CGSize,
        topSafeMargin: CGFloat,
        bottomChromeInset: CGFloat,
        horizontalMargin: CGFloat = 16
    ) -> CGPoint {
        let halfW = buttonSize.width * 0.5
        let halfH = buttonSize.height * 0.5

        let minX = min(viewportSize.width * 0.5, horizontalMargin + halfW)
        let maxX = max(viewportSize.width * 0.5, viewportSize.width - horizontalMargin - halfW)
        let clampedX = max(minX, min(maxX, tapPoint.x))

        let minY = min(viewportSize.height * 0.5, topSafeMargin + halfH)
        let maxY = max(minY, viewportSize.height - bottomChromeInset - 14 - halfH)
        let clampedY = max(minY, min(maxY, tapPoint.y))

        return CGPoint(x: clampedX, y: clampedY)
    }
}

import CoreGraphics
import Foundation

/// User-tunable scroll gain multiplier relative to calibrated 1:1 physical screen movement.
public enum ScrollSpeedPreset: Double, CaseIterable, Codable, Sendable {
    case gentle = 0.75
    case matchScreen = 1.0
    case fast = 1.5
    case turbo = 2.0

    public var shortLabel: String {
        switch self {
        case .gentle: return "0.75×"
        case .matchScreen: return "1×"
        case .fast: return "1.5×"
        case .turbo: return "2×"
        }
    }

    public var descriptionText: String {
        switch self {
        case .gentle: return "Fine precision scrolling"
        case .matchScreen: return "Matches finger movement on screen (1:1 mm)"
        case .fast: return "Faster scrolling for long pages & docs"
        case .turbo: return "Rapid scrolling for long logs & timelines"
        }
    }
}

/// Accumulates touch drag deltas into discrete RFB scroll wheel steps scaled to match
/// physical finger travel on screen (mm-for-mm) across zoom levels and Retina/1x displays.
///
/// Geometry:
/// - `screenView` displays the remote framebuffer (`remoteSize` px) at `zoomScale` iOS pt per fb px.
/// - One macOS logical point spans `effectiveScale = zoomScale * remoteBackingScale` iOS pt on glass.
/// - Dragging `dy` iOS pt crosses `dyMacPt = dy / effectiveScale` macOS logical points on screen.
/// - Emitting 1 RFB wheel notch per `macPointsPerVerticalStep` macOS points keeps scrolled app content
///   tracking 1:1 with the fingertip regardless of device PPI, zoom level, or HiDPI backing scale.
public struct TouchScrollStepAccumulator: Sendable {
    /// Mac logical points of visual screen movement required to emit 1 vertical RFB scroll notch at 1.0× speed.
    /// Calibrated to ~6.0 macOS pt/notch to compensate for macOS HID low-velocity wheel attenuation so
    /// slow and moderate 1-finger drags track 1:1 in mm on screen.
    public static let defaultOneFingerMacPointsPerVerticalStep: CGFloat = 6.0
    public static let defaultOneFingerMacPointsPerHorizontalStep: CGFloat = 8.0

    public let macPointsPerVerticalStep: CGFloat
    public let macPointsPerHorizontalStep: CGFloat
    public let axisDominanceRatio: CGFloat

    private var remainderY: CGFloat = 0
    private var remainderX: CGFloat = 0

    public init(
        macPointsPerVerticalStep: CGFloat = defaultOneFingerMacPointsPerVerticalStep,
        macPointsPerHorizontalStep: CGFloat = defaultOneFingerMacPointsPerHorizontalStep,
        axisDominanceRatio: CGFloat = 2.2
    ) {
        self.macPointsPerVerticalStep = max(2, macPointsPerVerticalStep)
        self.macPointsPerHorizontalStep = max(2, macPointsPerHorizontalStep)
        self.axisDominanceRatio = max(1.0, axisDominanceRatio)
    }

    public mutating func reset() {
        remainderX = 0
        remainderY = 0
    }

    /// Consumes a gesture delta `(dx, dy)` in **iOS screen points** and converts it to remote macOS
    /// logical points using the live `zoomScale` and `remoteBackingScale`, returning discrete RFB steps.
    /// Positive `dy` (finger dragging down) emits positive `verticalSteps` (natural scrolling).
    public mutating func consumeViewDelta(
        dx: CGFloat,
        dy: CGFloat,
        zoomScale: CGFloat,
        remoteBackingScale: CGFloat,
        speedMultiplier: CGFloat = 1.0
    ) -> (verticalSteps: Int, horizontalSteps: Int) {
        let effectiveScale = max(0.15, min(6.0, zoomScale * max(0.5, remoteBackingScale)))
        let gain = max(0.25, min(4.0, speedMultiplier))
        let macDX = (dx / effectiveScale) * gain
        let macDY = (dy / effectiveScale) * gain
        return consumeMacPointDelta(dx: macDX, dy: macDY)
    }

    /// Consumes a delta already expressed in remote macOS logical points.
    public mutating func consumeMacPointDelta(dx: CGFloat, dy: CGFloat) -> (verticalSteps: Int, horizontalSteps: Int) {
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
        while abs(remainderY) >= macPointsPerVerticalStep {
            if remainderY > 0 {
                vSteps += 1
                remainderY -= macPointsPerVerticalStep
            } else {
                vSteps -= 1
                remainderY += macPointsPerVerticalStep
            }
        }

        var hSteps = 0
        while abs(remainderX) >= macPointsPerHorizontalStep {
            if remainderX > 0 {
                hSteps += 1
                remainderX -= macPointsPerHorizontalStep
            } else {
                hSteps -= 1
                remainderX += macPointsPerHorizontalStep
            }
        }

        return (vSteps, hSteps)
    }
}

/// Pure exponential-decay inertial glide model for 1-finger flick scrolling.
public struct TouchScrollMomentum: Sendable {
    public static let minLaunchSpeed: CGFloat = 260   // iOS pt/s
    public static let maxLaunchSpeed: CGFloat = 4800  // iOS pt/s
    public static let stopSpeed: CGFloat = 45         // iOS pt/s
    public static let decayTau: CGFloat = 0.16        // seconds (~0.5–0.7s crisp iOS glide)
    public static let maxDuration: CGFloat = 0.75     // seconds

    public private(set) var isActive: Bool = false
    public private(set) var velocityX: CGFloat = 0
    public private(set) var velocityY: CGFloat = 0
    public private(set) var anchorRemotePoint: CGPoint = .zero
    private var elapsed: CGFloat = 0

    public init() {}

    @discardableResult
    public mutating func start(
        velocityX rawVX: CGFloat,
        velocityY rawVY: CGFloat,
        anchorRemotePoint: CGPoint,
        axisDominanceRatio: CGFloat = 2.2
    ) -> Bool {
        let speed = hypot(rawVX, rawVY)
        guard speed >= Self.minLaunchSpeed else {
            stop()
            return false
        }
        let clampScale = speed > Self.maxLaunchSpeed ? (Self.maxLaunchSpeed / speed) : 1.0
        var vx = rawVX * clampScale
        var vy = rawVY * clampScale

        if abs(vy) >= abs(vx) * axisDominanceRatio {
            vx = 0
        } else if abs(vx) >= abs(vy) * axisDominanceRatio {
            vy = 0
        }

        self.velocityX = vx
        self.velocityY = vy
        self.anchorRemotePoint = anchorRemotePoint
        self.elapsed = 0
        self.isActive = true
        return true
    }

    public mutating func stop() {
        isActive = false
        velocityX = 0
        velocityY = 0
        elapsed = 0
    }

    /// Advances the inertial glide by `dt` seconds and returns the iOS screen-point delta `(dx, dy)`
    /// for this frame, or `nil` when momentum has settled.
    public mutating func step(dt rawDT: CGFloat) -> (dx: CGFloat, dy: CGFloat)? {
        guard isActive else { return nil }
        let dt = max(0.001, min(0.05, rawDT))
        elapsed += dt

        let dx = velocityX * dt
        let dy = velocityY * dt

        let decay = exp(-dt / Self.decayTau)
        velocityX *= decay
        velocityY *= decay

        if elapsed >= Self.maxDuration || hypot(velocityX, velocityY) < Self.stopSpeed {
            stop()
        }
        return (dx, dy)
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

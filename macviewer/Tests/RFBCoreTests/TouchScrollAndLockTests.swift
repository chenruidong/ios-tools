import CoreGraphics
import Foundation
import XCTest
#if os(iOS)
import UIKit
#endif
@testable import RFBCore

final class TouchScrollAndLockTests: XCTestCase {
    func testTouchScrollAccumulatorScalesWithZoomAndBackingScaleToMatchScreenMM() {
        var acc = TouchScrollStepAccumulator(
            macPointsPerVerticalStep: 6.0,
            macPointsPerHorizontalStep: 8.0,
            axisDominanceRatio: 2.2
        )

        // At zoomScale = 0.5, Retina 2x -> effectiveScale = 1.0 (1 iOS pt = 1 macOS pt).
        // Dragging 60 iOS pt down with 4pt horizontal jitter -> 10 natural vertical steps, 0 horizontal.
        let s1 = acc.consumeViewDelta(dx: 4, dy: 60, zoomScale: 0.5, remoteBackingScale: 2.0, speedMultiplier: 1.0)
        XCTAssertEqual(s1.verticalSteps, 10)
        XCTAssertEqual(s1.horizontalSteps, 0)

        // Zoomed out 2x further (zoomScale = 0.25, Retina 2x -> effectiveScale = 0.5):
        // Same 60 iOS pt finger motion covers 120 macOS pt on screen -> 20 vertical steps (2x gain, 1:1 mm!).
        acc.reset()
        let s2 = acc.consumeViewDelta(dx: 0, dy: 60, zoomScale: 0.25, remoteBackingScale: 2.0, speedMultiplier: 1.0)
        XCTAssertEqual(s2.verticalSteps, 20)

        // Dragging finger up at 1.5x speed preset emits 1.5x steps in negative direction.
        acc.reset()
        let s3 = acc.consumeViewDelta(dx: 2, dy: -60, zoomScale: 0.5, remoteBackingScale: 2.0, speedMultiplier: 1.5)
        XCTAssertEqual(s3.verticalSteps, -15)
        XCTAssertEqual(s3.horizontalSteps, 0)

        // Deliberate horizontal swipe with tiny vertical wobble -> horizontal steps, 0 vertical.
        acc.reset()
        let s4 = acc.consumeViewDelta(dx: -40, dy: 3, zoomScale: 0.5, remoteBackingScale: 2.0, speedMultiplier: 1.0)
        XCTAssertEqual(s4.verticalSteps, 0)
        XCTAssertEqual(s4.horizontalSteps, -5)
    }

    func testTouchScrollMomentumAndFramebufferBackingScaleAndBatchedRFBScroll() {
        // Exact Retina 4.5K iMac backing scale from display metadata
        let imacDisplay = DesktopDisplayInfo(
            id: 1,
            bounds: CGRect(x: 0, y: 0, width: 2240, height: 1260),
            pixelWidth: 4480,
            pixelHeight: 2520,
            isMain: true
        )
        XCTAssertEqual(
            DesktopCoordinateMap.framebufferBackingScale(displays: [imacDisplay], framebufferSize: CGSize(width: 4480, height: 2520)),
            2.0,
            accuracy: 0.001
        )
        XCTAssertEqual(
            DesktopCoordinateMap.framebufferBackingScale(displays: [], framebufferSize: CGSize(width: 1440, height: 900)),
            1.0,
            accuracy: 0.001
        )

        // Momentum ignores gentle lifts below threshold
        var mom = TouchScrollMomentum()
        XCTAssertFalse(mom.start(velocityX: 20, velocityY: 120, anchorRemotePoint: CGPoint(x: 400, y: 300)))
        XCTAssertFalse(mom.isActive)

        // Fast vertical flick starts, suppresses small horizontal wobble, decays smoothly, and stops
        XCTAssertTrue(mom.start(velocityX: 60, velocityY: -1400, anchorRemotePoint: CGPoint(x: 400, y: 300)))
        XCTAssertEqual(mom.velocityX, 0, accuracy: 0.001)
        var totalDY: CGFloat = 0
        var frames = 0
        while let delta = mom.step(dt: 1.0 / 60.0) {
            totalDY += delta.dy
            frames += 1
            if frames > 120 { break }
        }
        XCTAssertFalse(mom.isActive)
        XCTAssertGreaterThan(frames, 10)
        XCTAssertLessThan(totalDY, -120)

        // Batched RFB scroll encoding packs 24 steps cleanly into 24 * 12 = 288 bytes (no 12-step truncation)
        let batch = RFBClient.encodeScrollEvents(
            x: 500,
            y: 400,
            desktopWidth: 1440,
            desktopHeight: 900,
            verticalSteps: -24,
            horizontalSteps: 0
        )
        XCTAssertEqual(batch.count, 24 * 12)
        XCTAssertEqual(batch[0], 5) // PointerEvent
        XCTAssertEqual(batch[1], RFBMouseButton.scrollDown.rawValue)
        XCTAssertEqual(batch[6], 5)
        XCTAssertEqual(batch[7], 0)
    }

    func testOutsideCloseOverlayDetectsBlackMarginsAndClampsButtonSafely() {
        let remoteSize = CGSize(width: 1440, height: 900)

        // Inside Mac desktop frame -> not outside
        XCTAssertFalse(OutsideCloseOverlayMath.isOutsideRemoteScreen(localPoint: CGPoint(x: 500, y: 300), remoteSize: remoteSize))
        XCTAssertFalse(OutsideCloseOverlayMath.isOutsideRemoteScreen(localPoint: CGPoint(x: -4, y: 100), remoteSize: remoteSize))

        // Tapping black margin above or left of Mac screen -> outside
        XCTAssertTrue(OutsideCloseOverlayMath.isOutsideRemoteScreen(localPoint: CGPoint(x: 400, y: -60), remoteSize: remoteSize))
        XCTAssertTrue(OutsideCloseOverlayMath.isOutsideRemoteScreen(localPoint: CGPoint(x: -40, y: 200), remoteSize: remoteSize))
        XCTAssertTrue(OutsideCloseOverlayMath.isOutsideRemoteScreen(localPoint: CGPoint(x: 1500, y: 200), remoteSize: remoteSize))
        XCTAssertTrue(OutsideCloseOverlayMath.isOutsideRemoteScreen(localPoint: CGPoint(x: 50, y: 50), remoteSize: .zero))

        // Clamping near top-left corner and near bottom dock keeps full button visible
        let viewport = CGSize(width: 393, height: 852)
        let btnSize = CGSize(width: 158, height: 44)

        let topLeft = OutsideCloseOverlayMath.clampedCenter(
            tapPoint: CGPoint(x: 10, y: 12),
            viewportSize: viewport,
            buttonSize: btnSize,
            topSafeMargin: 54,
            bottomChromeInset: 132
        )
        XCTAssertEqual(topLeft.x, 16 + 79, accuracy: 0.01)
        XCTAssertEqual(topLeft.y, 54 + 22, accuracy: 0.01)

        let bottomRight = OutsideCloseOverlayMath.clampedCenter(
            tapPoint: CGPoint(x: 390, y: 840),
            viewportSize: viewport,
            buttonSize: btnSize,
            topSafeMargin: 54,
            bottomChromeInset: 132
        )
        XCTAssertEqual(bottomRight.x, 393 - 16 - 79, accuracy: 0.01)
        XCTAssertEqual(bottomRight.y, 852 - 132 - 14 - 22, accuracy: 0.01)

        // Centered tap in black area stays right where tapped
        let middle = OutsideCloseOverlayMath.clampedCenter(
            tapPoint: CGPoint(x: 180, y: 150),
            viewportSize: viewport,
            buttonSize: btnSize,
            topSafeMargin: 54,
            bottomChromeInset: 132
        )
        XCTAssertEqual(middle.x, 180, accuracy: 0.01)
        XCTAssertEqual(middle.y, 150, accuracy: 0.01)
    }

    func testLockScreenRFBKeyEventEncodingAndCapabilitiesBackwardsCompatibility() throws {
        XCTAssertEqual(RFBClient.lockScreenShortcut.modifiers, [RFBKeysym.controlLeft, RFBKeysym.commandLeft])
        XCTAssertEqual(RFBClient.lockScreenShortcut.keysym, 0x0071)

        let cmdDown = RFBClient.encodeKeyEvent(keysym: RFBKeysym.commandLeft, down: true)
        XCTAssertEqual(cmdDown, Data([4, 1, 0, 0, 0x00, 0x00, 0xFF, 0xEB]))

        let qUp = RFBClient.encodeKeyEvent(keysym: 0x0071, down: false)
        XCTAssertEqual(qUp, Data([4, 0, 0, 0, 0x00, 0x00, 0x00, 0x71]))

        let legacyJSON = #"{"accessibilityTrusted":true,"supportsWindowFocus":true,"supportsTextExtraction":true,"supportsPTY":true,"supportsWindowControls":true}"#
        let legacyCaps = try JSONDecoder().decode(CompanionCapabilities.self, from: Data(legacyJSON.utf8))
        XCTAssertFalse(legacyCaps.supportsScreenLock)

        let lockResp = ScreenLockResponse(ok: true)
        let encoded = try JSONEncoder().encode(lockResp)
        let decoded = try JSONDecoder().decode(ScreenLockResponse.self, from: encoded)
        XCTAssertEqual(decoded, lockResp)
    }

    #if os(iOS)
    @MainActor
    func testRemoteDesktopContainerSwitchesOneFingerScrollPanAndDragCleanly() {
        let container = RemoteDesktopContainerView(frame: CGRect(x: 0, y: 0, width: 393, height: 852))

        container.setInteractionMode(.scroll)
        XCTAssertTrue(container.isOneFingerScrollEnabledForTesting)
        XCTAssertFalse(container.isTwoFingerScrollEnabledForTesting)
        XCTAssertFalse(container.isMouseDragEnabledForTesting)
        XCTAssertEqual(container.scrollViewPanMinTouchesForTesting, 2)

        container.setInteractionMode(.pan)
        XCTAssertFalse(container.isOneFingerScrollEnabledForTesting)
        XCTAssertTrue(container.isTwoFingerScrollEnabledForTesting)
        XCTAssertFalse(container.isMouseDragEnabledForTesting)
        XCTAssertEqual(container.scrollViewPanMinTouchesForTesting, 1)

        container.setInteractionMode(.mouseDrag)
        XCTAssertFalse(container.isOneFingerScrollEnabledForTesting)
        XCTAssertFalse(container.isTwoFingerScrollEnabledForTesting)
        XCTAssertTrue(container.isMouseDragEnabledForTesting)
        XCTAssertEqual(container.scrollViewPanMinTouchesForTesting, 2)

        XCTAssertEqual(TouchInteractionMode.scroll.nextMode, .pan)
        XCTAssertEqual(TouchInteractionMode.pan.nextMode, .mouseDrag)
        XCTAssertEqual(TouchInteractionMode.mouseDrag.nextMode, .scroll)
    }
    #endif
}

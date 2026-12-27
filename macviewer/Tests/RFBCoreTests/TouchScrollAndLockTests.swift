import CoreGraphics
import Foundation
import XCTest
#if os(iOS)
import UIKit
#endif
@testable import RFBCore

final class TouchScrollAndLockTests: XCTestCase {
    func testTouchScrollAccumulatorEmitsNaturalVerticalStepsAndSuppressesHorizontalJitter() {
        var acc = TouchScrollStepAccumulator(verticalThreshold: 14, horizontalThreshold: 18, axisDominanceRatio: 2.2)

        // Finger drags down by 30pt with 4pt accidental horizontal wobble -> 2 natural scroll steps down, 0 horizontal
        let s1 = acc.consume(dx: 4, dy: 30)
        XCTAssertEqual(s1.verticalSteps, 2)
        XCTAssertEqual(s1.horizontalSteps, 0)

        // Remainder (2pt) + 12pt more -> 1 more vertical step
        let s2 = acc.consume(dx: -3, dy: 12)
        XCTAssertEqual(s2.verticalSteps, 1)
        XCTAssertEqual(s2.horizontalSteps, 0)

        // Finger drags up (negative dy) -> negative vertical steps
        let s3 = acc.consume(dx: 2, dy: -28)
        XCTAssertEqual(s3.verticalSteps, -2)
        XCTAssertEqual(s3.horizontalSteps, 0)

        // Deliberate horizontal swipe with tiny vertical wobble -> horizontal steps, 0 vertical
        acc.reset()
        let s4 = acc.consume(dx: -38, dy: 3)
        XCTAssertEqual(s4.verticalSteps, 0)
        XCTAssertEqual(s4.horizontalSteps, -2)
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

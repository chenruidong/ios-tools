import CoreGraphics
import XCTest
@testable import RFBCore

final class FocusCoreTests: XCTestCase {
    func testMacOSScreenSharingModifierKeysyms() {
        // Apple screensharingd maps Super_L (0xFFEB) -> Command, Meta_L (0xFFE7) -> Option, Control_L (0xFFE3) -> Control.
        XCTAssertEqual(RFBKeysym.commandLeft, 0xFFEB)
        XCTAssertEqual(RFBKeysym.optionLeft, 0xFFE7)
        XCTAssertEqual(RFBKeysym.controlLeft, 0xFFE3)
        XCTAssertEqual(RFBKeysym.grave, 0x0060)
    }

    func testDesktopCoordinateMapSingleRetinaDisplay() {
        let displays = [
            DesktopDisplayInfo(
                id: 1,
                bounds: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                pixelWidth: 3840,
                pixelHeight: 2160,
                isMain: true
            )
        ]
        let winBounds = CGRect(x: 100, y: 200, width: 600, height: 400)
        let fbRect = DesktopCoordinateMap.framebufferRect(
            for: winBounds,
            displays: displays,
            framebufferSize: CGSize(width: 3840, height: 2160)
        )
        XCTAssertEqual(fbRect, CGRect(x: 200, y: 400, width: 1200, height: 800))
    }

    func testDesktopCoordinateMapHitTestRespectsZOrder() {
        let displays = [
            DesktopDisplayInfo(id: 1, bounds: CGRect(x: 0, y: 0, width: 1440, height: 900), pixelWidth: 1440, pixelHeight: 900, isMain: true)
        ]
        let back = RemoteWindowInfo(
            id: 10, pid: 100, bundleID: "com.apple.Terminal", appName: "Terminal", title: "zsh",
            bounds: CGRect(x: 100, y: 100, width: 800, height: 600), zIndex: 2, isFocused: false
        )
        let front = RemoteWindowInfo(
            id: 20, pid: 200, bundleID: "com.apple.Notes", appName: "Notes", title: "Plan",
            bounds: CGRect(x: 300, y: 200, width: 400, height: 300), zIndex: 0, isFocused: true
        )

        let hitFront = DesktopCoordinateMap.hitTestWindow(
            atFramebufferPoint: CGPoint(x: 400, y: 300),
            windows: [back, front],
            displays: displays,
            framebufferSize: CGSize(width: 1440, height: 900)
        )
        XCTAssertEqual(hitFront?.id, 20)

        let hitBack = DesktopCoordinateMap.hitTestWindow(
            atFramebufferPoint: CGPoint(x: 150, y: 150),
            windows: [back, front],
            displays: displays,
            framebufferSize: CGSize(width: 1440, height: 900)
        )
        XCTAssertEqual(hitBack?.id, 10)
    }

    func testWindowViewportPlacementFramesWindowEdgeToEdgeOnPhone() {
        let target = CGRect(x: 780, y: 200, width: 540, height: 440)
        let placement = WindowViewportMath.placement(
            forTargetRect: target,
            remoteSize: CGSize(width: 1440, height: 900),
            viewportSize: CGSize(width: 393, height: 852),
            bottomChromeInset: 88,
            isCompactPhone: true
        )

        // Should zoom comfortably beyond desktop fit (~0.273) to ~0.71 to frame the 540px window across 393pt width.
        XCTAssertGreaterThan(placement.zoomScale, 0.65)
        XCTAssertLessThan(placement.zoomScale, 0.85)
        XCTAssertGreaterThan(placement.contentOffset.x, 450)
    }

    func testTextBlockFormatterReconstructsReadingOrderAndParagraphs() {
        let fragments = [
            RecognizedTextFragment(text: "second line", normalizedRect: CGRect(x: 0.1, y: 0.14, width: 0.4, height: 0.03)),
            RecognizedTextFragment(text: "world", normalizedRect: CGRect(x: 0.35, y: 0.10, width: 0.2, height: 0.03)),
            RecognizedTextFragment(text: "Hello", normalizedRect: CGRect(x: 0.1, y: 0.10, width: 0.2, height: 0.03)),
            RecognizedTextFragment(text: "New paragraph", normalizedRect: CGRect(x: 0.1, y: 0.30, width: 0.5, height: 0.03))
        ]

        let doc = TextBlockFormatter.format(fragments: fragments, kind: .document)
        XCTAssertEqual(doc, "Hello world second line\n\nNew paragraph")

        let code = TextBlockFormatter.format(fragments: fragments, kind: .code)
        XCTAssertEqual(code, "Hello world\nsecond line\nNew paragraph")
    }

    func testCompanionEndpointResolution() {
        XCTAssertEqual(
            CompanionEndpointResolver.resolveBaseURL(rfbHost: "my-mac.tail1234.ts.net", companionHost: "", companionPort: 8848)?.absoluteString,
            "https://my-mac.tail1234.ts.net:8848"
        )
        // Raw IP without explicit FQDN must not fabricate a broken HTTPS URL
        XCTAssertNil(
            CompanionEndpointResolver.resolveBaseURL(rfbHost: "100.64.0.12", companionHost: "", companionPort: 8848)
        )
        XCTAssertEqual(
            CompanionEndpointResolver.resolveBaseURL(rfbHost: "100.64.0.12", companionHost: "my-mac.tail1234.ts.net", companionPort: 8848)?.absoluteString,
            "https://my-mac.tail1234.ts.net:8848"
        )
        XCTAssertEqual(
            CompanionEndpointResolver.resolveBaseURL(rfbHost: "127.0.0.1", companionHost: "", companionPort: 8848)?.absoluteString,
            "http://127.0.0.1:8848"
        )
    }

    func testReaderPresentationKindInference() {
        XCTAssertEqual(ReaderPresentationKind.infer(appName: "Terminal", bundleID: "com.apple.Terminal", text: "hello"), .code)
        XCTAssertEqual(ReaderPresentationKind.infer(appName: "Safari", bundleID: "com.apple.Safari", text: "An article paragraph."), .document)
        XCTAssertEqual(
            ReaderPresentationKind.infer(appName: "Unknown", bundleID: nil, text: "$ swift test\nimport Foundation\nfunc run() -> Bool"),
            .code
        )
    }

    func testCompanionStatusScreenLockedDecodingAndBackwardsCompatibility() throws {
        let locked = CompanionStatus(
            version: "1.0.0",
            sessionID: "s1",
            hostName: "Mac",
            screenLocked: true,
            capabilities: CompanionCapabilities(accessibilityTrusted: true, supportsWindowFocus: true, supportsTextExtraction: true)
        )
        let data = try JSONEncoder().encode(locked)
        let decoded = try JSONDecoder().decode(CompanionStatus.self, from: data)
        XCTAssertTrue(decoded.screenLocked)

        // Legacy payload without screenLocked key must default to false
        let legacyJSON = #"{"ok":true,"version":"1.0.0","sessionID":"s0","hostName":"Mac","capabilities":{"accessibilityTrusted":false,"supportsWindowFocus":false,"supportsTextExtraction":false}}"#
        let legacyDecoded = try JSONDecoder().decode(CompanionStatus.self, from: Data(legacyJSON.utf8))
        XCTAssertFalse(legacyDecoded.screenLocked)
    }
}

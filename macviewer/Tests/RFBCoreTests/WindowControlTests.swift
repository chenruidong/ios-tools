import CoreGraphics
import XCTest
@testable import RFBCore

final class WindowControlTests: XCTestCase {
    func testRankerPrioritizesDialogButtonsAndDeduplicates() {
        let close = WindowControlInfo(
            id: "chrome:close",
            title: "Close",
            role: "AXCloseButton",
            category: .windowChrome,
            bounds: CGRect(x: 20, y: 40, width: 14, height: 14),
            isDestructive: true
        )
        let toolbar = WindowControlInfo(
            id: "ax:0.1",
            title: "Reload",
            role: "AXButton",
            category: .toolbar,
            bounds: CGRect(x: 120, y: 40, width: 28, height: 24)
        )
        let dialogPrimary = WindowControlInfo(
            id: "ax:1.0",
            title: "Restart Now",
            role: "AXButton",
            category: .dialog,
            bounds: CGRect(x: 400, y: 240, width: 100, height: 28),
            isPrimary: true
        )
        let dialogDup = WindowControlInfo(
            id: "ax:1.0.0",
            title: "Restart Now",
            role: "AXButton",
            category: .dialog,
            bounds: CGRect(x: 402, y: 241, width: 96, height: 26),
            isPrimary: true
        )
        let unlabeled = WindowControlInfo(
            id: "ax:2.0",
            title: "   ",
            role: "AXButton",
            category: .action,
            bounds: CGRect(x: 300, y: 100, width: 20, height: 20)
        )

        let ranked = WindowControlRanker.rank([toolbar, unlabeled, close, dialogPrimary, dialogDup])
        XCTAssertEqual(ranked.count, 3)
        XCTAssertEqual(ranked[0].id, "ax:1.0")
        XCTAssertEqual(ranked[1].id, "chrome:close")
        XCTAssertEqual(ranked[2].id, "ax:0.1")

        // Rail leads with chrome, then dynamic dialog + toolbar
        let rail = WindowControlRanker.railControls(from: ranked)
        XCTAssertEqual(rail.map(\.id), ["chrome:close", "ax:1.0", "ax:0.1"])
    }

    func testOverlayPillCollisionDeOverlapping() {
        let c1 = WindowControlInfo(id: "chrome:close", title: "Close", role: "AXCloseButton", category: .windowChrome, bounds: CGRect(x: 10, y: 10, width: 12, height: 12))
        let c2 = WindowControlInfo(id: "chrome:minimize", title: "Min", role: "AXMinimizeButton", category: .windowChrome, bounds: CGRect(x: 26, y: 10, width: 12, height: 12))
        let c3 = WindowControlInfo(id: "chrome:zoom", title: "Fit", role: "AXZoomButton", category: .windowChrome, bounds: CGRect(x: 42, y: 10, width: 12, height: 12))

        // Three tightly clustered traffic-light anchors on a 390pt iPhone screen
        let placements = WindowControlRanker.layoutOverlayPills(
            items: [
                (c1, CGPoint(x: 30, y: 110)),
                (c2, CGPoint(x: 38, y: 110)),
                (c3, CGPoint(x: 46, y: 110))
            ],
            safeRect: CGRect(x: 10, y: 80, width: 370, height: 500)
        )
        XCTAssertEqual(placements.count, 3)
        let rects = placements.map {
            CGRect(x: $0.center.x - $0.pillSize.width / 2, y: $0.center.y - $0.pillSize.height / 2, width: $0.pillSize.width, height: $0.pillSize.height)
        }
        XCTAssertFalse(rects[0].intersects(rects[1]))
        XCTAssertFalse(rects[1].intersects(rects[2]))
        XCTAssertFalse(rects[0].intersects(rects[2]))
    }

    func testCapabilitiesBackwardsCompatibilityForWindowControls() throws {
        let legacyJSON = #"{"accessibilityTrusted":true,"supportsWindowFocus":true,"supportsTextExtraction":true,"supportsPTY":true}"#
        let decoded = try JSONDecoder().decode(CompanionCapabilities.self, from: Data(legacyJSON.utf8))
        XCTAssertFalse(decoded.supportsWindowControls)
        XCTAssertTrue(decoded.supportsPTY)
    }

    func testIPadCapacityLimitsSupportLargerRailAndOverlayPills() {
        var controls: [WindowControlInfo] = [
            WindowControlInfo(id: "chrome:close", title: "Close", role: "AXCloseButton", category: .windowChrome, bounds: CGRect(x: 20, y: 20, width: 14, height: 14), isDestructive: true),
            WindowControlInfo(id: "chrome:minimize", title: "Min", role: "AXMinimizeButton", category: .windowChrome, bounds: CGRect(x: 40, y: 20, width: 14, height: 14)),
            WindowControlInfo(id: "chrome:zoom", title: "Fit", role: "AXZoomButton", category: .windowChrome, bounds: CGRect(x: 60, y: 20, width: 14, height: 14))
        ]
        for i in 1...10 {
            controls.append(
                WindowControlInfo(
                    id: "ax:toolbar.\(i)",
                    title: "Action \(i)",
                    role: "AXButton",
                    category: .toolbar,
                    bounds: CGRect(x: CGFloat(100 + i * 70), y: 40, width: 56, height: 24)
                )
            )
        }

        let phoneRail = WindowControlRanker.railControls(from: controls, maxDynamic: 5)
        let padRail = WindowControlRanker.railControls(from: controls, maxDynamic: 8)
        XCTAssertEqual(phoneRail.count, 3 + 5)
        XCTAssertEqual(padRail.count, 3 + 8)

        let phoneOverlay = WindowControlRanker.overlayControls(from: controls, maxCount: 7)
        let padOverlay = WindowControlRanker.overlayControls(from: controls, maxCount: 10)
        XCTAssertEqual(phoneOverlay.count, 7)
        XCTAssertEqual(padOverlay.count, 10)
    }
}

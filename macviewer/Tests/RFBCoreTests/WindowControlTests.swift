import CoreGraphics
import XCTest
#if os(iOS)
import SwiftUI
import UIKit
#endif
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

    func testInputFocusClassifierHandlesPasswordTextWebAndNonTextRoles() {
        // Password field (AXTextField + AXSecureTextField)
        let pw = InputFocusClassifier.isEditableTextInput(
            role: "AXTextField",
            subrole: "AXSecureTextField",
            isEnabled: true,
            isValueSettable: true,
            isEditable: nil,
            isTerminalApp: false
        )
        XCTAssertTrue(pw.isTextInput)
        XCTAssertTrue(pw.isSecure)

        // Standard text / search / combo fields
        XCTAssertTrue(InputFocusClassifier.isEditableTextInput(role: "AXTextField", subrole: nil, isEnabled: true, isValueSettable: true, isEditable: nil, isTerminalApp: false).isTextInput)
        XCTAssertTrue(InputFocusClassifier.isEditableTextInput(role: "AXSearchField", subrole: nil, isEnabled: true, isValueSettable: true, isEditable: nil, isTerminalApp: false).isTextInput)
        XCTAssertTrue(InputFocusClassifier.isEditableTextInput(role: "AXComboBox", subrole: nil, isEnabled: true, isValueSettable: true, isEditable: nil, isTerminalApp: false).isTextInput)

        // Disabled text field must NOT open keyboard
        XCTAssertFalse(InputFocusClassifier.isEditableTextInput(role: "AXTextField", subrole: "AXSecureTextField", isEnabled: false, isValueSettable: true, isEditable: nil, isTerminalApp: false).isTextInput)

        // Editable vs read-only AXTextArea & Terminal
        XCTAssertTrue(InputFocusClassifier.isEditableTextInput(role: "AXTextArea", subrole: nil, isEnabled: true, isValueSettable: true, isEditable: nil, isTerminalApp: false).isTextInput)
        XCTAssertTrue(InputFocusClassifier.isEditableTextInput(role: "AXTextArea", subrole: nil, isEnabled: true, isValueSettable: false, isEditable: nil, isTerminalApp: true).isTextInput)
        XCTAssertFalse(InputFocusClassifier.isEditableTextInput(role: "AXTextArea", subrole: nil, isEnabled: true, isValueSettable: false, isEditable: false, isTerminalApp: false).isTextInput)

        // Web contenteditable vs static web area
        XCTAssertTrue(InputFocusClassifier.isEditableTextInput(role: "AXWebArea", subrole: nil, isEnabled: true, isValueSettable: false, isEditable: true, isTerminalApp: false).isTextInput)
        XCTAssertFalse(InputFocusClassifier.isEditableTextInput(role: "AXWebArea", subrole: nil, isEnabled: true, isValueSettable: false, isEditable: false, isTerminalApp: false).isTextInput)

        // Non-text interactive controls must NOT open keyboard
        XCTAssertFalse(InputFocusClassifier.isEditableTextInput(role: "AXButton", subrole: nil, isEnabled: true, isValueSettable: false, isEditable: nil, isTerminalApp: false).isTextInput)
        XCTAssertFalse(InputFocusClassifier.isEditableTextInput(role: "AXCheckBox", subrole: nil, isEnabled: true, isValueSettable: true, isEditable: nil, isTerminalApp: false).isTextInput)
    }

    func testDesktopCoordinateMapRoundTripsFramebufferPointToDesktopPoint() {
        let displays = [
            DesktopDisplayInfo(id: 1, bounds: CGRect(x: 0, y: 0, width: 1440, height: 900), pixelWidth: 2880, pixelHeight: 1800, isMain: true)
        ]
        let fbSize = CGSize(width: 2880, height: 1800)
        let desktopPt = DesktopCoordinateMap.desktopPoint(
            forFramebufferPoint: CGPoint(x: 1440, y: 900),
            displays: displays,
            framebufferSize: fbSize
        )
        XCTAssertNotNil(desktopPt)
        XCTAssertEqual(desktopPt!.x, 720, accuracy: 0.5)
        XCTAssertEqual(desktopPt!.y, 450, accuracy: 0.5)
    }

    #if os(iOS)
    @MainActor
    func testKeyboardInputLifecycleTypingAndRapidToggleNoFreeze() {
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else {
            XCTFail("No UIWindowScene")
            return
        }
        let host = MacHost(name: "Studio Mac", host: "studio.tail.ts.net", port: 5900, username: "rc")
        let root = RemoteSessionView(
            host: host,
            password: "",
            isDemoPreview: true,
            initialDemoSheet: nil,
            onClose: {}
        )
        let hc = UIHostingController(rootView: root)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1032, height: 1376)
        window.rootViewController = hc
        window.makeKeyAndVisible()
        hc.view.frame = window.bounds
        hc.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))

        func findContainer(in view: UIView) -> RemoteDesktopContainerView? {
            if let c = view as? RemoteDesktopContainerView { return c }
            for sub in view.subviews {
                if let found = findContainer(in: sub) { return found }
            }
            return nil
        }

        func findKeyboardView(in view: UIView) -> RFBKeyboardInputView? {
            if let k = view as? RFBKeyboardInputView { return k }
            for sub in view.subviews {
                if let found = findKeyboardView(in: sub) { return found }
            }
            return nil
        }

        guard let container = findContainer(in: hc.view),
              let kbdView = findKeyboardView(in: container) else {
            XCTFail("Could not find RemoteDesktopContainerView or RFBKeyboardInputView")
            return
        }
        defer {
            container.setKeyboardVisible(false)
            window.isHidden = true
        }

        // 1. Responder must NOT be hidden (hidden views fail/stall responder activation on iOS/iPadOS)
        XCTAssertFalse(kbdView.isHidden)
        XCTAssertNotNil(kbdView.inputAccessoryView as? RFBKeyboardAccessoryView)

        // 2. Activate keyboard cleanly inside live SwiftUI RemoteSessionView host
        container.setKeyboardVisible(true)
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        XCTAssertTrue(container.isKeyboardInputFirstResponder)

        // 3. Verify password typing with symbols, backspace, and Return via RFBKeyboardInputView
        var capturedTexts: [(String, [UInt32])] = []
        var capturedKeys: [(UInt32, [UInt32])] = []
        kbdView.onTextInput = { text, mods in
            capturedTexts.append((text, mods))
        }
        kbdView.onKeyTap = { sym, mods in
            capturedKeys.append((sym, mods))
        }
        kbdView.insertText("P@ssw0rd!#")
        kbdView.deleteBackward()
        kbdView.insertText("\n")
        XCTAssertEqual(capturedTexts.map(\.0), ["P@ssw0rd!#", "\n"])
        XCTAssertEqual(capturedKeys.map(\.0), [RFBKeysym.backSpace])

        // 4. Simulate rapid 30fps RFB frame updates while keyboard is open (must not drop responder or stall)
        for v in UInt64(10)...UInt64(40) {
            container.updateFrame(image: nil, size: CGSize(width: 2880, height: 1800), version: v)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        XCTAssertTrue(container.isKeyboardInputFirstResponder)

        // 5. Rapid open/close toggle stress test (must never freeze or crash)
        for _ in 0..<4 {
            container.setKeyboardVisible(false)
            RunLoop.main.run(until: Date().addingTimeInterval(0.08))
            container.setKeyboardVisible(true)
            RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        }
        container.setKeyboardVisible(false)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertFalse(container.isKeyboardInputFirstResponder)
    }

    @MainActor
    func testAutoKeyboardOnTextFieldTapInDemoMode() {
        let controller = RemoteSessionController()
        controller.loadDemoPreviewFrame()
        controller.isAutoKeyboardOnTextFieldEnabled = true
        XCTAssertFalse(controller.isKeyboardVisible)

        // Tapping empty desktop wallpaper area (bottom center outside windows) should NOT open keyboard
        let wallpaperPt = CGPoint(x: controller.frameSize.width * 0.5, y: controller.frameSize.height * 0.94)
        controller.tap(at: wallpaperPt, count: 1)
        XCTAssertFalse(controller.isKeyboardVisible)

        // Tapping inside demo Notes window (right half of demo desktop) SHOULD auto-open keyboard
        let notesPt = CGPoint(x: controller.frameSize.width * 0.72, y: controller.frameSize.height * 0.35)
        controller.tap(at: notesPt, count: 1)
        XCTAssertTrue(controller.isKeyboardVisible)

        // When disabled, tapping a text window should NOT auto-open keyboard
        controller.isKeyboardVisible = false
        controller.isAutoKeyboardOnTextFieldEnabled = false
        controller.tap(at: notesPt, count: 1)
        XCTAssertFalse(controller.isKeyboardVisible)
        controller.isAutoKeyboardOnTextFieldEnabled = true
    }
    #endif
}

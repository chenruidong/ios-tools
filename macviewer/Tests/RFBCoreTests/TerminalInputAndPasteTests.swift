import CoreGraphics
import Foundation
import XCTest
#if os(iOS)
import UIKit
import UniformTypeIdentifiers
#endif
@testable import RFBCore

final class TerminalInputAndPasteTests: XCTestCase {
    func testShortCommandStaysCompactSingleLine() {
        let m = TerminalInputLayout.metrics(
            text: "ls -la",
            measuredTextHeight: 34,
            availableHeight: 760,
            isRegularWidth: true,
            isManuallyExpanded: false
        )
        XCTAssertFalse(m.isLargeWindow)
        XCTAssertFalse(m.isMultiline)
        XCTAssertFalse(m.shouldScroll)
        XCTAssertFalse(m.showExpandToggle)
        XCTAssertEqual(m.estimatedLineCount, 1)
        XCTAssertEqual(m.editorHeight, 34)
    }

    func testLongCommandAutomaticallyOpensLargerWrappedWindow() {
        let longCmd = "python3 scripts/train_model.py --dataset /Volumes/Drive1T/data --epochs 120 --batch-size 64"
        let m = TerminalInputLayout.metrics(
            text: longCmd,
            measuredTextHeight: 96,
            availableHeight: 760,
            isRegularWidth: true,
            isManuallyExpanded: false
        )
        XCTAssertTrue(m.isLargeWindow)
        XCTAssertTrue(m.isMultiline)
        XCTAssertTrue(m.showExpandToggle)
        XCTAssertFalse(m.shouldScroll)
        XCTAssertEqual(m.editorHeight, 96)
        XCTAssertGreaterThanOrEqual(m.estimatedLineCount, 4)
    }

    func testVeryLongCommandCapsAtAdaptiveCeilingAndEnablesScrolling() {
        let hugeCmd = Array(repeating: "echo step", count: 40).joined(separator: " && ")
        let padMetrics = TerminalInputLayout.metrics(
            text: hugeCmd,
            measuredTextHeight: 520,
            availableHeight: 820,
            isRegularWidth: true,
            isManuallyExpanded: false
        )
        XCTAssertTrue(padMetrics.isLargeWindow)
        XCTAssertTrue(padMetrics.shouldScroll)
        XCTAssertEqual(padMetrics.editorHeight, padMetrics.maxEditorHeight)
        XCTAssertEqual(padMetrics.maxEditorHeight, 240)

        let phoneMetrics = TerminalInputLayout.metrics(
            text: hugeCmd,
            measuredTextHeight: 520,
            availableHeight: 520,
            isRegularWidth: false,
            isManuallyExpanded: false
        )
        XCTAssertTrue(phoneMetrics.shouldScroll)
        XCTAssertEqual(phoneMetrics.editorHeight, phoneMetrics.maxEditorHeight)
        XCTAssertLessThanOrEqual(phoneMetrics.maxEditorHeight, 168)
    }

    func testManualExpandEnlargesWindowBeyondAdaptiveCeiling() {
        let multiLine = "cd ~/code/ios-tools\ngit status -sb\nswift test --package-path macviewer\nscripts/deploy.sh macviewer"
        let adaptive = TerminalInputLayout.metrics(
            text: multiLine,
            measuredTextHeight: 340,
            availableHeight: 820,
            isRegularWidth: true,
            isManuallyExpanded: false
        )
        let expanded = TerminalInputLayout.metrics(
            text: multiLine,
            measuredTextHeight: 340,
            availableHeight: 820,
            isRegularWidth: true,
            isManuallyExpanded: true
        )
        XCTAssertTrue(adaptive.isMultiline)
        XCTAssertGreaterThanOrEqual(adaptive.estimatedLineCount, 4)
        XCTAssertGreaterThan(expanded.maxEditorHeight, adaptive.maxEditorHeight)
        XCTAssertGreaterThan(expanded.editorHeight, adaptive.editorHeight)
        XCTAssertFalse(expanded.shouldScroll)
    }

    func testViewportProportionalCeilingWhenKeyboardIsOpen() {
        let longCmd = String(repeating: "a", count: 240)
        let metricsWithKeyboard = TerminalInputLayout.metrics(
            text: longCmd,
            measuredTextHeight: 400,
            availableHeight: 360,
            isRegularWidth: true,
            isManuallyExpanded: false
        )
        // 40% of 360 = 144pt, leaving >200pt for terminal output above the keyboard
        XCTAssertEqual(metricsWithKeyboard.maxEditorHeight, 144)
        XCTAssertTrue(metricsWithKeyboard.shouldScroll)
    }

    #if os(iOS)
    @MainActor
    func testClipboardTextExtractorLoadsStringsURLsAndMultiLineText() {
        let exp1 = expectation(description: "plain multiline text")
        let multiLine = "git fetch origin\ngit rebase origin/main"
        let textProvider = NSItemProvider(object: multiLine as NSString)
        XCTAssertTrue(ClipboardTextExtractor.canExtractText(from: [textProvider]))
        ClipboardTextExtractor.loadText(from: [textProvider]) { result in
            XCTAssertEqual(result, multiLine)
            exp1.fulfill()
        }

        let exp2 = expectation(description: "url string")
        let urlProvider = NSItemProvider(object: URL(string: "https://example.com/docs?q=1")! as NSURL)
        XCTAssertTrue(ClipboardTextExtractor.canExtractText(from: [urlProvider]))
        ClipboardTextExtractor.loadText(from: [urlProvider]) { result in
            XCTAssertEqual(result, "https://example.com/docs?q=1")
            exp2.fulfill()
        }

        wait(for: [exp1, exp2], timeout: 3.0)
    }

    @MainActor
    func testSecurePasteButtonViewUsesOpaqueUIPasteControlAndDeliversText() {
        let view = SecurePasteButtonView()
        XCTAssertNotNil(view.pasteConfiguration)
        XCTAssertTrue(view.pasteControl.target === view)

        var bgAlpha: CGFloat = 0
        view.pasteControl.configuration.baseBackgroundColor?.getRed(nil, green: nil, blue: nil, alpha: &bgAlpha)
        XCTAssertEqual(bgAlpha, 1.0, accuracy: 0.001, "UIPasteControl background must be opaque for iOS contrast validation")

        let exp = expectation(description: "secure paste callback")
        view.onPasteText = { text in
            XCTAssertEqual(text, "echo hello world")
            exp.fulfill()
        }
        view.paste(itemProviders: [NSItemProvider(object: "echo hello world" as NSString)])
        wait(for: [exp], timeout: 3.0)
    }

    @MainActor
    func testRFBKeyboardInputViewUsesUIPasteControlTargetWithoutPrompt() {
        let inputView = RFBKeyboardInputView()
        XCTAssertNotNil(inputView.pasteConfiguration)

        let accessory = inputView.inputAccessoryView as? RFBKeyboardAccessoryView
        XCTAssertNotNil(accessory)
        XCTAssertTrue(accessory?.pasteControl.target === inputView)

        var bgAlpha: CGFloat = 0
        accessory?.pasteControl.configuration.baseBackgroundColor?.getRed(nil, green: nil, blue: nil, alpha: &bgAlpha)
        XCTAssertEqual(bgAlpha, 1.0, accuracy: 0.001)

        let exp = expectation(description: "rfb keyboard paste callback")
        inputView.onPasteClipboard = { text in
            XCTAssertEqual(text, "sudo launchctl list")
            exp.fulfill()
        }
        inputView.paste(itemProviders: [NSItemProvider(object: "sudo launchctl list" as NSString)])
        wait(for: [exp], timeout: 3.0)
    }

    @MainActor
    func testTerminalCommandTextViewWordWrapsAndPastesWithoutAutoSubmit() {
        let tv = TerminalCommandTextView()
        XCTAssertEqual(tv.textContainer.lineBreakMode, .byWordWrapping)
        XCTAssertTrue(tv.textContainer.widthTracksTextView)
        XCTAssertNotNil(tv.pasteConfiguration)

        var submittedCount = 0
        tv.onSubmit = { submittedCount += 1 }

        tv.frame = CGRect(x: 0, y: 0, width: 320, height: 40)
        tv.layoutIfNeeded()
        let shortHeight = tv.sizeThatFits(CGSize(width: CGFloat(320), height: CGFloat.greatestFiniteMagnitude)).height

        let exp = expectation(description: "multiline paste populates text view without submit")
        let longWrapped = "python3 scripts/evaluate.py --input /Users/rc/data/run_01 --output /Users/rc/results/summary.json\necho done"
        tv.paste(itemProviders: [NSItemProvider(object: longWrapped as NSString)])

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            XCTAssertEqual(tv.text, longWrapped)
            XCTAssertEqual(submittedCount, 0, "Pasting a multi-line command must not auto-submit")
            let longHeight = tv.sizeThatFits(CGSize(width: CGFloat(320), height: CGFloat.greatestFiniteMagnitude)).height
            XCTAssertGreaterThan(longHeight, shortHeight * 2.0, "Wrapped multi-line command should grow vertically")
            exp.fulfill()
        }
        wait(for: [exp], timeout: 3.0)
    }
    #endif
}

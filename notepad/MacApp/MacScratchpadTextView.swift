import AppKit
import SwiftUI

struct MacScratchpadTextView: NSViewRepresentable {
    @Binding var text: String
    let activeNoteID: UUID
    @Binding var isFocused: Bool
    @Binding var selectedRange: NSRange
    var fontSize: CGFloat = 15
    var horizontalInset: CGFloat = 24
    var pendingSelection: NSRange?
    var focusRequestToken: UUID
    var onPendingSelectionApplied: () -> Void
    var onUserTyped: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false

        guard let textView = scrollView.documentView as? NSTextView else {
            return scrollView
        }

        textView.delegate = context.coordinator
        textView.drawsBackground = false
        textView.backgroundColor = .clear
        textView.textColor = .labelColor
        textView.insertionPointColor = NSColor(named: "AccentColor") ?? .systemOrange
        textView.font = NSFont.systemFont(ofSize: fontSize)
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.isAutomaticLinkDetectionEnabled = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainerInset = NSSize(width: horizontalInset, height: 20)
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.setAccessibilityIdentifier("scratchpadEditor")
        textView.string = text

        context.coordinator.lastNoteID = activeNoteID
        context.coordinator.lastFocusRequestToken = focusRequestToken
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? NSTextView else { return }

        let desiredInset = NSSize(width: horizontalInset, height: 20)
        if textView.textContainerInset != desiredInset {
            textView.textContainerInset = desiredInset
        }

        if textView.font?.pointSize != fontSize {
            textView.font = NSFont.systemFont(ofSize: fontSize)
        }

        let switchedNote = context.coordinator.lastNoteID != activeNoteID
        if switchedNote {
            context.coordinator.lastNoteID = activeNoteID
        }

        if textView.string != text {
            let previousRange = textView.selectedRange()
            context.coordinator.isProgrammaticUpdate = true
            textView.string = text
            if switchedNote {
                textView.undoManager?.removeAllActions()
            } else {
                let maxLen = (text as NSString).length
                let safeLoc = min(previousRange.location, maxLen)
                let safeLen = min(previousRange.length, maxLen - safeLoc)
                textView.setSelectedRange(NSRange(location: safeLoc, length: safeLen))
            }
            context.coordinator.isProgrammaticUpdate = false
        }

        if let targetRange = pendingSelection {
            let maxLen = (textView.string as NSString).length
            let safeLoc = min(max(0, targetRange.location), maxLen)
            let safeLen = min(max(0, targetRange.length), maxLen - safeLoc)
            let clamped = NSRange(location: safeLoc, length: safeLen)
            context.coordinator.isProgrammaticUpdate = true
            textView.setSelectedRange(clamped)
            textView.scrollRangeToVisible(clamped)
            context.coordinator.isProgrammaticUpdate = false
            DispatchQueue.main.async {
                self.selectedRange = clamped
                self.onPendingSelectionApplied()
            }
        }

        if context.coordinator.lastFocusRequestToken != focusRequestToken {
            context.coordinator.lastFocusRequestToken = focusRequestToken
            DispatchQueue.main.async {
                textView.window?.makeFirstResponder(textView)
            }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MacScratchpadTextView
        var isProgrammaticUpdate = false
        var lastNoteID: UUID?
        var lastFocusRequestToken: UUID?

        init(_ parent: MacScratchpadTextView) {
            self.parent = parent
        }

        func textDidBeginEditing(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            DispatchQueue.main.async {
                self.parent.isFocused = true
                self.parent.selectedRange = textView.selectedRange()
            }
        }

        func textDidEndEditing(_ notification: Notification) {
            DispatchQueue.main.async {
                self.parent.isFocused = false
            }
        }

        func textDidChange(_ notification: Notification) {
            guard !isProgrammaticUpdate, let textView = notification.object as? NSTextView else {
                return
            }
            let newText = textView.string
            let newRange = textView.selectedRange()
            DispatchQueue.main.async {
                self.parent.text = newText
                self.parent.selectedRange = newRange
                self.parent.onUserTyped()
            }
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !isProgrammaticUpdate, let textView = notification.object as? NSTextView else {
                return
            }
            let newRange = textView.selectedRange()
            let focused = (textView.window?.firstResponder === textView)
            DispatchQueue.main.async {
                if self.parent.isFocused != focused {
                    self.parent.isFocused = focused
                }
                if self.parent.selectedRange != newRange {
                    self.parent.selectedRange = newRange
                }
            }
        }
    }
}

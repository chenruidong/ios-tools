import SwiftUI
import UIKit

struct ScratchpadTextView: UIViewRepresentable {
    @Binding var text: String
    @Binding var isFocused: Bool
    @Binding var selectedRange: NSRange
    var horizontalInset: CGFloat = 16
    var bottomInset: CGFloat = 24
    var pendingSelection: NSRange?
    var onPendingSelectionApplied: () -> Void
    var onUserTyped: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> UITextView {
        let textView = UITextView()
        textView.delegate = context.coordinator
        textView.backgroundColor = .clear
        textView.textColor = .label
        textView.tintColor = UIColor(named: "AccentColor") ?? .systemOrange
        textView.font = UIFont.preferredFont(forTextStyle: .body)
        textView.adjustsFontForContentSizeCategory = true
        textView.keyboardDismissMode = .interactive
        textView.alwaysBounceVertical = true
        textView.autocorrectionType = .default
        textView.autocapitalizationType = .sentences
        textView.smartDashesType = .default
        textView.smartQuotesType = .default
        textView.textContainerInset = UIEdgeInsets(top: 16, left: horizontalInset, bottom: bottomInset, right: horizontalInset)
        textView.textContainer.lineFragmentPadding = 0
        textView.accessibilityIdentifier = "scratchpadEditor"
        textView.text = text
        return textView
    }

    func updateUIView(_ textView: UITextView, context: Context) {
        context.coordinator.parent = self

        let desiredInsets = UIEdgeInsets(top: 16, left: horizontalInset, bottom: bottomInset, right: horizontalInset)
        if textView.textContainerInset != desiredInsets {
            textView.textContainerInset = desiredInsets
        }

        if textView.text != text {
            context.coordinator.isProgrammaticUpdate = true
            textView.text = text
            context.coordinator.isProgrammaticUpdate = false
        }

        if let targetRange = pendingSelection {
            let maxLen = (textView.text as NSString).length
            let safeLoc = min(max(0, targetRange.location), maxLen)
            let safeLen = min(max(0, targetRange.length), maxLen - safeLoc)
            let clamped = NSRange(location: safeLoc, length: safeLen)
            textView.selectedRange = clamped
            textView.scrollRangeToVisible(clamped)
            DispatchQueue.main.async {
                self.selectedRange = clamped
                self.onPendingSelectionApplied()
            }
        }

        if isFocused && !textView.isFirstResponder {
            DispatchQueue.main.async {
                textView.becomeFirstResponder()
            }
        } else if !isFocused && textView.isFirstResponder {
            DispatchQueue.main.async {
                textView.resignFirstResponder()
            }
        }
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: ScratchpadTextView
        var isProgrammaticUpdate = false

        init(_ parent: ScratchpadTextView) {
            self.parent = parent
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            DispatchQueue.main.async {
                self.parent.isFocused = true
                self.parent.selectedRange = textView.selectedRange
            }
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            DispatchQueue.main.async {
                self.parent.isFocused = false
            }
        }

        func textViewDidChange(_ textView: UITextView) {
            guard !isProgrammaticUpdate else { return }
            let newText = textView.text ?? ""
            let newRange = textView.selectedRange
            DispatchQueue.main.async {
                self.parent.text = newText
                self.parent.selectedRange = newRange
                self.parent.onUserTyped()
            }
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            guard !isProgrammaticUpdate else { return }
            let newRange = textView.selectedRange
            DispatchQueue.main.async {
                if self.parent.selectedRange != newRange {
                    self.parent.selectedRange = newRange
                }
            }
        }
    }
}

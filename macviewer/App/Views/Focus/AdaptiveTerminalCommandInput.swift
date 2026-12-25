import SwiftUI
import UIKit

/// Pending paste/insertion payload routed into `TerminalCommandTextView` at the active caret.
struct TerminalCommandInsertion: Equatable {
    let id = UUID()
    let text: String
}

/// Adaptive terminal command prompt that stays compact for short commands and automatically expands
/// into a larger, framed, word-wrapped editor window when commands grow long or span multiple lines.
struct AdaptiveTerminalCommandInput: View {
    @Binding var text: String
    @Binding var isFocused: Bool
    @Binding var pendingInsertion: TerminalCommandInsertion?

    let availableHeight: CGFloat
    let isRegularWidth: Bool
    let onSubmit: () -> Void
    let onTab: () -> Void
    let onInterrupt: () -> Void
    let onHistoryUp: () -> Void
    let onHistoryDown: () -> Void

    @State private var measuredTextHeight: CGFloat = TerminalInputLayout.singleLineHeight
    @State private var isManuallyExpanded: Bool = false

    private var layout: TerminalCommandLayoutMetrics {
        TerminalInputLayout.metrics(
            text: text,
            measuredTextHeight: measuredTextHeight,
            availableHeight: availableHeight,
            isRegularWidth: isRegularWidth,
            isManuallyExpanded: isManuallyExpanded
        )
    }

    var body: some View {
        let metrics = layout

        VStack(spacing: 0) {
            if metrics.isLargeWindow {
                expandedHeader(metrics: metrics)
            }

            HStack(alignment: metrics.isLargeWindow ? .bottom : .center, spacing: 8) {
                if !metrics.isLargeWindow {
                    Text("$")
                        .font(.system(size: 16, weight: .bold, design: .monospaced))
                        .foregroundStyle(Color.green)
                }

                // Keep a single persistent UITextView identity across single-line <-> large-window transitions
                // so focus, selection, and software keyboard never flicker or drop while typing.
                TerminalCommandTextViewBridge(
                    text: $text,
                    isFocused: $isFocused,
                    pendingInsertion: $pendingInsertion,
                    targetHeight: metrics.editorHeight,
                    shouldScroll: metrics.shouldScroll,
                    onMeasuredHeightChange: { newHeight in
                        if abs(newHeight - measuredTextHeight) > 0.5 {
                            measuredTextHeight = newHeight
                        }
                    },
                    onSubmit: handleSubmit,
                    onTab: onTab,
                    onInterrupt: onInterrupt,
                    onHistoryUp: onHistoryUp,
                    onHistoryDown: onHistoryDown
                )
                .frame(height: metrics.editorHeight)
                .padding(.horizontal, metrics.isLargeWindow ? 10 : 2)
                .padding(.vertical, metrics.isLargeWindow ? 4 : 0)
                .background(
                    RoundedRectangle(cornerRadius: metrics.isLargeWindow ? 12 : 8, style: .continuous)
                        .fill(metrics.isLargeWindow ? Color(red: 0.051, green: 0.062, blue: 0.082) : Color.clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: metrics.isLargeWindow ? 12 : 8, style: .continuous)
                        .strokeBorder(
                            metrics.isLargeWindow
                                ? Color.green.opacity(isFocused ? 0.45 : 0.24)
                                : Color.clear,
                            lineWidth: metrics.isLargeWindow ? 1 : 0
                        )
                )

                if !metrics.isLargeWindow {
                    if !text.isEmpty {
                        Button {
                            clearCommand()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.subheadline)
                                .foregroundStyle(.white.opacity(0.45))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear command")
                    }

                    runButton(compact: true)
                }
            }

            if metrics.isLargeWindow {
                expandedFooter
            }
        }
        .padding(.horizontal, isRegularWidth ? 16 : 12)
        .padding(.vertical, metrics.isLargeWindow ? 10 : 8)
        .background(
            metrics.isLargeWindow
                ? Color(red: 0.078, green: 0.094, blue: 0.128)
                : Color(red: 0.08, green: 0.095, blue: 0.125)
        )
        .overlay(alignment: .top) {
            if metrics.isLargeWindow {
                Rectangle()
                    .fill(Color.green.opacity(0.28))
                    .frame(height: 1)
            }
        }
        .onChange(of: text) { _, newValue in
            if newValue.isEmpty {
                measuredTextHeight = TerminalInputLayout.singleLineHeight
                isManuallyExpanded = false
            }
        }
    }

    private func expandedHeader(metrics: TerminalCommandLayoutMetrics) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                Text("$")
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                    .foregroundStyle(Color.green)
                Text("Command")
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.88))
                Text("· \(metrics.estimatedLineCount)L · \(text.count) ch")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.5))
            }

            Spacer(minLength: 4)

            Button {
                pendingInsertion = TerminalCommandInsertion(text: "\n")
                isFocused = true
            } label: {
                Text("↵ Line")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.11), in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Insert newline")

            if metrics.showExpandToggle {
                Button {
                    isManuallyExpanded.toggle()
                } label: {
                    Image(systemName: isManuallyExpanded
                          ? "arrow.down.right.and.arrow.up.left"
                          : "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(width: 26, height: 24)
                        .background(Color.white.opacity(0.11), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isManuallyExpanded ? "Shrink command editor" : "Expand command editor")
            }

            if !text.isEmpty {
                Button {
                    clearCommand()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.55))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear command")
            }
        }
        .padding(.bottom, 7)
    }

    private var expandedFooter: some View {
        HStack(spacing: 10) {
            Text(isRegularWidth ? "Return to run · ⇧Return for new line · Word wrap on" : "Word wrap on · Tap Run to execute")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.white.opacity(0.48))
                .lineLimit(1)

            Spacer(minLength: 4)

            runButton(compact: false)
        }
        .padding(.top, 8)
    }

    private func runButton(compact: Bool) -> some View {
        Button {
            handleSubmit()
        } label: {
            if compact {
                Image(systemName: "return")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.black)
                    .frame(width: 34, height: 32)
                    .background(Color.green, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            } else {
                HStack(spacing: 5) {
                    Text("Run")
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                    Image(systemName: "return")
                        .font(.caption.weight(.bold))
                }
                .foregroundStyle(.black)
                .padding(.horizontal, 14)
                .frame(height: 32)
                .background(Color.green, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Run command")
    }

    private func handleSubmit() {
        isManuallyExpanded = false
        measuredTextHeight = TerminalInputLayout.singleLineHeight
        onSubmit()
    }

    private func clearCommand() {
        text = ""
        isManuallyExpanded = false
        measuredTextHeight = TerminalInputLayout.singleLineHeight
        isFocused = true
    }
}

// MARK: - Word-Wrapping UITextView Bridge

private struct TerminalCommandTextViewBridge: UIViewRepresentable {
    @Binding var text: String
    @Binding var isFocused: Bool
    @Binding var pendingInsertion: TerminalCommandInsertion?

    let targetHeight: CGFloat
    let shouldScroll: Bool
    let onMeasuredHeightChange: (CGFloat) -> Void
    let onSubmit: () -> Void
    let onTab: () -> Void
    let onInterrupt: () -> Void
    let onHistoryUp: () -> Void
    let onHistoryDown: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> TerminalCommandTextView {
        let tv = TerminalCommandTextView()
        tv.delegate = context.coordinator
        tv.onSubmit = { [weak coordinator = context.coordinator] in
            coordinator?.parent.onSubmit()
        }
        tv.onTab = { [weak coordinator = context.coordinator] in
            coordinator?.parent.onTab()
        }
        tv.onInterrupt = { [weak coordinator = context.coordinator] in
            coordinator?.parent.onInterrupt()
        }
        tv.onHistoryUp = { [weak coordinator = context.coordinator] in
            coordinator?.parent.onHistoryUp()
        }
        tv.onHistoryDown = { [weak coordinator = context.coordinator] in
            coordinator?.parent.onHistoryDown()
        }
        tv.onMeasuredHeightChange = { [weak coordinator = context.coordinator] height in
            coordinator?.reportMeasuredHeight(height)
        }
        tv.text = text
        tv.updatePlaceholderVisibility()
        tv.isScrollEnabled = shouldScroll
        return tv
    }

    func updateUIView(_ uiView: TerminalCommandTextView, context: Context) {
        context.coordinator.parent = self

        if let insertion = pendingInsertion, context.coordinator.lastInsertionID != insertion.id {
            context.coordinator.lastInsertionID = insertion.id
            context.coordinator.isApplyingExternalUpdate = true
            uiView.insertPastedOrExternalText(insertion.text)
            context.coordinator.isApplyingExternalUpdate = false
            let updatedText = uiView.text ?? ""
            DispatchQueue.main.async {
                if self.text != updatedText {
                    self.text = updatedText
                }
                if self.pendingInsertion?.id == insertion.id {
                    self.pendingInsertion = nil
                }
            }
        } else if uiView.text != text && uiView.markedTextRange == nil {
            context.coordinator.isApplyingExternalUpdate = true
            uiView.text = text
            context.coordinator.isApplyingExternalUpdate = false
            uiView.updatePlaceholderVisibility()
            uiView.remeasureHeight()
        }

        if uiView.isScrollEnabled != shouldScroll {
            uiView.isScrollEnabled = shouldScroll
            if shouldScroll {
                uiView.scrollRangeToVisible(uiView.selectedRange)
            } else {
                uiView.setContentOffset(.zero, animated: false)
            }
        }

        uiView.desiredFirstResponder = isFocused
        if isFocused {
            if !uiView.isFirstResponder && uiView.window != nil && !context.coordinator.isPendingFocusChange {
                context.coordinator.isPendingFocusChange = true
                DispatchQueue.main.async { [weak uiView, weak coordinator = context.coordinator] in
                    coordinator?.isPendingFocusChange = false
                    guard let uiView, uiView.desiredFirstResponder, uiView.window != nil, !uiView.isFirstResponder else { return }
                    uiView.becomeFirstResponder()
                }
            }
        } else if uiView.isFirstResponder && !context.coordinator.isPendingFocusChange {
            context.coordinator.isPendingFocusChange = true
            DispatchQueue.main.async { [weak uiView, weak coordinator = context.coordinator] in
                coordinator?.isPendingFocusChange = false
                guard let uiView, !uiView.desiredFirstResponder, uiView.isFirstResponder else { return }
                uiView.resignFirstResponder()
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: TerminalCommandTextView, context: Context) -> CGSize? {
        let width = proposal.width ?? max(200, uiView.bounds.width)
        return CGSize(width: width, height: targetHeight)
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: TerminalCommandTextViewBridge
        var lastInsertionID: UUID?
        var isPendingFocusChange = false
        var isApplyingExternalUpdate = false
        private var lastReportedHeight: CGFloat = 0

        init(parent: TerminalCommandTextViewBridge) {
            self.parent = parent
        }

        func reportMeasuredHeight(_ height: CGFloat) {
            guard abs(height - lastReportedHeight) > 0.5 else { return }
            lastReportedHeight = height
            DispatchQueue.main.async { [weak self] in
                self?.parent.onMeasuredHeightChange(height)
            }
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            if !parent.isFocused {
                DispatchQueue.main.async { [weak self] in
                    self?.parent.isFocused = true
                }
            }
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            if parent.isFocused {
                DispatchQueue.main.async { [weak self] in
                    self?.parent.isFocused = false
                }
            }
        }

        func textViewDidChange(_ textView: UITextView) {
            guard let tv = textView as? TerminalCommandTextView else { return }
            tv.updatePlaceholderVisibility()
            if !isApplyingExternalUpdate {
                let updated = tv.text ?? ""
                if parent.text != updated {
                    parent.text = updated
                }
            }
            tv.remeasureHeight()
            if tv.isScrollEnabled {
                tv.scrollRangeToVisible(tv.selectedRange)
            }
        }

        func textView(
            _ textView: UITextView,
            shouldChangeTextIn range: NSRange,
            replacementText text: String
        ) -> Bool {
            guard let tv = textView as? TerminalCommandTextView else { return true }
            // Pressing Return on the software keyboard sends a single "\n".
            // Multi-line pastes (via Cmd+V, Edit Menu, or Paste button) set isPerformingPaste
            // or contain >1 character, so they expand with word wrap instead of auto-submitting.
            if !tv.isPerformingPaste && !tv.isInsertingExplicitNewline && text == "\n" {
                parent.onSubmit()
                return false
            }
            return true
        }
    }
}

/// Monospaced word-wrapping `UITextView` tailored for terminal commands and iPad hardware keyboards.
final class TerminalCommandTextView: UITextView {
    var onSubmit: (() -> Void)?
    var onTab: (() -> Void)?
    var onInterrupt: (() -> Void)?
    var onHistoryUp: (() -> Void)?
    var onHistoryDown: (() -> Void)?
    var onMeasuredHeightChange: ((CGFloat) -> Void)?

    var desiredFirstResponder = false
    private(set) var isPerformingPaste = false
    private(set) var isInsertingExplicitNewline = false

    private var lastMeasuredWidth: CGFloat = 0
    private let placeholderLabel = UILabel()

    init() {
        super.init(frame: .zero, textContainer: nil)
        font = .monospacedSystemFont(ofSize: TerminalInputLayout.defaultFontSize, weight: .regular)
        textColor = .white
        tintColor = .systemGreen
        backgroundColor = .clear
        textContainerInset = UIEdgeInsets(top: 7, left: 2, bottom: 7, right: 2)
        textContainer.lineFragmentPadding = 0
        textContainer.lineBreakMode = .byWordWrapping
        textContainer.widthTracksTextView = true
        isScrollEnabled = false
        alwaysBounceVertical = false
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = true
        indicatorStyle = .white

        autocorrectionType = .no
        autocapitalizationType = .none
        spellCheckingType = .no
        smartQuotesType = .no
        smartDashesType = .no
        smartInsertDeleteType = .no
        inlinePredictionType = .no
        keyboardType = .asciiCapable
        keyboardAppearance = .dark
        returnKeyType = .send

        pasteConfiguration = ClipboardTextExtractor.makePasteConfiguration()

        placeholderLabel.text = "Run command…"
        placeholderLabel.font = font
        placeholderLabel.textColor = UIColor.white.withAlphaComponent(0.36)
        placeholderLabel.isUserInteractionEnabled = false
        placeholderLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(placeholderLabel)
        NSLayoutConstraint.activate([
            placeholderLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            placeholderLabel.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            placeholderLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -2)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if desiredFirstResponder && window != nil && !isFirstResponder {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.desiredFirstResponder, self.window != nil, !self.isFirstResponder else { return }
                self.becomeFirstResponder()
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.width > 1 && abs(bounds.width - lastMeasuredWidth) > 0.5 {
            lastMeasuredWidth = bounds.width
            remeasureHeight()
        }
    }

    func updatePlaceholderVisibility() {
        placeholderLabel.isHidden = !(text ?? "").isEmpty
    }

    func remeasureHeight() {
        let width = bounds.width
        guard width > 1 else { return }
        let fitting = sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        onMeasuredHeightChange?(max(TerminalInputLayout.singleLineHeight, ceil(fitting)))
    }

    func insertPastedOrExternalText(_ string: String) {
        guard !string.isEmpty else { return }
        isPerformingPaste = true
        isInsertingExplicitNewline = (string == "\n")
        defer {
            isPerformingPaste = false
            isInsertingExplicitNewline = false
        }
        if isFirstResponder {
            insertText(string)
        } else {
            let current = text ?? ""
            text = current + string
            selectedRange = NSRange(location: (text as NSString?)?.length ?? 0, length: 0)
            updatePlaceholderVisibility()
            remeasureHeight()
        }
    }

    override func paste(_ sender: Any?) {
        isPerformingPaste = true
        defer { isPerformingPaste = false }
        super.paste(sender)
    }

    override func paste(itemProviders: [NSItemProvider]) {
        ClipboardTextExtractor.loadText(from: itemProviders) { [weak self] pasted in
            guard let self, let pasted, !pasted.isEmpty else { return }
            self.insertPastedOrExternalText(pasted)
            self.delegate?.textViewDidChange?(self)
        }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var handled = false
        for press in presses {
            guard let key = press.key else { continue }
            let mods = key.modifierFlags

            switch key.keyCode {
            case .keyboardReturnOrEnter, .keypadEnter:
                if mods.contains(.shift) || mods.contains(.alternate) {
                    isInsertingExplicitNewline = true
                    insertText("\n")
                    isInsertingExplicitNewline = false
                } else {
                    onSubmit?()
                }
                handled = true
            case .keyboardTab:
                if mods.intersection([.command, .control, .alternate]).isEmpty {
                    onTab?()
                    handled = true
                }
            case .keyboardC:
                if mods.contains(.control) && !mods.contains(.command) {
                    onInterrupt?()
                    handled = true
                }
            case .keyboardUpArrow:
                if mods.isEmpty && (text ?? "").isEmpty {
                    onHistoryUp?()
                    handled = true
                }
            case .keyboardDownArrow:
                if mods.isEmpty && (text ?? "").isEmpty {
                    onHistoryDown?()
                    handled = true
                }
            default:
                break
            }
        }
        if !handled {
            super.pressesBegan(presses, with: event)
        }
    }
}

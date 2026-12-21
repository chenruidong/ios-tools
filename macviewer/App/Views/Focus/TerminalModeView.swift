import SwiftUI
import UIKit

/// Native iPhone Live Terminal Mode: connects directly to the selected Mac terminal window,
/// streams live output automatically, and sends commands/keys inline without leaving the screen
/// or resizing the remote desktop.
struct TerminalModeView: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    @ObservedObject var controller: RemoteSessionController
    let onOpenApps: () -> Void
    let onShowRawScreen: () -> Void
    let onClose: () -> Void

    @State private var commandInput: String = ""
    @State private var fontSize: CGFloat = 13.5
    @State private var softWrap: Bool = true
    @State private var isRawKeyMode: Bool = false
    @State private var hasAdjustedInitialFont = false
    @FocusState private var isCommandFocused: Bool

    private var horizontalPadding: CGFloat {
        sizeClass == .regular ? 18 : 12
    }

    private var windowTitle: String {
        let t = controller.terminalWindow?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return t.isEmpty ? "Live Shell" : t
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider().overlay(Color.white.opacity(0.10))
            terminalBufferArea
            Divider().overlay(Color.white.opacity(0.10))
            specialKeysBar
            inputBar
        }
        .background(Color(red: 0.043, green: 0.051, blue: 0.067).ignoresSafeArea())
        .preferredColorScheme(.dark)
        .transaction { $0.animation = nil }
        .onAppear {
            if !hasAdjustedInitialFont {
                hasAdjustedInitialFont = true
                if sizeClass == .regular {
                    fontSize = 14.5
                }
            }
            if !isRawKeyMode {
                isCommandFocused = true
            }
        }
        .onDisappear {
            controller.stopTerminalPolling()
        }
    }

    // MARK: - Compact Dark Top Bar

    private var topBar: some View {
        HStack(spacing: 8) {
            Button {
                controller.stopTerminalPolling()
                onOpenApps()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "rectangle.3.group")
                        .font(.caption.weight(.semibold))
                    Text("Apps")
                        .font(.caption.weight(.semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color.white.opacity(0.11), in: Capsule())
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(controller.isTerminalLivePolling ? Color.green : Color.orange)
                        .frame(width: 7, height: 7)
                    Text(controller.terminalWindow?.appName ?? "Terminal")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(controller.terminalSource.badgeLabel)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(controller.terminalSource == .accessibility ? Color.green : Color.cyan)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            (controller.terminalSource == .accessibility ? Color.green : Color.cyan).opacity(0.16),
                            in: Capsule()
                        )
                }
                Text(windowTitle)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            // Compact view & font controls
            Menu {
                Button {
                    fontSize = min(22, fontSize + 1.5)
                } label: {
                    Label("Larger Text (A+)", systemImage: "textformat.size.larger")
                }
                Button {
                    fontSize = max(10, fontSize - 1.5)
                } label: {
                    Label("Smaller Text (A-)", systemImage: "textformat.size.smaller")
                }
                Button {
                    softWrap.toggle()
                } label: {
                    Label(softWrap ? "Switch to Wide Scroll" : "Switch to Soft Wrap", systemImage: softWrap ? "arrow.left.and.right" : "text.word.spacing")
                }
                Divider()
                Button {
                    controller.isTerminalLivePolling.toggle()
                    if controller.isTerminalLivePolling {
                        controller.refreshTerminalNow()
                    }
                } label: {
                    Label(controller.isTerminalLivePolling ? "Pause Live Updates" : "Resume Live Updates", systemImage: controller.isTerminalLivePolling ? "pause.circle" : "play.circle")
                }
                Button {
                    controller.refreshTerminalNow()
                } label: {
                    Label("Refresh Now", systemImage: "arrow.clockwise")
                }
                Divider()
                Button {
                    if !controller.terminalOutput.isEmpty {
                        UIPasteboard.general.string = controller.terminalOutput
                        controller.showToast("Copied terminal output")
                    }
                } label: {
                    Label("Copy Output", systemImage: "doc.on.doc")
                }
                Button {
                    controller.stopTerminalPolling()
                    onShowRawScreen()
                } label: {
                    Label("Show Mac Screen", systemImage: "macwindow")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 32, height: 32)
            }

            Button {
                controller.stopTerminalPolling()
                onClose()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 30, height: 30)
                    .background(Color.white.opacity(0.11), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close terminal mode")
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.vertical, 8)
        .background(Color(red: 0.067, green: 0.078, blue: 0.102))
    }

    // MARK: - Live Monospaced Output Buffer

    private var terminalBufferArea: some View {
        ScrollViewReader { proxy in
            ZStack(alignment: .bottomTrailing) {
                Group {
                    if controller.terminalOutput.isEmpty {
                        VStack(spacing: 12) {
                            if controller.isTerminalRefreshing {
                                ProgressView().tint(.white)
                                Text("Connecting to live terminal…")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.white.opacity(0.65))
                            } else {
                                Text("Ready — type a command below.")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.white.opacity(0.55))
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if softWrap {
                        ScrollView(.vertical) {
                            terminalTextStack
                        }
                        .scrollDismissesKeyboard(.interactively)
                    } else {
                        ScrollView([.vertical, .horizontal]) {
                            terminalTextStack
                        }
                        .scrollDismissesKeyboard(.interactively)
                    }
                }

                // Quick snap-to-bottom + manual refresh pill
                HStack(spacing: 8) {
                    Button {
                        controller.refreshTerminalNow()
                        proxy.scrollTo("terminal-bottom-anchor", anchor: .bottom)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(width: 32, height: 32)
                            .background(Color.white.opacity(0.14), in: Circle())
                    }
                    .buttonStyle(.plain)

                    Button {
                        proxy.scrollTo("terminal-bottom-anchor", anchor: .bottom)
                    } label: {
                        Image(systemName: "arrow.down")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(width: 32, height: 32)
                            .background(Color.white.opacity(0.14), in: Circle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(10)
            }
            .onAppear {
                proxy.scrollTo("terminal-bottom-anchor", anchor: .bottom)
            }
            .onChange(of: controller.terminalOutputVersion) { _, _ in
                proxy.scrollTo("terminal-bottom-anchor", anchor: .bottom)
            }
        }
        .background(Color(red: 0.043, green: 0.051, blue: 0.067))
    }

    private var terminalTextStack: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(controller.terminalOutput)
                .font(.system(size: fontSize, design: .monospaced))
                .foregroundStyle(Color(red: 0.86, green: 0.93, blue: 0.89))
                .lineSpacing(3)
                .textSelection(.enabled)
                .fixedSize(horizontal: !softWrap, vertical: true)
                .frame(maxWidth: softWrap ? .infinity : nil, alignment: .leading)
            Color.clear
                .frame(height: 18)
                .id("terminal-bottom-anchor")
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.top, 10)
    }

    // MARK: - Compact 1-Tap Terminal Keys Strip

    private var specialKeysBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                keyChip("⌃C", tint: .orange) {
                    controller.sendTerminalKey(UInt32(Character("c").asciiValue!), modifiers: [RFBKeysym.controlLeft])
                }
                keyChip("Tab") {
                    if !commandInput.isEmpty {
                        // Flush current typed prefix to Mac terminal before Tab autocomplete
                        let prefix = commandInput
                        commandInput = ""
                        controller.sendTerminalRawText(prefix)
                    }
                    controller.sendTerminalKey(RFBKeysym.tab)
                }
                keyChip("↑") {
                    controller.sendTerminalKey(RFBKeysym.up)
                }
                keyChip("↓") {
                    controller.sendTerminalKey(RFBKeysym.down)
                }
                keyChip("←") {
                    controller.sendTerminalKey(RFBKeysym.left)
                }
                keyChip("→") {
                    controller.sendTerminalKey(RFBKeysym.right)
                }
                keyChip("Esc") {
                    controller.sendTerminalKey(RFBKeysym.escape)
                }
                keyChip("⌃D") {
                    controller.sendTerminalKey(UInt32(Character("d").asciiValue!), modifiers: [RFBKeysym.controlLeft])
                }
                keyChip("⌃L") {
                    controller.sendTerminalKey(UInt32(Character("l").asciiValue!), modifiers: [RFBKeysym.controlLeft])
                }
                keyChip("Paste") {
                    if let text = UIPasteboard.general.string, !text.isEmpty {
                        if isRawKeyMode {
                            controller.sendTerminalRawText(text)
                        } else {
                            commandInput += text
                        }
                    }
                }
                keyChip(isRawKeyMode ? "Raw: ON" : "Raw Keys", tint: isRawKeyMode ? .green : nil) {
                    isRawKeyMode.toggle()
                    if !isRawKeyMode {
                        isCommandFocused = true
                    } else {
                        isCommandFocused = false
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
        }
        .background(Color(red: 0.067, green: 0.078, blue: 0.102))
    }

    private func keyChip(_ title: String, tint: Color? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundStyle(tint ?? .white)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background((tint ?? .white).opacity(tint == nil ? 0.12 : 0.18), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Direct Inline Command Prompt (or Raw Per-Keystroke Mode)

    @ViewBuilder
    private var inputBar: some View {
        if isRawKeyMode {
            HStack(spacing: 10) {
                Circle()
                    .fill(Color.green)
                    .frame(width: 8, height: 8)
                Text("Raw keystrokes active (vim, htop, y/n)")
                    .font(.caption.monospaced())
                    .foregroundStyle(.white.opacity(0.8))
                Spacer()
                Button("Line Mode") {
                    isRawKeyMode = false
                    isCommandFocused = true
                }
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.white.opacity(0.14), in: Capsule())
                .foregroundStyle(.white)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color(red: 0.08, green: 0.10, blue: 0.13))
            .overlay(
                TerminalRawKeyBridge(
                    isActive: isRawKeyMode,
                    onTextInput: { text in
                        controller.sendTerminalRawText(text)
                    },
                    onBackspace: {
                        controller.sendTerminalKey(RFBKeysym.backSpace)
                    }
                )
                .frame(width: 1, height: 1)
                .allowsHitTesting(false)
            )
        } else {
            HStack(spacing: 8) {
                Text("$")
                    .font(.system(size: 16, weight: .bold, design: .monospaced))
                    .foregroundStyle(Color.green)

                TextField("Run command…", text: $commandInput)
                    .font(.system(size: 15, design: .monospaced))
                    .foregroundStyle(.white)
                    .tint(.green)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.asciiCapable)
                    .submitLabel(.send)
                    .focused($isCommandFocused)
                    .onSubmit {
                        submitCurrentCommand()
                    }

                if !commandInput.isEmpty {
                    Button {
                        commandInput = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.45))
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    submitCurrentCommand()
                } label: {
                    Image(systemName: "return")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.black)
                        .frame(width: 34, height: 32)
                        .background(Color.green, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Run command")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(red: 0.08, green: 0.095, blue: 0.125))
        }
    }

    private func submitCurrentCommand() {
        let cmd = commandInput
        commandInput = ""
        controller.sendTerminalCommand(cmd)
        // Keep keyboard open for fast back-to-back commands!
        isCommandFocused = true
        DispatchQueue.main.async {
            isCommandFocused = true
        }
    }
}

// MARK: - Hidden UIKeyInput for Direct Per-Keystroke Raw Terminal Mode (vim / htop / interactive prompts)

private struct TerminalRawKeyBridge: UIViewRepresentable {
    let isActive: Bool
    let onTextInput: (String) -> Void
    let onBackspace: () -> Void

    func makeUIView(context: Context) -> RawTerminalKeyInputView {
        let view = RawTerminalKeyInputView()
        view.onTextInput = onTextInput
        view.onBackspace = onBackspace
        return view
    }

    func updateUIView(_ uiView: RawTerminalKeyInputView, context: Context) {
        uiView.onTextInput = onTextInput
        uiView.onBackspace = onBackspace
        if isActive {
            if !uiView.isFirstResponder {
                DispatchQueue.main.async {
                    uiView.becomeFirstResponder()
                }
            }
        } else if uiView.isFirstResponder {
            DispatchQueue.main.async {
                uiView.resignFirstResponder()
            }
        }
    }
}

private final class RawTerminalKeyInputView: UIView, UIKeyInput, UITextInputTraits {
    var onTextInput: ((String) -> Void)?
    var onBackspace: (() -> Void)?

    var autocorrectionType: UITextAutocorrectionType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var spellCheckingType: UITextSpellCheckingType = .no
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartDashesType: UITextSmartDashesType = .no
    var smartInsertDeleteType: UITextSmartInsertDeleteType = .no
    var keyboardType: UIKeyboardType = .asciiCapable
    var keyboardAppearance: UIKeyboardAppearance = .dark

    override var canBecomeFirstResponder: Bool { true }
    var hasText: Bool { true }

    func insertText(_ text: String) {
        onTextInput?(text)
    }

    func deleteBackward() {
        onBackspace?()
    }
}

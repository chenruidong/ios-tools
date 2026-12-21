import SwiftUI
import UIKit

/// Native iPhone Direct PTY Terminal connected straight to MacViewerCompanion over Tailscale HTTPS.
/// Skips Screen Sharing / RFB entirely (~50 ms connect, works even when Mac screen is locked),
/// auto-resizes PTY columns to fit your iPhone width, and offers one-tap switch to full Desktop view.
struct DirectTerminalView: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    @StateObject private var controller: DirectTerminalController
    let onOpenDesktop: () -> Void
    let onClose: () -> Void

    @State private var commandInput: String = ""
    @State private var fontSize: CGFloat = 13.5
    @State private var softWrap: Bool = true
    @State private var isRawKeyMode: Bool = false
    @State private var viewportSize: CGSize = .zero
    @State private var hasStarted = false
    @State private var hasAdjustedInitialFont = false
    @FocusState private var isCommandFocused: Bool

    private var horizontalPadding: CGFloat {
        sizeClass == .regular ? 18 : 12
    }

    init(
        host: MacHost,
        isDemoPreview: Bool = false,
        onOpenDesktop: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) {
        _controller = StateObject(wrappedValue: DirectTerminalController(host: host, isDemoPreview: isDemoPreview))
        self.onOpenDesktop = onOpenDesktop
        self.onClose = onClose
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider().overlay(Color.white.opacity(0.10))
            terminalViewport
            Divider().overlay(Color.white.opacity(0.10))
            specialKeysBar
            inputBar
        }
        .background(Color(red: 0.043, green: 0.051, blue: 0.067).ignoresSafeArea())
        .preferredColorScheme(.dark)
        .transaction { $0.animation = nil }
        .overlay(alignment: .top) {
            if let toast = controller.statusToast {
                Text(toast)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.black.opacity(0.82), in: Capsule())
                    .padding(.top, 56)
            }
        }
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
            controller.stop()
        }
    }

    // MARK: - Top Bar

    private var statusDotColor: Color {
        switch controller.state {
        case .connected: return .green
        case .connecting: return .orange
        case .exited: return .yellow
        case .error: return .red
        }
    }

    private var topBar: some View {
        HStack(spacing: 8) {
            Button {
                controller.stop()
                onOpenDesktop()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "macwindow")
                        .font(.caption.weight(.semibold))
                    Text("Desktop")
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
                        .fill(statusDotColor)
                        .frame(width: 7, height: 7)
                    Text(controller.host.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text("PTY")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(Color.green)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.green.opacity(0.18), in: Capsule())
                }
                Text("\(controller.shellName) · \(controller.cols)×\(controller.rows)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Menu {
                Button {
                    fontSize = min(22, fontSize + 1.5)
                    syncPTYSize()
                } label: {
                    Label("Larger Text (A+)", systemImage: "textformat.size.larger")
                }
                Button {
                    fontSize = max(10, fontSize - 1.5)
                    syncPTYSize()
                } label: {
                    Label("Smaller Text (A-)", systemImage: "textformat.size.smaller")
                }
                Button {
                    softWrap.toggle()
                    syncPTYSize()
                } label: {
                    Label(softWrap ? "Switch to Wide Scroll" : "Switch to Fit Width", systemImage: softWrap ? "arrow.left.and.right" : "text.word.spacing")
                }
                Divider()
                Button {
                    controller.startFreshShell()
                } label: {
                    Label("New Shell Session", systemImage: "plus.rectangle.on.rectangle")
                }
                Button {
                    if !controller.output.isEmpty {
                        UIPasteboard.general.string = controller.output
                        controller.showToast("Copied terminal output")
                    }
                } label: {
                    Label("Copy Output", systemImage: "doc.on.doc")
                }
                Divider()
                Button {
                    controller.stop()
                    onOpenDesktop()
                } label: {
                    Label("Open Mac Desktop", systemImage: "macwindow")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 32, height: 32)
            }

            Button {
                controller.stop()
                onClose()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 30, height: 30)
                    .background(Color.white.opacity(0.11), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close terminal")
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.vertical, 8)
        .background(Color(red: 0.067, green: 0.078, blue: 0.102))
    }

    // MARK: - Live Streaming PTY Buffer

    private var terminalViewport: some View {
        GeometryReader { geo in
            ScrollViewReader { proxy in
                ZStack(alignment: .bottomTrailing) {
                    Group {
                        switch controller.state {
                        case .error(let msg):
                            errorView(message: msg)
                        case .connecting where controller.output.isEmpty:
                            VStack(spacing: 12) {
                                ProgressView().tint(.green)
                                Text("Opening shell on \(controller.host.name)…")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.white.opacity(0.70))
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        default:
                            if softWrap {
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
                    }

                    if case .exited(let code) = controller.state {
                        HStack(spacing: 10) {
                            Text(code.map { "Shell exited (\($0))" } ?? "Shell exited")
                                .font(.caption.monospaced())
                                .foregroundStyle(.yellow)
                            Button("Restart Shell") {
                                controller.startFreshShell()
                            }
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.green, in: Capsule())
                            .foregroundStyle(.black)
                        }
                        .padding(10)
                        .background(Color.black.opacity(0.85), in: Capsule())
                        .padding(10)
                    } else if !controller.output.isEmpty {
                        Button {
                            proxy.scrollTo("pty-bottom-anchor", anchor: .bottom)
                        } label: {
                            Image(systemName: "arrow.down")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.white)
                                .frame(width: 32, height: 32)
                                .background(Color.white.opacity(0.14), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .padding(10)
                    }
                }
                .onAppear {
                    viewportSize = geo.size
                    let dims = computeGridDimensions(for: geo.size)
                    if !hasStarted {
                        hasStarted = true
                        controller.start(cols: dims.cols, rows: dims.rows, reuseExisting: true)
                    }
                    proxy.scrollTo("pty-bottom-anchor", anchor: .bottom)
                }
                .onChange(of: geo.size) { _, newSize in
                    viewportSize = newSize
                    syncPTYSize()
                }
                .onChange(of: controller.outputVersion) { _, _ in
                    proxy.scrollTo("pty-bottom-anchor", anchor: .bottom)
                }
            }
        }
        .background(Color(red: 0.043, green: 0.051, blue: 0.067))
    }

    private var terminalTextStack: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(controller.output.isEmpty ? " " : controller.output)
                .font(.system(size: fontSize, design: .monospaced))
                .foregroundStyle(Color(red: 0.86, green: 0.93, blue: 0.89))
                .lineSpacing(3)
                .textSelection(.enabled)
                .fixedSize(horizontal: !softWrap, vertical: true)
                .frame(maxWidth: softWrap ? .infinity : nil, alignment: .leading)
            Color.clear
                .frame(height: 18)
                .id("pty-bottom-anchor")
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.top, 10)
    }

    private func errorView(message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "terminal.fill")
                .font(.largeTitle)
                .foregroundStyle(.orange)
            Text("Direct Terminal Unavailable")
                .font(.headline)
                .foregroundStyle(.white)
            Text(message)
                .font(.caption.monospaced())
                .foregroundStyle(.white.opacity(0.72))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            HStack(spacing: 10) {
                Button("Retry") {
                    controller.reconnect()
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
                .foregroundStyle(.black)

                Button("Open Mac Desktop") {
                    controller.stop()
                    onOpenDesktop()
                }
                .buttonStyle(.bordered)
                .tint(.white)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Compact 1-Tap Terminal Keys Strip

    private var specialKeysBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                keyChip("⌃C", tint: .orange) {
                    controller.sendRawBytes([0x03])
                }
                keyChip("Tab") {
                    if !commandInput.isEmpty {
                        let prefix = commandInput
                        commandInput = ""
                        controller.sendRawText(prefix)
                    }
                    controller.sendRawBytes([0x09])
                }
                keyChip("↑") {
                    controller.sendRawBytes([0x1B, 0x5B, 0x41])
                }
                keyChip("↓") {
                    controller.sendRawBytes([0x1B, 0x5B, 0x42])
                }
                keyChip("←") {
                    controller.sendRawBytes([0x1B, 0x5B, 0x44])
                }
                keyChip("→") {
                    controller.sendRawBytes([0x1B, 0x5B, 0x43])
                }
                keyChip("Esc") {
                    controller.sendRawBytes([0x1B])
                }
                keyChip("⌃D") {
                    controller.sendRawBytes([0x04])
                }
                keyChip("⌃L") {
                    controller.sendRawBytes([0x0C])
                }
                keyChip("Paste") {
                    if let text = UIPasteboard.general.string, !text.isEmpty {
                        if isRawKeyMode {
                            controller.sendRawText(text)
                        } else {
                            commandInput += text
                        }
                    }
                }
                keyChip(isRawKeyMode ? "Raw: ON" : "Raw Keys", tint: isRawKeyMode ? .green : nil) {
                    isRawKeyMode.toggle()
                    isCommandFocused = !isRawKeyMode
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
                DirectPTYRawKeyBridge(
                    isActive: isRawKeyMode,
                    onTextInput: { text in
                        if text == "\n" {
                            controller.sendRawBytes([0x0D])
                        } else {
                            controller.sendRawText(text)
                        }
                    },
                    onBackspace: {
                        controller.sendRawBytes([0x7F])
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
        controller.sendCommand(cmd)
        isCommandFocused = true
        DispatchQueue.main.async {
            isCommandFocused = true
        }
    }

    private func computeGridDimensions(for size: CGSize) -> (cols: Int, rows: Int) {
        let usableWidth = max(200, size.width - horizontalPadding * 2)
        let usableHeight = max(180, size.height - 20)
        let charWidth = fontSize * 0.61
        let lineHeight = fontSize * 1.25 + 3.0
        let computedCols = softWrap ? max(28, min(220, Int(floor(usableWidth / charWidth)))) : 120
        let computedRows = max(12, min(90, Int(floor(usableHeight / lineHeight))))
        return (computedCols, computedRows)
    }

    private func syncPTYSize() {
        guard viewportSize.width > 0 else { return }
        let dims = computeGridDimensions(for: viewportSize)
        controller.updateViewportSize(cols: dims.cols, rows: dims.rows)
    }
}

// MARK: - Hidden UIKeyInput for Direct Per-Keystroke PTY Mode

private struct DirectPTYRawKeyBridge: UIViewRepresentable {
    let isActive: Bool
    let onTextInput: (String) -> Void
    let onBackspace: () -> Void

    func makeUIView(context: Context) -> DirectPTYRawKeyInputView {
        let view = DirectPTYRawKeyInputView()
        view.onTextInput = onTextInput
        view.onBackspace = onBackspace
        return view
    }

    func updateUIView(_ uiView: DirectPTYRawKeyInputView, context: Context) {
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

private final class DirectPTYRawKeyInputView: UIView, UIKeyInput, UITextInputTraits {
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

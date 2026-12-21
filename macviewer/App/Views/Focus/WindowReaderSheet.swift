import SwiftUI
import UIKit

/// Screen-fitted native vertical text reader for Mac windows (Terminals, Claude, Code, Notes, Safari).
/// Works as a modal sheet on iPhone / iPad portrait, or a live side-by-side reader panel on iPad landscape.
struct WindowReaderSheet: View {
    @ObservedObject var controller: RemoteSessionController
    let isSidePanel: Bool
    let isWideModal: Bool
    let canToggleDockMode: Bool
    let onToggleDockMode: (() -> Void)?
    let onOpenComposer: () -> Void
    let onJumpToLive: () -> Void
    let onDismiss: () -> Void

    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var presentationKind: ReaderPresentationKind = .document
    @State private var softWrapCode: Bool = true
    @State private var fontSize: CGFloat = 16
    @State private var didCopy = false

    init(
        controller: RemoteSessionController,
        isSidePanel: Bool = false,
        isWideModal: Bool = false,
        canToggleDockMode: Bool = false,
        onToggleDockMode: (() -> Void)? = nil,
        onOpenComposer: @escaping () -> Void,
        onJumpToLive: @escaping () -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.controller = controller
        self.isSidePanel = isSidePanel
        self.isWideModal = isWideModal
        self.canToggleDockMode = canToggleDockMode
        self.onToggleDockMode = onToggleDockMode
        self.onOpenComposer = onOpenComposer
        self.onJumpToLive = onJumpToLive
        self.onDismiss = onDismiss
    }

    private var usesWideSheetLayout: Bool {
        !isSidePanel && (isWideModal || sizeClass == .regular)
    }

    private var reader: ReadWindowResponse? { controller.activeReader }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                readerControlsBar
                Divider()
                readerBody
                Divider()
                bottomActionBar
            }
            .navigationTitle(reader?.appName ?? "Reader")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if canToggleDockMode, let onToggleDockMode {
                        Button {
                            onToggleDockMode()
                        } label: {
                            Image(systemName: isSidePanel ? "arrow.up.left.and.arrow.down.right" : "sidebar.right")
                        }
                        .accessibilityLabel(isSidePanel ? "Expand to wide sheet" : "Dock to side panel")
                    }
                    Button("Done") { onDismiss() }
                        .fontWeight(.semibold)
                }
            }
            .onAppear {
                if let kind = reader?.kind {
                    presentationKind = kind
                    fontSize = (kind == .code) ? (sizeClass == .regular ? 14.5 : 14) : 17
                }
            }
            .onChange(of: controller.activeReader?.capturedAt) { _, _ in
                if let kind = controller.activeReader?.kind {
                    presentationKind = kind
                }
            }
        }
    }

    private func sourceBadge(_ source: ReaderContentSource) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(source == .accessibility ? Color.green : Color.blue)
                .frame(width: 7, height: 7)
            Text(source.badgeLabel)
                .font(.caption2.weight(.semibold))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background((source == .accessibility ? Color.green : Color.blue).opacity(0.15), in: Capsule())
    }

    private var readerControlsBar: some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                Picker("Format", selection: $presentationKind) {
                    Text("Document").tag(ReaderPresentationKind.document)
                    Text("Code").tag(ReaderPresentationKind.code)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 185)

                if presentationKind == .code {
                    Button {
                        softWrapCode.toggle()
                    } label: {
                        Label(softWrapCode ? "Wrap" : "Wide", systemImage: softWrapCode ? "text.word.spacing" : "arrow.left.and.right")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .background(Color.secondary.opacity(0.15), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                HStack(spacing: 4) {
                    Button {
                        fontSize = max(11, fontSize - 1.5)
                    } label: {
                        Text("A-")
                            .font(.caption.weight(.bold))
                            .frame(width: 30, height: 28)
                            .background(Color.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    Button {
                        fontSize = min(26, fontSize + 1.5)
                    } label: {
                        Text("A+")
                            .font(.caption.weight(.bold))
                            .frame(width: 30, height: 28)
                            .background(Color.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                }
                .buttonStyle(.plain)
            }

            if let reader {
                HStack(spacing: 8) {
                    sourceBadge(reader.source)
                    if !reader.title.isEmpty && reader.title != reader.appName {
                        Text(reader.title)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(.secondarySystemGroupedBackground))
    }

    @ViewBuilder
    private var readerBody: some View {
        if controller.isLoadingReader && reader == nil {
            VStack(spacing: 14) {
                ProgressView()
                    .scaleEffect(1.2)
                Text("Extracting fitted text…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let reader, reader.ok, !reader.text.isEmpty {
            ScrollViewReader { proxy in
                ZStack(alignment: .bottomTrailing) {
                    if presentationKind == .code {
                        codeReaderScroll(text: reader.text, proxy: proxy)
                    } else {
                        documentReaderScroll(reader: reader)
                    }

                    if presentationKind == .code || (reader.text.count > 900) {
                        Button {
                            proxy.scrollTo("reader-bottom-anchor", anchor: .bottom)
                        } label: {
                            Label("Latest", systemImage: "arrow.down")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(Color(red: 0.12, green: 0.14, blue: 0.18).opacity(0.88), in: Capsule())
                                .foregroundStyle(.white)
                                .shadow(radius: 6)
                        }
                        .padding(14)
                    }
                }
                .onAppear {
                    let isConversation = reader.text.contains("You said") || reader.text.contains("Agent said")
                    if presentationKind == .code || isConversation {
                        proxy.scrollTo("reader-bottom-anchor", anchor: .bottom)
                    }
                }
            }
        } else {
            VStack(spacing: 14) {
                Image(systemName: "doc.text.magnifyingglass")
                    .font(.system(size: 38))
                    .foregroundStyle(.secondary)
                Text(reader?.message ?? "No readable text found")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
                Button {
                    onJumpToLive()
                } label: {
                    Label("Switch to Live Window", systemImage: "macwindow")
                }
                .buttonStyle(.borderedProminent)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func documentReaderScroll(reader: ReadWindowResponse) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if !reader.title.isEmpty && reader.title != reader.appName {
                    Text(reader.title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                Text(reader.text)
                    .font(.system(size: fontSize))
                    .lineSpacing(5)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if reader.truncated {
                    Text("Showing bounded window excerpt. Tap Scroll ↓ on Mac or Refresh for more.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.top, 8)
                }
                Color.clear
                    .frame(height: 1)
                    .id("reader-bottom-anchor")
            }
            .padding(usesWideSheetLayout ? 24 : 18)
            .frame(maxWidth: usesWideSheetLayout ? 740 : .infinity, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(Color(.systemBackground))
    }

    @ViewBuilder
    private func codeReaderScroll(text: String, proxy: ScrollViewProxy) -> some View {
        let content = VStack(alignment: .leading, spacing: 0) {
            Text(text)
                .font(.system(size: fontSize, design: .monospaced))
                .foregroundStyle(Color(red: 0.86, green: 0.92, blue: 0.88))
                .lineSpacing(3)
                .textSelection(.enabled)
                .fixedSize(horizontal: !softWrapCode, vertical: true)
                .frame(maxWidth: softWrapCode ? .infinity : nil, alignment: .leading)
            Color.clear
                .frame(height: 1)
                .id("reader-bottom-anchor")
        }
        .padding(14)

        if softWrapCode {
            ScrollView(.vertical) {
                content
            }
            .background(Color(red: 0.08, green: 0.09, blue: 0.12))
        } else {
            ScrollView([.vertical, .horizontal]) {
                content
            }
            .background(Color(red: 0.08, green: 0.09, blue: 0.12))
        }
    }

    private var bottomActionBar: some View {
        HStack(spacing: 8) {
            actionButton(title: "Refresh", systemImage: controller.isLoadingReader ? "hourglass" : "arrow.clockwise") {
                controller.refreshActiveReader()
            }

            actionButton(title: "Scroll ↓", systemImage: "arrow.down.doc") {
                controller.scrollRemoteAndRefreshReader(down: true)
            }

            actionButton(title: "Reply", systemImage: "keyboard", emphasized: true) {
                onOpenComposer()
            }

            actionButton(title: didCopy ? "Copied" : "Copy", systemImage: didCopy ? "checkmark" : "doc.on.doc") {
                if let text = reader?.text, !text.isEmpty {
                    UIPasteboard.general.string = text
                    didCopy = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { didCopy = false }
                }
            }

            actionButton(title: "Live", systemImage: "macwindow") {
                onJumpToLive()
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color(.secondarySystemGroupedBackground))
    }

    private func actionButton(title: String, systemImage: String, emphasized: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if usesWideSheetLayout {
                    HStack(spacing: 6) {
                        Image(systemName: systemImage)
                            .font(.subheadline.weight(.semibold))
                        Text(title)
                            .font(.subheadline.weight(.semibold))
                    }
                    .padding(.vertical, 9)
                } else {
                    VStack(spacing: 3) {
                        Image(systemName: systemImage)
                            .font(.subheadline.weight(.semibold))
                        Text(title)
                            .font(.caption2.weight(.semibold))
                    }
                    .padding(.vertical, 7)
                }
            }
            .frame(maxWidth: .infinity)
            .background(
                emphasized ? Color.accentColor : Color.secondary.opacity(0.12),
                in: RoundedRectangle(cornerRadius: 11, style: .continuous)
            )
            .foregroundStyle(emphasized ? .white : .primary)
        }
        .buttonStyle(.plain)
    }
}

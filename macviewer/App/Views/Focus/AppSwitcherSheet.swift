import SwiftUI

enum WindowOpenAction {
    case frameLive
    case openReader
    case openTerminal
}

/// Native Mission Control & App Switcher (modal sheet on iPhone/portrait, live side panel on iPad landscape).
/// Shows real running Mac windows (with app icons & titles) when MacViewerCompanion is connected,
/// plus instant macOS RFB shortcuts that work on every Mac.
struct AppSwitcherSheet: View {
    @ObservedObject var controller: RemoteSessionController
    let isSidePanel: Bool
    let isWideModal: Bool
    let canToggleDockMode: Bool
    let onToggleDockMode: (() -> Void)?
    let onSelectWindow: (RemoteWindowInfo, WindowOpenAction) -> Void
    let onCloseWindow: (RemoteWindowInfo) -> Void
    let onDismiss: () -> Void

    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var searchText = ""
    @State private var manualCompanionHost = ""

    init(
        controller: RemoteSessionController,
        isSidePanel: Bool = false,
        isWideModal: Bool = false,
        canToggleDockMode: Bool = false,
        onToggleDockMode: (() -> Void)? = nil,
        onSelectWindow: @escaping (RemoteWindowInfo, WindowOpenAction) -> Void,
        onCloseWindow: @escaping (RemoteWindowInfo) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.controller = controller
        self.isSidePanel = isSidePanel
        self.isWideModal = isWideModal
        self.canToggleDockMode = canToggleDockMode
        self.onToggleDockMode = onToggleDockMode
        self.onSelectWindow = onSelectWindow
        self.onCloseWindow = onCloseWindow
        self.onDismiss = onDismiss
    }

    private var usesWideGrid: Bool {
        !isSidePanel && (isWideModal || sizeClass == .regular)
    }

    private var gridColumns: [GridItem] {
        [GridItem(.adaptive(minimum: 380, maximum: 620), spacing: 12)]
    }

    private var filteredWindows: [RemoteWindowInfo] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return controller.windows }
        return controller.windows.filter {
            $0.appName.lowercased().contains(q) || $0.title.lowercased().contains(q)
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Quick macOS shortcuts strip (always works, even without companion)
                quickShortcutsBar

                Divider()

                if filteredWindows.isEmpty {
                    emptyOrFallbackView
                } else {
                    ScrollView {
                        VStack(spacing: 12) {
                            if controller.isCompanionAvailable && !controller.isCompanionAccessibilityTrusted {
                                accessibilityHintBanner
                            }

                            if usesWideGrid {
                                LazyVGrid(columns: gridColumns, spacing: 12) {
                                    ForEach(filteredWindows) { window in
                                        windowCard(window)
                                    }
                                }
                            } else {
                                LazyVStack(spacing: isSidePanel ? 10 : 12) {
                                    ForEach(filteredWindows) { window in
                                        windowCard(window)
                                    }
                                }
                            }
                        }
                        .padding(16)
                    }
                    .background(Color(.systemGroupedBackground))
                }
            }
            .navigationTitle("Apps & Windows")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "Find app or window")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        Task { await controller.refreshCompanionWindows() }
                    } label: {
                        if controller.isRefreshingWindows {
                            ProgressView()
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .accessibilityLabel("Refresh windows")
                }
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
            .task {
                await controller.refreshCompanionWindows()
            }
        }
    }

    private var quickShortcutsBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                shortcutChip(title: "Mission Control", systemImage: "rectangle.3.group") {
                    if !isSidePanel { onDismiss() }
                    controller.triggerMissionControl()
                }
                shortcutChip(title: "Prev App", systemImage: "arrow.uturn.backward.square") {
                    if !isSidePanel { onDismiss() }
                    controller.sendKeyCombo(modifiers: [RFBKeysym.commandLeft], keysym: RFBKeysym.tab)
                }
                shortcutChip(title: "Next Window", systemImage: "macwindow.on.rectangle") {
                    if !isSidePanel { onDismiss() }
                    controller.cycleAppWindows()
                }
                shortcutChip(title: "Spotlight", systemImage: "magnifyingglass") {
                    if !isSidePanel { onDismiss() }
                    controller.openSpotlight()
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .background(Color(.secondarySystemGroupedBackground))
    }

    private func shortcutChip(title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.caption.weight(.semibold))
                Text(title)
                    .font(.caption.weight(.semibold))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.accentColor.opacity(0.14), in: Capsule())
            .foregroundStyle(Color.accentColor)
        }
        .buttonStyle(.plain)
    }

    private func windowCard(_ window: RemoteWindowInfo) -> some View {
        let isCurrent = controller.focusedWindow?.id == window.id || window.isFocused
        return HStack(spacing: 12) {
            // App icon
            Group {
                if let bundleID = window.bundleID, let uiImg = controller.appIcons[bundleID] {
                    Image(uiImage: uiImg)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                } else {
                    ZStack {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(Color.accentColor.opacity(0.16))
                        Image(systemName: window.prefersCodeReader ? "terminal.fill" : "macwindow")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                }
            }
            .frame(width: 44, height: 44)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(window.appName)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if isCurrent {
                        Text("Active")
                            .font(.caption2.weight(.semibold))
                            .fixedSize()
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.green.opacity(0.18), in: Capsule())
                            .foregroundStyle(.green)
                    }
                }
                Text(window.displayTitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 4)

            // Direct action pill: Terminal apps open Live Terminal Mode (with Show Mac Screen inside ... menu); other apps offer Read
            if window.isTerminalApp {
                Button {
                    onSelectWindow(window, .openTerminal)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "terminal.fill")
                            .font(.caption.weight(.semibold))
                        Text("Shell")
                            .font(.caption.weight(.semibold))
                    }
                    .fixedSize()
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color.green.opacity(0.18), in: Capsule())
                    .foregroundStyle(.green)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open live terminal mode for \(window.appName)")
            } else {
                Button {
                    onSelectWindow(window, .openReader)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "doc.plaintext")
                            .font(.caption.weight(.semibold))
                        Text("Read")
                            .font(.caption.weight(.semibold))
                    }
                    .fixedSize()
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .background(Color.accentColor.opacity(0.15), in: Capsule())
                    .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Read text in \(window.appName)")
            }

            // 1-tap Close button to dismiss distracting windows without switching to them
            Button {
                onCloseWindow(window)
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.red)
                    .frame(width: 30, height: 30)
                    .background(Color.red.opacity(0.14), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close \(window.appName) window")
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(isCurrent ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.06), lineWidth: isCurrent ? 1.5 : 0.75)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            onSelectWindow(window, window.isTerminalApp ? .openTerminal : .frameLive)
        }
    }

    private var accessibilityHintBanner: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "hand.raised.circle.fill")
                .foregroundStyle(.orange)
                .font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text("Enable Accessibility on Mac")
                    .font(.subheadline.weight(.semibold))
                Text("Grant Accessibility to MacViewerCompanion in System Settings to unlock window titles, direct raising, and instant AX text reading.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var emptyOrFallbackView: some View {
        ScrollView {
            VStack(spacing: 16) {
                Image(systemName: controller.isCompanionAvailable ? "macwindow.badge.plus" : "sparkles.rectangle.stack")
                    .font(.system(size: 40))
                    .foregroundStyle(.secondary)
                    .padding(.top, 24)
                Text(controller.isCompanionAvailable ? "No Matching Windows" : "Mac Companion Not Connected")
                    .font(.headline)

                if let diag = controller.companionDiagnostic, !controller.isCompanionAvailable {
                    Text(diag)
                        .font(.caption.monospaced())
                        .foregroundStyle(.orange)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 8)
                        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .padding(.horizontal, 20)
                } else {
                    Text(
                        controller.isCompanionAvailable
                        ? "Try clearing the search filter or refreshing."
                        : "Use the quick macOS shortcuts above, or connect to your Mac's Tailscale .ts.net hostname on port 8848."
                    )
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
                }

                if !controller.isCompanionAvailable {
                    VStack(spacing: 10) {
                        TextField("macmini.tailxxxx.ts.net", text: $manualCompanionHost)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .padding(12)
                            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                        Button {
                            let target = manualCompanionHost.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !target.isEmpty else { return }
                            Task { await controller.setManualCompanionHost(target) }
                        } label: {
                            Label("Connect Companion", systemImage: "bolt.horizontal.fill")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(manualCompanionHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, 4)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .background(Color(.systemGroupedBackground))
    }
}

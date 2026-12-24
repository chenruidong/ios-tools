import SwiftUI

private struct ActiveSession: Identifiable {
    let id = UUID()
    let host: MacHost
    let password: String
    let isDemoPreview: Bool
}

private struct ActiveDirectTerminal: Identifiable {
    let id = UUID()
    let host: MacHost
    let isDemoPreview: Bool
}

private enum ActiveCover: Identifiable {
    case session(ActiveSession)
    case directTerminal(ActiveDirectTerminal)

    var id: UUID {
        switch self {
        case .session(let session): return session.id
        case .directTerminal(let terminal): return terminal.id
        }
    }
}

struct HostListView: View {
    @ObservedObject var store: HostStore
    @Environment(\.horizontalSizeClass) private var sizeClass

    @State private var showingAddHost = false
    @State private var editingHost: MacHost?
    @State private var passwordPromptHost: MacHost?
    @State private var promptPassword: String = ""
    @State private var activeCover: ActiveCover?

    let launchDemoSession: Bool
    let launchDemoDirectTerminal: Bool
    let initialDemoSheet: String?

    init(
        store: HostStore,
        launchDemoSession: Bool = false,
        launchDemoDirectTerminal: Bool = false,
        initialDemoSheet: String? = nil
    ) {
        self.store = store
        self.launchDemoSession = launchDemoSession
        self.launchDemoDirectTerminal = launchDemoDirectTerminal
        self.initialDemoSheet = initialDemoSheet
    }

    private var gridColumns: [GridItem] {
        if sizeClass == .regular {
            return [GridItem(.adaptive(minimum: 330, maximum: 460), spacing: 16)]
        }
        return [GridItem(.flexible())]
    }

    var body: some View {
        NavigationStack {
            Group {
                if store.hosts.isEmpty {
                    emptyStateView
                } else {
                    ScrollView {
                        LazyVGrid(columns: gridColumns, spacing: 14) {
                            ForEach(store.hosts) { host in
                                hostCard(host)
                            }
                        }
                        .padding(16)
                    }
                    .background(Color(.systemGroupedBackground))
                }
            }
            .navigationTitle("MacViewer")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingAddHost = true
                    } label: {
                        Label("Add Mac", systemImage: "plus")
                    }
                }
            }
        }
        .sheet(isPresented: $showingAddHost) {
            HostEditorView { newHost, password, _ in
                store.add(newHost, password: password)
            }
        }
        .sheet(item: $editingHost) { host in
            HostEditorView(
                existingHost: host,
                initialPasswordSaved: store.hasSavedPassword(for: host)
            ) { updated, password, clearPassword in
                store.update(updated, password: password, clearPassword: clearPassword)
            }
        }
        .alert("Enter Password", isPresented: Binding(
            get: { passwordPromptHost != nil },
            set: { if !$0 { passwordPromptHost = nil; promptPassword = "" } }
        )) {
            SecureField("Mac Password", text: $promptPassword)
            Button("Connect") {
                if let host = passwordPromptHost {
                    let pw = promptPassword
                    passwordPromptHost = nil
                    promptPassword = ""
                    launchSession(host: host, password: pw)
                }
            }
            Button("Cancel", role: .cancel) {
                passwordPromptHost = nil
                promptPassword = ""
            }
        } message: {
            if let host = passwordPromptHost {
                Text("Sign in to \(host.name) (\(host.displayAddress))")
            }
        }
        .fullScreenCover(item: $activeCover) { cover in
            switch cover {
            case .session(let session):
                RemoteSessionView(
                    host: session.host,
                    password: session.password,
                    isDemoPreview: session.isDemoPreview,
                    initialDemoSheet: session.isDemoPreview ? initialDemoSheet : nil
                ) {
                    activeCover = nil
                }
            case .directTerminal(let term):
                DirectTerminalView(
                    host: term.host,
                    isDemoPreview: term.isDemoPreview,
                    onOpenDesktop: {
                        let targetHost = term.host
                        activeCover = nil
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            connectTapped(targetHost)
                        }
                    },
                    onClose: {
                        activeCover = nil
                    }
                )
            }
        }
        .onAppear {
            if launchDemoDirectTerminal {
                store.loadDemoHostsIfNeeded()
                if let first = store.hosts.first, activeCover == nil {
                    activeCover = .directTerminal(ActiveDirectTerminal(host: first, isDemoPreview: true))
                }
            } else if launchDemoSession {
                store.loadDemoHostsIfNeeded()
                if let first = store.hosts.first, activeCover == nil {
                    activeCover = .session(ActiveSession(host: first, password: "", isDemoPreview: true))
                }
            }
        }
    }

    // MARK: - Host Card

    private func hostCard(_ host: MacHost) -> some View {
        HStack(spacing: 12) {
            Button {
                connectTapped(host)
            } label: {
                HStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.accentColor.opacity(0.14))
                            .frame(width: 48, height: 48)
                        Image(systemName: "desktopcomputer")
                            .font(.title2.weight(.medium))
                            .foregroundStyle(Color.accentColor)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text(host.name)
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        Text(host.displayAddress)
                            .font(.subheadline.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)

                        HStack(spacing: 10) {
                            if !host.username.isEmpty {
                                Label(host.username, systemImage: "person")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if let last = host.lastConnectedAt {
                                Text(last, style: .relative)
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }

                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // Direct fast Companion PTY Terminal shortcut (bypasses RFB / Screen Sharing)
            Button {
                openDirectTerminal(host)
            } label: {
                Image(systemName: "terminal.fill")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.green)
                    .frame(width: 40, height: 40)
                    .background(Color(red: 0.08, green: 0.11, blue: 0.10), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(Color.green.opacity(0.32), lineWidth: 0.8)
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open direct terminal on \(host.name)")

            Menu {
                Button {
                    connectTapped(host)
                } label: {
                    Label("Connect Desktop", systemImage: "play.fill")
                }
                Button {
                    openDirectTerminal(host)
                } label: {
                    Label("Open Terminal", systemImage: "terminal.fill")
                }
                Button {
                    editingHost = host
                } label: {
                    Label("Edit", systemImage: "pencil")
                }
                Divider()
                Button(role: .destructive) {
                    store.delete(host)
                } label: {
                    Label("Delete", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .padding(4)
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.75)
        )
        .contextMenu {
            Button {
                connectTapped(host)
            } label: {
                Label("Connect Desktop", systemImage: "play.fill")
            }
            Button {
                openDirectTerminal(host)
            } label: {
                Label("Open Terminal", systemImage: "terminal.fill")
            }
            Button {
                editingHost = host
            } label: {
                Label("Edit", systemImage: "pencil")
            }
            Button(role: .destructive) {
                store.delete(host)
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    // MARK: - Empty State

    private var emptyStateView: some View {
        ScrollView {
            VStack(spacing: 24) {
                VStack(spacing: 12) {
                    Image(systemName: "macstudio")
                        .font(.system(size: 52))
                        .foregroundStyle(Color.accentColor)
                    Text("Connect to Your Macs")
                        .font(.title2.bold())
                    Text("Minimal remote access using Tailscale and built-in macOS Screen Sharing.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.top, 36)

                Button {
                    showingAddHost = true
                } label: {
                    Label("Add a Mac", systemImage: "plus")
                        .font(.headline)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.borderedProminent)

                VStack(alignment: .leading, spacing: 14) {
                    Text("Quick Setup")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .textCase(.uppercase)

                    setupRow(
                        icon: "rectangle.inset.filled.and.person.filled",
                        title: "1. Enable macOS Screen Sharing",
                        detail: "On your Mac, open System Settings → General → Sharing and turn on Screen Sharing."
                    )
                    setupRow(
                        icon: "network",
                        title: "2. Connect Tailscale",
                        detail: "Ensure Tailscale is active on this device and your Mac, then enter its Tailscale IP (100.x.y.z) or MagicDNS name."
                    )
                    setupRow(
                        icon: "hand.tap",
                        title: "3. Touch & Keyboard Controls",
                        detail: "Drag to pan, pinch to zoom, tap to click, two-finger tap or long-press to right-click, and tap the keyboard icon to type."
                    )
                }
                .padding(18)
                .frame(maxWidth: 480, alignment: .leading)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .padding(20)
            .frame(maxWidth: .infinity)
        }
        .background(Color(.systemGroupedBackground))
    }

    private func setupRow(icon: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 24)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Connection Launch

    private func connectTapped(_ host: MacHost) {
        let saved = store.password(for: host)
        if !saved.isEmpty {
            launchSession(host: host, password: saved)
        } else {
            passwordPromptHost = host
            promptPassword = ""
        }
    }

    private func launchSession(host: MacHost, password: String) {
        store.markConnected(host)
        activeCover = .session(ActiveSession(host: host, password: password, isDemoPreview: false))
    }

    private func openDirectTerminal(_ host: MacHost) {
        store.markConnected(host)
        activeCover = .directTerminal(ActiveDirectTerminal(host: host, isDemoPreview: false))
    }
}

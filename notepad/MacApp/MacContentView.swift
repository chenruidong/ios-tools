import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct MacContentView: View {
    @ObservedObject var store: ScratchpadStore
    @ObservedObject var commands: MacNotepadCommandCenter

    @AppStorage("macFontSize") private var fontSize: Double = 15

    @State private var isFocused = false
    @State private var selectedRange = NSRange(location: 0, length: 0)
    @State private var pendingSelection: NSRange?
    @State private var focusRequestToken = UUID()
    @State private var showingSidebar = false
    @State private var userCollapsedSidebar = false
    @State private var toastMessage: String?
    @State private var showUndoInToast = false
    @State private var justCopied = false
    @State private var toastTask: Task<Void, Never>?
    @State private var hoveredNoteID: UUID?

    var body: some View {
        HStack(spacing: 0) {
            if showingSidebar {
                sidebarView
                    .transition(.move(edge: .leading).combined(with: .opacity))
                Divider()
            }

            VStack(spacing: 0) {
                headerBar
                Divider()
                editorArea
                Divider()
                actionToolbar
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .textBackgroundColor))
        }
        .frame(minWidth: 520, minHeight: 380)
        .onAppear {
            showingSidebar = store.hasMultipleNotes
            if store.consumePendingActionFocus() {
                applyActionFocus()
            } else {
                requestEditorFocus()
            }
        }
        .onChange(of: store.hasMultipleNotes) { _, hasMultiple in
            if hasMultiple && !userCollapsedSidebar {
                withAnimation(.easeInOut(duration: 0.18)) {
                    showingSidebar = true
                }
            } else if !hasMultiple {
                withAnimation(.easeInOut(duration: 0.18)) {
                    showingSidebar = false
                }
            }
        }
        .onChange(of: store.actionRequestToken) { _, _ in
            if store.consumePendingActionFocus() {
                applyActionFocus()
            }
        }
        .onReceive(commands.subject) { action in
            handleCommand(action)
        }
        .animation(.easeInOut(duration: 0.18), value: toastMessage)
        .animation(.easeInOut(duration: 0.18), value: store.canUndo)
        .animation(.easeInOut(duration: 0.18), value: showingSidebar)
    }

    // MARK: - Sidebar

    private var sidebarView: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Notes")
                    .font(.headline)
                    .foregroundStyle(.primary)

                Text("\(store.notes.count)")
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.06), in: Capsule())

                Spacer()

                Button {
                    performNewNote()
                } label: {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 13, weight: .medium))
                }
                .buttonStyle(.borderless)
                .help("New Note (⌘N)")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)

            Divider()

            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(store.notes) { note in
                        sidebarRow(for: note)
                    }
                }
                .padding(8)
            }
        }
        .frame(width: 240)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private func sidebarRow(for note: NoteItem) -> some View {
        let isActive = note.id == store.activeNoteID
        let isHovered = hoveredNoteID == note.id

        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(note.displayTitle)
                    .font(.system(size: 13, weight: isActive ? .semibold : .regular))
                    .lineLimit(1)
                    .foregroundStyle(note.isBlank ? .secondary : .primary)

                Text(noteSubtitle(for: note))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if isHovered && (store.hasMultipleNotes || !note.isBlank) {
                Button {
                    deleteNote(note.id)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("Delete Note")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(
                    isActive
                        ? Color.accentColor.opacity(0.16)
                        : (isHovered ? Color.primary.opacity(0.05) : Color.clear)
                )
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            hoveredNoteID = hovering ? note.id : (hoveredNoteID == note.id ? nil : hoveredNoteID)
        }
        .onTapGesture {
            selectNote(id: note.id)
        }
        .contextMenu {
            Button("Copy All") {
                copyText(note.text)
            }
            .disabled(note.text.isEmpty)

            Button("Share .txt File…") {
                shareNote(text: note.text, title: note.displayTitle, format: .txt)
            }
            .disabled(note.text.isEmpty)

            Button("Share .md File…") {
                shareNote(text: note.text, title: note.displayTitle, format: .md)
            }
            .disabled(note.text.isEmpty)

            Divider()

            Button("Save as .txt…") {
                exportNote(text: note.text, title: note.displayTitle, format: .txt)
            }
            .disabled(note.text.isEmpty)

            Button("Save as .md…") {
                exportNote(text: note.text, title: note.displayTitle, format: .md)
            }
            .disabled(note.text.isEmpty)

            Divider()

            Button("Delete Note", role: .destructive) {
                deleteNote(note.id)
            }
        }
    }

    // MARK: - Header Bar

    private var headerBar: some View {
        HStack(spacing: 10) {
            if store.hasMultipleNotes || showingSidebar {
                Button {
                    toggleSidebar()
                } label: {
                    Image(systemName: "sidebar.leading")
                        .font(.system(size: 13, weight: .medium))
                }
                .buttonStyle(.borderless)
                .help(showingSidebar ? "Hide Notes Sidebar (⌘⇧L)" : "Show Notes Sidebar (⌘⇧L)")
            }

            Text(activeHeaderTitle)
                .font(.headline.weight(.semibold))
                .lineLimit(1)
                .foregroundStyle(.primary)

            if !store.text.isEmpty {
                Text(characterCountLabel)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Spacer()

            syncStatusButton

            if store.canUndo {
                Button {
                    performUndo()
                } label: {
                    Label("Undo", systemImage: "arrow.uturn.backward")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            Menu {
                Button("Share .txt File…") {
                    shareCurrentNote(format: .txt)
                }
                Button("Share .md File…") {
                    shareCurrentNote(format: .md)
                }

                Divider()

                Button("Save as Plain Text (.txt)…") {
                    exportCurrentNote(format: .txt)
                }
                Button("Save as Markdown (.md)…") {
                    exportCurrentNote(format: .md)
                }
            } label: {
                Label("Share", systemImage: "square.and.arrow.up")
            }
            .menuStyle(.borderedButton)
            .controlSize(.small)
            .fixedSize()
            .disabled(store.text.isEmpty)
            .help("Share or save note as .txt (⌘E) or .md (⌘⇧E)")

            Button {
                performNewNote()
            } label: {
                Label("New", systemImage: "plus")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("New Note (⌘N)")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var syncStatusButton: some View {
        Button {
            store.syncNow()
            showToast("Syncing with iCloud…", showUndo: false, duration: 1.5)
        } label: {
            HStack(spacing: 5) {
                switch store.syncStatus {
                case .idle:
                    Image(systemName: "icloud")
                        .foregroundStyle(.secondary)
                case .syncing:
                    ProgressView()
                        .controlSize(.mini)
                case .synced:
                    Image(systemName: "checkmark.icloud")
                        .foregroundStyle(.secondary)
                case .unavailable:
                    Image(systemName: "icloud.slash")
                        .foregroundStyle(.orange)
                case .error:
                    Image(systemName: "exclamationmark.icloud")
                        .foregroundStyle(.orange)
                }
            }
            .font(.system(size: 13))
            .frame(minWidth: 24, minHeight: 22)
        }
        .buttonStyle(.borderless)
        .help(syncStatusTooltip)
    }

    private var syncStatusTooltip: String {
        switch store.syncStatus {
        case .idle:
            return "iCloud Sync ready · Click to sync (⌘R)"
        case .syncing:
            return "Syncing with iCloud…"
        case .synced(let date):
            let formatted = date.formatted(date: .omitted, time: .shortened)
            return "Synced with iCloud at \(formatted) · Click to sync (⌘R)"
        case .unavailable(let message):
            return "\(message) · Click to retry (⌘R)"
        case .error(let message):
            return "iCloud Sync error: \(message) · Click to retry (⌘R)"
        }
    }

    // MARK: - Editor Area

    private var editorArea: some View {
        ZStack(alignment: .topLeading) {
            MacScratchpadTextView(
                text: $store.text,
                activeNoteID: store.activeNoteID,
                isFocused: $isFocused,
                selectedRange: $selectedRange,
                fontSize: CGFloat(fontSize),
                horizontalInset: 24,
                pendingSelection: pendingSelection,
                focusRequestToken: focusRequestToken,
                onPendingSelectionApplied: {
                    pendingSelection = nil
                },
                onUserTyped: {
                    if store.canUndo {
                        store.dismissUndo()
                    }
                }
            )

            if store.text.isEmpty {
                Text("Type or paste anything…")
                    .font(.system(size: CGFloat(fontSize)))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 24)
                    .padding(.top, 20)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .top) {
            if let toastMessage {
                toastBanner(message: toastMessage, showUndo: showUndoInToast)
                    .padding(.top, 12)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
    }

    // MARK: - Bottom Action Toolbar

    private var actionToolbar: some View {
        HStack(spacing: 10) {
            Button {
                performPasteFromClipboard()
            } label: {
                Label("Paste", systemImage: "doc.on.clipboard")
                    .font(.subheadline.weight(.medium))
            }
            .buttonStyle(.borderedProminent)
            .tint(.accentColor)
            .controlSize(.regular)
            .help("Insert clipboard at cursor or append on new line (⌘⇧V)")

            Button {
                performCopyAll()
            } label: {
                Label(
                    justCopied ? "Copied" : "Copy All",
                    systemImage: justCopied ? "checkmark" : "doc.on.doc"
                )
                .font(.subheadline.weight(.medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .disabled(store.text.isEmpty)
            .help("Copy entire note (⌘⇧C)")

            Button(role: .destructive) {
                performClear()
            } label: {
                Label("Clear", systemImage: "trash")
                    .font(.subheadline.weight(.medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .disabled(store.text.isEmpty)
            .help("Clear note text with Undo (⌘⇧⌫)")

            Spacer()

            if store.hasMultipleNotes {
                Button {
                    toggleSidebar()
                } label: {
                    Label("Notes (\(store.notes.count))", systemImage: "sidebar.leading")
                        .font(.subheadline.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .help("Toggle Notes Sidebar (⌘⇧L)")
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func toastBanner(message: String, showUndo: Bool) -> some View {
        HStack(spacing: 10) {
            Text(message)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.primary)

            if showUndo && store.canUndo {
                Button("Undo") {
                    performUndo()
                }
                .buttonStyle(.plain)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color.accentColor)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(.regularMaterial, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.1), radius: 8, y: 2)
    }

    // MARK: - Helpers & Actions

    private var activeHeaderTitle: String {
        guard let active = store.notes.first(where: { $0.id == store.activeNoteID }),
              !active.isBlank else {
            return "Notepad"
        }
        return active.displayTitle
    }

    private var characterCountLabel: String {
        let count = store.text.count
        return count == 1 ? "1 char" : "\(count) chars"
    }

    private func noteSubtitle(for note: NoteItem) -> String {
        let count = note.text.count
        let lengthText = count == 0 ? "Empty" : (count == 1 ? "1 char" : "\(count) chars")
        let timeText = note.updatedAt.formatted(.relative(presentation: .named))
        return "\(timeText) · \(lengthText)"
    }

    private func handleCommand(_ action: MacNotepadCommand) {
        switch action {
        case .newNote:
            performNewNote()
        case .deleteCurrentNote:
            deleteNote(store.activeNoteID)
        case .shareAsText:
            shareCurrentNote(format: .txt)
        case .shareAsMarkdown:
            shareCurrentNote(format: .md)
        case .exportAsText:
            exportCurrentNote(format: .txt)
        case .exportAsMarkdown:
            exportCurrentNote(format: .md)
        case .pasteIntoNote:
            performPasteFromClipboard()
        case .copyAll:
            performCopyAll()
        case .clearNote:
            performClear()
        case .undoAction:
            performUndo()
        case .toggleSidebar:
            toggleSidebar()
        case .syncNow:
            store.syncNow()
            showToast("Syncing with iCloud…", showUndo: false, duration: 1.5)
        case .increaseFontSize:
            fontSize = min(28, fontSize + 1)
        case .decreaseFontSize:
            fontSize = max(11, fontSize - 1)
        case .resetFontSize:
            fontSize = 15
        }
    }

    private func toggleSidebar() {
        let next = !showingSidebar
        userCollapsedSidebar = !next
        withAnimation(.easeInOut(duration: 0.18)) {
            showingSidebar = next
        }
    }

    private func requestEditorFocus() {
        focusRequestToken = UUID()
    }

    private func performNewNote() {
        store.createNewNote()
        pendingSelection = NSRange(location: 0, length: 0)
        requestEditorFocus()
        showToast("New note", showUndo: false, duration: 1.5)
    }

    private func applyActionFocus() {
        pendingSelection = NSRange(location: 0, length: 0)
        requestEditorFocus()
        showToast("New note", showUndo: false, duration: 1.5)
    }

    private func selectNote(id: UUID) {
        guard id != store.activeNoteID else {
            requestEditorFocus()
            return
        }
        store.selectNote(id: id)
        let end = (store.text as NSString).length
        pendingSelection = NSRange(location: end, length: 0)
        requestEditorFocus()
    }

    private func deleteNote(_ id: UUID) {
        store.deleteNote(id: id)
        let end = (store.text as NSString).length
        pendingSelection = NSRange(location: end, length: 0)
        showToast("Deleted note", showUndo: false, duration: 1.6)
    }

    private func performPasteFromClipboard() {
        guard let pasted = NSPasteboard.general.string(forType: .string), !pasted.isEmpty else {
            showToast("Clipboard is empty", showUndo: false, duration: 1.5)
            return
        }
        let updatedRange = store.insertPasted(
            pasted,
            at: selectedRange,
            isFocused: isFocused
        )
        pendingSelection = updatedRange
        requestEditorFocus()
        showToast("Pasted", showUndo: true, duration: 4.0)
    }

    private func performCopyAll() {
        copyText(store.text)
    }

    private func copyText(_ value: String) {
        guard !value.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(value, forType: .string)
        justCopied = true
        showToast("Copied all text", showUndo: false, duration: 1.8)

        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            justCopied = false
        }
    }

    private func performClear() {
        guard store.clear() else { return }
        pendingSelection = NSRange(location: 0, length: 0)
        requestEditorFocus()
        showToast("Cleared", showUndo: true, duration: 6.0)
    }

    private func performUndo() {
        guard let restoredRange = store.undoLastAction() else { return }
        pendingSelection = restoredRange
        requestEditorFocus()
        showToast("Restored", showUndo: false, duration: 1.6)
    }

    private func shareCurrentNote(format: NoteExportFormat) {
        guard !store.text.isEmpty else { return }
        let title = NoteItem(text: store.text).displayTitle
        shareNote(text: store.text, title: title, format: format)
    }

    private func shareNote(text: String, title: String, format: NoteExportFormat) {
        guard !text.isEmpty else { return }
        let fileURL: URL
        do {
            fileURL = try NoteExport.writeTemporaryExportFile(
                text: text,
                title: title,
                format: format
            )
        } catch {
            showToast("Share failed: \(error.localizedDescription)", showUndo: false, duration: 2.5)
            return
        }

        // Wait one runloop turn so the SwiftUI Menu finishes closing before NSSharingServicePicker opens.
        DispatchQueue.main.async {
            guard let window = NSApp.keyWindow ?? NSApp.mainWindow,
                  let contentView = window.contentView else {
                return
            }
            let mouseInWindow = window.mouseLocationOutsideOfEventStream
            let pointInView = contentView.convert(mouseInWindow, from: nil)
            let anchorPoint: NSPoint
            if contentView.bounds.contains(pointInView) {
                anchorPoint = pointInView
            } else {
                anchorPoint = NSPoint(x: max(16, contentView.bounds.maxX - 96), y: max(16, contentView.bounds.maxY - 36))
            }
            let picker = NSSharingServicePicker(items: [fileURL])
            picker.show(
                relativeTo: NSRect(x: anchorPoint.x, y: anchorPoint.y, width: 1, height: 1),
                of: contentView,
                preferredEdge: .minY
            )
        }
    }

    private func exportCurrentNote(format: NoteExportFormat) {
        guard !store.text.isEmpty else { return }
        let title = NoteItem(text: store.text).displayTitle
        exportNote(text: store.text, title: title, format: format)
    }

    private func exportNote(text: String, title: String, format: NoteExportFormat) {
        guard !text.isEmpty else { return }

        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.allowsOtherFileTypes = false
        panel.allowedContentTypes = [format.contentType]
        panel.nameFieldStringValue = NoteExport.suggestedFilename(forTitle: title, format: format)
        panel.title = "Export Note"
        panel.prompt = "Save"

        let handleResponse: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try NoteExport.exportData(for: text).write(to: url, options: .atomic)
                showToast("Saved \(url.lastPathComponent)", showUndo: false, duration: 2.2)
            } catch {
                showToast("Export failed: \(error.localizedDescription)", showUndo: false, duration: 3.0)
            }
        }

        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            panel.beginSheetModal(for: window, completionHandler: handleResponse)
        } else {
            panel.begin(completionHandler: handleResponse)
        }
    }

    private func showToast(_ message: String, showUndo: Bool, duration: TimeInterval) {
        toastTask?.cancel()
        toastMessage = message
        showUndoInToast = showUndo
        toastTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
            guard !Task.isCancelled else { return }
            toastMessage = nil
            showUndoInToast = false
        }
    }
}

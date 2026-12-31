import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ContentView: View {
    @ObservedObject var store: ScratchpadStore
    var openListOnLaunch: Bool = false
    var previewStackFanOnLaunch: Bool = false

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var isFocused = false
    @State private var selectedRange = NSRange(location: 0, length: 0)
    @State private var pendingSelection: NSRange?
    @State private var toastMessage: String?
    @State private var showUndoInToast = false
    @State private var justCopied = false
    @State private var toastTask: Task<Void, Never>?
    @State private var showingNoteList = false
    @State private var isExporting = false
    @State private var exportDocument = NoteTextDocument()
    @State private var exportFormat: NoteExportFormat = .txt
    @State private var exportFilename = NoteExport.suggestedFilename(forTitle: "", format: .txt)

    private var isRegularWidth: Bool {
        horizontalSizeClass == .regular
    }

    private var compactSheetBinding: Binding<Bool> {
        Binding(
            get: { !isRegularWidth && showingNoteList },
            set: { showingNoteList = $0 }
        )
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                headerBar
                Divider()
                editorArea
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                actionToolbar
            }

            if isRegularWidth && showingNoteList && store.hasMultipleNotes {
                Divider()
                NoteListSidebar(
                    store: store,
                    onSelectNote: { id in
                        selectNote(id: id)
                    },
                    onNewNote: {
                        performNewNote()
                    },
                    onExportNote: { note, format in
                        performExport(text: note.text, title: note.displayTitle, format: format)
                    },
                    onClose: {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                            showingNoteList = false
                        }
                    }
                )
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .background(Color(.systemBackground))
        .sheet(isPresented: compactSheetBinding) {
            NoteListSheet(store: store)
        }
        .fileExporter(
            isPresented: $isExporting,
            document: exportDocument,
            contentType: exportFormat.contentType,
            defaultFilename: exportFilename
        ) { result in
            handleExportCompletion(result)
        }
        .onAppear {
            if store.consumePendingActionFocus() {
                applyActionFocus()
            } else if openListOnLaunch && store.hasMultipleNotes {
                showingNoteList = true
            }
        }
        .onChange(of: store.actionRequestToken) { _, _ in
            if store.consumePendingActionFocus() {
                applyActionFocus()
            }
        }
        .onChange(of: store.hasMultipleNotes) { _, hasMultiple in
            if !hasMultiple && showingNoteList {
                showingNoteList = false
            }
        }
        .animation(.easeInOut(duration: 0.2), value: toastMessage)
        .animation(.easeInOut(duration: 0.2), value: store.canUndo)
        .animation(.easeInOut(duration: 0.2), value: store.hasMultipleNotes)
        .animation(.spring(response: 0.28, dampingFraction: 0.88), value: showingNoteList)
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            Text("Notepad")
                .font(.headline.weight(.semibold))
                .foregroundStyle(.primary)

            if !store.text.isEmpty {
                Text(characterCountLabel)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if store.canUndo {
                Button {
                    performUndo()
                } label: {
                    Label("Undo", systemImage: "arrow.uturn.backward")
                        .font(.subheadline.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityIdentifier("undoButton")
            }

            if isFocused {
                Button {
                    isFocused = false
                } label: {
                    Image(systemName: "keyboard.chevron.compact.down")
                        .font(.body.weight(.medium))
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 30, minHeight: 30)
                }
                .accessibilityLabel("Dismiss keyboard")
                .accessibilityIdentifier("dismissKeyboardButton")
            }

            Menu {
                Button {
                    performExportCurrentNote(format: .txt)
                } label: {
                    Label("Save as Plain Text (.txt)", systemImage: "doc.plaintext")
                }

                Button {
                    performExportCurrentNote(format: .md)
                } label: {
                    Label("Save as Markdown (.md)", systemImage: "doc.richtext")
                }
            } label: {
                Image(systemName: "square.and.arrow.up")
                    .font(.subheadline.weight(.medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(store.text.isEmpty)
            .accessibilityLabel("Export note")
            .accessibilityIdentifier("exportNoteButton")

            Button {
                performNewNote()
            } label: {
                Label("New", systemImage: "plus")
                    .font(.subheadline.weight(.medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .keyboardShortcut("n", modifiers: .command)
            .accessibilityIdentifier("newNoteButton")
        }
        .padding(.horizontal, isRegularWidth ? 24 : 16)
        .padding(.vertical, 10)
    }

    private var editorArea: some View {
        let horizontalInset: CGFloat = isRegularWidth ? 24 : 16
        return ZStack(alignment: .topLeading) {
            ScratchpadTextView(
                text: $store.text,
                isFocused: $isFocused,
                selectedRange: $selectedRange,
                horizontalInset: horizontalInset,
                bottomInset: (!isRegularWidth && store.hasMultipleNotes) ? 76 : 24,
                pendingSelection: pendingSelection,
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
                    .font(.body)
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, horizontalInset)
                    .padding(.top, 16)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .top) {
            if let toastMessage {
                toastBanner(message: toastMessage, showUndo: showUndoInToast)
                    .padding(.top, 10)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if !isRegularWidth && store.hasMultipleNotes {
                FloatingNotesStack(
                    notes: store.notes,
                    activeNoteID: store.activeNoteID,
                    previewFanInitially: previewStackFanOnLaunch,
                    onSelectNote: { id in
                        selectNote(id: id)
                    },
                    onOpenFullList: {
                        isFocused = false
                        showingNoteList = true
                    }
                )
                .padding(.trailing, 18)
                .padding(.bottom, 14)
                .transition(.scale(scale: 0.7).combined(with: .opacity))
            }
        }
    }

    private var actionToolbar: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 10) {
                PasteButton(payloadType: String.self) { items in
                    let combined = items.joined(separator: "\n")
                    performPaste(combined)
                }
                .labelStyle(.titleAndIcon)
                .buttonBorderShape(.capsule)
                .tint(.accentColor)
                .accessibilityIdentifier("pasteButton")

                Button {
                    performCopyAll()
                } label: {
                    Label(
                        justCopied ? "Copied" : "Copy All",
                        systemImage: justCopied ? "checkmark" : "doc.on.doc"
                    )
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 24)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.regular)
                .disabled(store.text.isEmpty)
                .accessibilityIdentifier("copyAllButton")

                Button(role: .destructive) {
                    performClear()
                } label: {
                    Label("Clear", systemImage: "trash")
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: 24)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.regular)
                .disabled(store.text.isEmpty)
                .accessibilityIdentifier("clearButton")

                if isRegularWidth && store.hasMultipleNotes {
                    iPadNotesListButton
                }
            }
            .frame(maxWidth: isRegularWidth ? 720 : .infinity)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, isRegularWidth ? 20 : 14)
            .padding(.vertical, 10)
            .background(.bar)
        }
    }

    @ViewBuilder
    private var iPadNotesListButton: some View {
        let label = Label("Notes (\(store.notes.count))", systemImage: "sidebar.right")
            .font(.subheadline.weight(.semibold))
            .frame(minHeight: 24)

        if showingNoteList {
            Button {
                toggleNoteList()
            } label: {
                label
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .tint(.accentColor)
            .controlSize(.regular)
            .keyboardShortcut("l", modifiers: [.command, .shift])
            .accessibilityIdentifier("ipadNotesListButton")
        } else {
            Button {
                toggleNoteList()
            } label: {
                label
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.regular)
            .keyboardShortcut("l", modifiers: [.command, .shift])
            .accessibilityIdentifier("ipadNotesListButton")
        }
    }

    private func toggleNoteList() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
            showingNoteList.toggle()
        }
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
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color.accentColor)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.08), radius: 8, y: 2)
    }

    private var characterCountLabel: String {
        let count = store.text.count
        return count == 1 ? "1 char" : "\(count) chars"
    }

    private func performNewNote() {
        store.createNewNote()
        pendingSelection = NSRange(location: 0, length: 0)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        showToast("New note", showUndo: false, duration: 1.6)
    }

    private func applyActionFocus() {
        if !isRegularWidth {
            showingNoteList = false
        }
        pendingSelection = NSRange(location: 0, length: 0)
        isFocused = true
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        showToast("New note", showUndo: false, duration: 1.6)
    }

    private func selectNote(id: UUID) {
        guard id != store.activeNoteID else { return }
        store.selectNote(id: id)
        let end = (store.text as NSString).length
        pendingSelection = NSRange(location: end, length: 0)
    }

    private func performPaste(_ pasted: String) {
        guard !pasted.isEmpty else { return }
        let updatedRange = store.insertPasted(
            pasted,
            at: selectedRange,
            isFocused: isFocused
        )
        pendingSelection = updatedRange
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        showToast("Pasted", showUndo: true, duration: 4.0)
    }

    private func performCopyAll() {
        guard !store.text.isEmpty else { return }
        UIPasteboard.general.string = store.text
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        justCopied = true
        showToast("Copied all text", showUndo: false, duration: 2.0)

        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            justCopied = false
        }
    }

    private func performClear() {
        guard store.clear() else { return }
        pendingSelection = NSRange(location: 0, length: 0)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        showToast("Cleared", showUndo: true, duration: 6.0)
    }

    private func performUndo() {
        guard let restoredRange = store.undoLastAction() else { return }
        pendingSelection = restoredRange
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        showToast("Restored", showUndo: false, duration: 1.8)
    }

    private func performExportCurrentNote(format: NoteExportFormat) {
        guard !store.text.isEmpty else { return }
        let title = NoteItem(text: store.text).displayTitle
        performExport(text: store.text, title: title, format: format)
    }

    private func performExport(text: String, title: String, format: NoteExportFormat) {
        guard !text.isEmpty else { return }
        isFocused = false
        exportDocument = NoteTextDocument(text: text)
        exportFormat = format
        exportFilename = NoteExport.suggestedFilename(forTitle: title, format: format)
        isExporting = true
    }

    private func handleExportCompletion(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url):
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            showToast("Saved \(url.lastPathComponent)", showUndo: false, duration: 2.2)
        case .failure(let error):
            let nsError = error as NSError
            if nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError {
                return
            }
            showToast("Export failed", showUndo: false, duration: 2.5)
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

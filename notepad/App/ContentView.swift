import SwiftUI
import UIKit

struct ContentView: View {
    @ObservedObject var store: ScratchpadStore
    var openListOnLaunch: Bool = false
    var previewStackFanOnLaunch: Bool = false

    @State private var isFocused = false
    @State private var selectedRange = NSRange(location: 0, length: 0)
    @State private var pendingSelection: NSRange?
    @State private var toastMessage: String?
    @State private var showUndoInToast = false
    @State private var justCopied = false
    @State private var toastTask: Task<Void, Never>?
    @State private var showingNoteList = false

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            editorArea
        }
        .background(Color(.systemBackground))
        .safeAreaInset(edge: .bottom, spacing: 0) {
            actionToolbar
        }
        .sheet(isPresented: $showingNoteList) {
            NoteListSheet(store: store)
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
        .animation(.easeInOut(duration: 0.2), value: toastMessage)
        .animation(.easeInOut(duration: 0.2), value: store.canUndo)
        .animation(.easeInOut(duration: 0.2), value: store.hasMultipleNotes)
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

            Button {
                performNewNote()
            } label: {
                Label("New", systemImage: "plus")
                    .font(.subheadline.weight(.medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityIdentifier("newNoteButton")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var editorArea: some View {
        ZStack(alignment: .topLeading) {
            ScratchpadTextView(
                text: $store.text,
                isFocused: $isFocused,
                selectedRange: $selectedRange,
                bottomInset: store.hasMultipleNotes ? 76 : 24,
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
                    .padding(.horizontal, 16)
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
            if store.hasMultipleNotes {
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
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.bar)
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
        showingNoteList = false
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

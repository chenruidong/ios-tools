import SwiftUI

/// Right-side notes panel shown alongside the editor on regular-width (iPad) layouts.
struct NoteListSidebar: View {
    @ObservedObject var store: ScratchpadStore
    let onSelectNote: (UUID) -> Void
    let onNewNote: () -> Void
    var onExportNote: ((NoteItem, NoteExportFormat) -> Void)? = nil
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("Notes (\(store.notes.count))")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.primary)

                Spacer()

                Button {
                    onNewNote()
                } label: {
                    Image(systemName: "plus")
                        .font(.body.weight(.semibold))
                        .frame(width: 30, height: 30)
                }
                .accessibilityLabel("New note")
                .accessibilityIdentifier("sidebarNewNoteButton")

                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 30, height: 30)
                }
                .accessibilityLabel("Close notes list")
                .accessibilityIdentifier("sidebarCloseButton")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            List {
                ForEach(store.notes) { note in
                    let isActive = note.id == store.activeNoteID
                    Button {
                        onSelectNote(note.id)
                    } label: {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(note.displayTitle)
                                    .font(.body)
                                    .lineLimit(1)
                                    .foregroundStyle(note.isBlank ? .secondary : .primary)

                                Text(subtitle(for: note))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer(minLength: 8)

                            if isActive {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        if let onExportNote {
                            Button {
                                onExportNote(note, .txt)
                            } label: {
                                Label("Export as .txt", systemImage: "doc.plaintext")
                            }
                            .disabled(note.text.isEmpty)

                            Button {
                                onExportNote(note, .md)
                            } label: {
                                Label("Export as .md", systemImage: "doc.richtext")
                            }
                            .disabled(note.text.isEmpty)

                            Divider()
                        }

                        Button(role: .destructive) {
                            store.deleteNote(id: note.id)
                        } label: {
                            Label("Delete Note", systemImage: "trash")
                        }
                    }
                    .listRowBackground(
                        isActive
                            ? Color.accentColor.opacity(0.12)
                            : Color.clear
                    )
                }
                .onDelete { offsets in
                    store.deleteNotes(at: offsets)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
        .frame(width: 310)
        .background(Color(.secondarySystemBackground))
        .accessibilityIdentifier("noteListSidebar")
    }

    private func subtitle(for note: NoteItem) -> String {
        let count = note.text.count
        let lengthText = count == 0 ? "Empty" : (count == 1 ? "1 char" : "\(count) chars")
        let timeText = note.updatedAt.formatted(.relative(presentation: .named))
        return "\(timeText) · \(lengthText)"
    }
}

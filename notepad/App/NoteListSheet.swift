import SwiftUI

struct NoteListSheet: View {
    @ObservedObject var store: ScratchpadStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(store.notes) { note in
                    let isActive = note.id == store.activeNoteID
                    Button {
                        store.selectNote(id: note.id)
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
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
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .onDelete { offsets in
                    store.deleteNotes(at: offsets)
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Notes (\(store.notes.count))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        store.createNewNote()
                        dismiss()
                    } label: {
                        Label("New", systemImage: "plus")
                    }
                }
            }
        }
    }

    private func subtitle(for note: NoteItem) -> String {
        let count = note.text.count
        let lengthText = count == 0 ? "Empty" : (count == 1 ? "1 char" : "\(count) chars")
        let timeText = note.updatedAt.formatted(.relative(presentation: .named))
        return "\(timeText) · \(lengthText)"
    }
}

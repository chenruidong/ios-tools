import AppIntents
import Foundation

struct NotepadShortcuts: AppShortcutsProvider {
    static var shortcutTileColor: ShortcutTileColor = .orange

    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartNewNoteIntent(),
            phrases: [
                "Start a new note in \(.applicationName)",
                "New note in \(.applicationName)",
                "Open a blank note in \(.applicationName)"
            ],
            shortTitle: "New Note",
            systemImageName: "square.and.pencil"
        )
    }
}

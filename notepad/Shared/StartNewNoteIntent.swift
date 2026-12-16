import AppIntents
import Foundation

@MainActor
enum NewNoteActionBridge {
    private static var handler: (@MainActor () -> Void)?
    private static var hasPendingTrigger = false

    static func register(handler: @escaping @MainActor () -> Void) {
        self.handler = handler
        if hasPendingTrigger {
            hasPendingTrigger = false
            handler()
        }
    }

    static func triggerNewNote() {
        if let handler {
            handler()
        } else {
            hasPendingTrigger = true
        }
    }
}

/// Shared AppIntent compiled into both Notepad and NotepadControls.
/// Because `openAppWhenRun` is `true`, iOS launches/foregrounds Notepad directly
/// (with no URL confirmation prompt) and runs `perform()` in the app process.
struct StartNewNoteIntent: AppIntent {
    static var title: LocalizedStringResource = "New Note"
    static var description = IntentDescription("Opens Notepad and starts a new blank note.")
    static var openAppWhenRun: Bool = true
    static var isDiscoverable: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        NewNoteActionBridge.triggerNewNote()
        return .result()
    }
}

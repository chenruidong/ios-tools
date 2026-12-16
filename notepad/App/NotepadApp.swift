import SwiftUI

@main
struct NotepadApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var store: ScratchpadStore

    private let openListOnLaunch: Bool
    private let previewStackFanOnLaunch: Bool

    init() {
        let args = ProcessInfo.processInfo.arguments
        self.openListOnLaunch = args.contains("-openNoteList")
        self.previewStackFanOnLaunch = args.contains("-previewStackFan")

        let createdStore: ScratchpadStore
        if args.contains("-clearOnLaunch") {
            createdStore = ScratchpadStore(initialOverrideNotes: [""])
            createdStore.saveNow()
        } else if let idx = args.firstIndex(of: "-seedNotes"), idx + 1 < args.count {
            let items = args[idx + 1].components(separatedBy: "|||")
            createdStore = ScratchpadStore(initialOverrideNotes: items)
            createdStore.saveNow()
        } else if let idx = args.firstIndex(of: "-seedText"), idx + 1 < args.count {
            let seeded = args[idx + 1]
            createdStore = ScratchpadStore(initialOverrideNotes: [seeded])
            createdStore.saveNow()
        } else {
            createdStore = ScratchpadStore()
        }

        NewNoteActionBridge.register {
            createdStore.startNewNoteFromAction()
        }
        _store = StateObject(wrappedValue: createdStore)
    }

    var body: some Scene {
        WindowGroup {
            ContentView(
                store: store,
                openListOnLaunch: openListOnLaunch,
                previewStackFanOnLaunch: previewStackFanOnLaunch
            )
            .onOpenURL { url in
                if NotepadURL.isNewNote(url) {
                    store.startNewNoteFromAction()
                }
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .inactive || newPhase == .background {
                    store.saveNow()
                }
            }
        }
    }
}

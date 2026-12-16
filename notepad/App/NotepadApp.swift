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

        if args.contains("-clearOnLaunch") {
            let s = ScratchpadStore(initialOverrideNotes: [""])
            s.saveNow()
            _store = StateObject(wrappedValue: s)
        } else if let idx = args.firstIndex(of: "-seedNotes"), idx + 1 < args.count {
            let items = args[idx + 1].components(separatedBy: "|||")
            let s = ScratchpadStore(initialOverrideNotes: items)
            s.saveNow()
            _store = StateObject(wrappedValue: s)
        } else if let idx = args.firstIndex(of: "-seedText"), idx + 1 < args.count {
            let seeded = args[idx + 1]
            let s = ScratchpadStore(initialOverrideNotes: [seeded])
            s.saveNow()
            _store = StateObject(wrappedValue: s)
        } else {
            _store = StateObject(wrappedValue: ScratchpadStore())
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView(
                store: store,
                openListOnLaunch: openListOnLaunch,
                previewStackFanOnLaunch: previewStackFanOnLaunch
            )
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .inactive || newPhase == .background {
                    store.saveNow()
                }
            }
        }
    }
}

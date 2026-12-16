import SwiftUI

@main
struct NotepadApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var store: ScratchpadStore

    init() {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-clearOnLaunch") {
            let s = ScratchpadStore(initialOverrideText: "")
            s.saveNow()
            _store = StateObject(wrappedValue: s)
        } else if let idx = args.firstIndex(of: "-seedText"), idx + 1 < args.count {
            let seeded = args[idx + 1]
            let s = ScratchpadStore(initialOverrideText: seeded)
            s.saveNow()
            _store = StateObject(wrappedValue: s)
        } else {
            _store = StateObject(wrappedValue: ScratchpadStore())
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView(store: store)
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase == .inactive || newPhase == .background {
                        store.saveNow()
                    }
                }
        }
    }
}

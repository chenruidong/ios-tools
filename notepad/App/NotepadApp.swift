import SwiftUI
import UIKit

final class NotepadAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // Enables silent APNs pushes for CloudKit CKSyncEngine without requesting user notification alerts.
        application.registerForRemoteNotifications()
        return true
    }
}

@main
struct NotepadApp: App {
    @UIApplicationDelegateAdaptor(NotepadAppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var store: ScratchpadStore

    private let openListOnLaunch: Bool
    private let previewStackFanOnLaunch: Bool

    init() {
        let args = ProcessInfo.processInfo.arguments
        self.openListOnLaunch = args.contains("-openNoteList")
        self.previewStackFanOnLaunch = args.contains("-previewStackFan")

        let isTestHost = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        let disableSync = isTestHost || args.contains("-disableCloudSync")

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
            let coordinator: NotesSyncCoordinating? = disableSync ? nil : CloudKitNotesSyncCoordinator()
            createdStore = ScratchpadStore(syncCoordinator: coordinator)
            createdStore.startSyncIfNeeded()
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
                switch newPhase {
                case .active:
                    store.handleSceneBecameActive()
                case .inactive, .background:
                    store.handleSceneEnteringBackground()
                @unknown default:
                    break
                }
            }
        }
    }
}

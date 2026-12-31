import AppKit
import Combine
import SwiftUI

enum MacNotepadCommand {
    case newNote
    case deleteCurrentNote
    case shareAsText
    case shareAsMarkdown
    case exportAsText
    case exportAsMarkdown
    case pasteIntoNote
    case copyAll
    case clearNote
    case undoAction
    case toggleSidebar
    case syncNow
    case increaseFontSize
    case decreaseFontSize
    case resetFontSize
}

@MainActor
final class MacNotepadCommandCenter: ObservableObject {
    let subject = PassthroughSubject<MacNotepadCommand, Never>()

    func send(_ command: MacNotepadCommand) {
        subject.send(command)
    }
}

@MainActor
final class NotepadMacAppDelegate: NSObject, NSApplicationDelegate {
    weak var store: ScratchpadStore?
    private var isTerminatingAfterFlush = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Enables silent APNs pushes for CloudKit CKSyncEngine without requesting notification alerts.
        NSApplication.shared.registerForRemoteNotifications()
    }

    func application(_ application: NSApplication, didReceiveRemoteNotification userInfo: [String: Any]) {
        store?.handleSceneBecameActive()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        store?.handleSceneBecameActive()
    }

    func applicationWillResignActive(_ notification: Notification) {
        store?.handleSceneEnteringBackground()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let store, !isTerminatingAfterFlush else {
            return .terminateNow
        }
        isTerminatingAfterFlush = true
        store.saveNow()

        Task { @MainActor in
            await withTaskGroup(of: Void.self) { group in
                group.addTask {
                    await store.flushForTermination()
                }
                group.addTask {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                }
                _ = await group.next()
                group.cancelAll()
            }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag, let mainWindow = sender.windows.first(where: { $0.canBecomeMain }) {
            mainWindow.makeKeyAndOrderFront(self)
        }
        return true
    }
}

@main
struct NotepadMacApp: App {
    @NSApplicationDelegateAdaptor(NotepadMacAppDelegate.self) private var appDelegate
    @StateObject private var store: ScratchpadStore
    @StateObject private var commands = MacNotepadCommandCenter()

    init() {
        let args = ProcessInfo.processInfo.arguments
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

        _store = StateObject(wrappedValue: createdStore)
    }

    var body: some Scene {
        Window("Notepad", id: "main") {
            MacContentView(store: store, commands: commands)
                .onAppear {
                    appDelegate.store = store
                }
                .onOpenURL { url in
                    if NotepadURL.isNewNote(url) {
                        store.startNewNoteFromAction()
                    }
                }
        }
        .defaultSize(width: 840, height: 580)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Note") {
                    commands.send(.newNote)
                }
                .keyboardShortcut("n", modifiers: .command)

                Button("Delete Current Note") {
                    commands.send(.deleteCurrentNote)
                }
                .keyboardShortcut(.delete, modifiers: [.command, .option])
                .disabled(!store.hasMultipleNotes && store.text.isEmpty)
            }

            CommandGroup(replacing: .saveItem) {
                Button("Share .txt File…") {
                    commands.send(.shareAsText)
                }
                .disabled(store.text.isEmpty)

                Button("Share .md File…") {
                    commands.send(.shareAsMarkdown)
                }
                .disabled(store.text.isEmpty)

                Divider()

                Button("Save as Plain Text (.txt)…") {
                    commands.send(.exportAsText)
                }
                .keyboardShortcut("e", modifiers: .command)
                .disabled(store.text.isEmpty)

                Button("Save as Markdown (.md)…") {
                    commands.send(.exportAsMarkdown)
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(store.text.isEmpty)
            }

            CommandGroup(after: .pasteboard) {
                Divider()

                Button("Paste into Note") {
                    commands.send(.pasteIntoNote)
                }
                .keyboardShortcut("v", modifiers: [.command, .shift])

                Button("Copy All") {
                    commands.send(.copyAll)
                }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(store.text.isEmpty)

                Button("Clear Note") {
                    commands.send(.clearNote)
                }
                .keyboardShortcut(.delete, modifiers: [.command, .shift])
                .disabled(store.text.isEmpty)

                if store.canUndo {
                    Button("Restore Cleared Text") {
                        commands.send(.undoAction)
                    }
                }
            }

            CommandGroup(after: .sidebar) {
                Button("Toggle Notes Sidebar") {
                    commands.send(.toggleSidebar)
                }
                .keyboardShortcut("l", modifiers: [.command, .shift])

                Button("Sync with iCloud") {
                    commands.send(.syncNow)
                }
                .keyboardShortcut("r", modifiers: .command)

                Divider()

                Button("Bigger Text") {
                    commands.send(.increaseFontSize)
                }
                .keyboardShortcut("+", modifiers: .command)

                Button("Smaller Text") {
                    commands.send(.decreaseFontSize)
                }
                .keyboardShortcut("-", modifiers: .command)

                Button("Actual Size") {
                    commands.send(.resetFontSize)
                }
                .keyboardShortcut("0", modifiers: .command)
            }
        }
    }
}

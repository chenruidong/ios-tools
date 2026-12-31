import XCTest
@testable import Notepad

@MainActor
final class NotepadTests: XCTestCase {
    private var tempDir: URL!

    override func setUp() {
        super.setUp()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("NotepadTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        super.tearDown()
    }

    func testDefaultSingleNoteHidesList() {
        let store = ScratchpadStore(directoryURL: tempDir)
        XCTAssertEqual(store.notes.count, 1)
        XCTAssertFalse(store.hasMultipleNotes)
        XCTAssertEqual(store.text, "")
    }

    func testLegacyV1MigrationFromScratchpadTxt() throws {
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let legacyURL = tempDir.appendingPathComponent("scratchpad.txt")
        try "Legacy note line 1\nLine 2".write(to: legacyURL, atomically: true, encoding: .utf8)

        let store = ScratchpadStore(directoryURL: tempDir)
        XCTAssertEqual(store.notes.count, 1)
        XCTAssertFalse(store.hasMultipleNotes)
        XCTAssertEqual(store.text, "Legacy note line 1\nLine 2")
        XCTAssertEqual(store.notes[0].displayTitle, "Legacy note line 1")

        store.saveNow()
        let reloaded = ScratchpadStore(directoryURL: tempDir)
        XCTAssertEqual(reloaded.text, "Legacy note line 1\nLine 2")
    }

    func testCreateSwitchAndPersistMultipleNotes() {
        let store = ScratchpadStore(directoryURL: tempDir)
        store.text = "Shopping list\nMilk\nEggs"
        let firstID = store.activeNoteID

        let second = store.createNewNote()
        XCTAssertTrue(store.hasMultipleNotes)
        XCTAssertEqual(store.notes.count, 2)
        XCTAssertEqual(store.activeNoteID, second.id)
        XCTAssertEqual(store.text, "")

        store.text = "Flight confirmation\nABC123"
        store.saveNow()

        // Switch back to first note
        store.selectNote(id: firstID)
        XCTAssertEqual(store.activeNoteID, firstID)
        XCTAssertEqual(store.text, "Shopping list\nMilk\nEggs")
        store.saveNow()

        // Reload from disk preserves both notes and active selection
        let reloaded = ScratchpadStore(directoryURL: tempDir)
        XCTAssertEqual(reloaded.notes.count, 2)
        XCTAssertEqual(reloaded.activeNoteID, firstID)
        XCTAssertEqual(reloaded.text, "Shopping list\nMilk\nEggs")
        XCTAssertEqual(reloaded.notes[0].displayTitle, "Flight confirmation")
        XCTAssertEqual(reloaded.notes[1].displayTitle, "Shopping list")
    }

    func testTitleIsAlwaysFirstLine() {
        XCTAssertEqual(NoteItem(text: "First line\nSecond line").displayTitle, "First line")
        XCTAssertEqual(NoteItem(text: "   Trimmed title   \nBody").displayTitle, "Trimmed title")
        XCTAssertEqual(NoteItem(text: "\n\nFallback line\nNext").displayTitle, "Fallback line")
        XCTAssertEqual(NoteItem(text: "   \n  ").displayTitle, "Untitled")
        XCTAssertEqual(NoteItem(text: "").displayTitle, "Untitled")
    }

    func testDeleteNotesRestoresSingleNoteAndNeverEmpties() {
        let store = ScratchpadStore(directoryURL: tempDir)
        store.text = "First"
        let second = store.createNewNote()
        store.text = "Second"
        XCTAssertTrue(store.hasMultipleNotes)

        store.deleteNote(id: second.id)
        XCTAssertEqual(store.notes.count, 1)
        XCTAssertFalse(store.hasMultipleNotes)
        XCTAssertEqual(store.text, "First")

        // Deleting the last remaining note replaces it with a fresh empty note
        store.deleteNote(id: store.activeNoteID)
        XCTAssertEqual(store.notes.count, 1)
        XCTAssertEqual(store.text, "")
    }

    func testStackScrubMath() {
        XCTAssertNil(StackScrubMath.highlightedIndex(translationY: 10, itemCount: 4))
        XCTAssertNil(StackScrubMath.highlightedIndex(translationY: -10, itemCount: 4))
        XCTAssertEqual(StackScrubMath.highlightedIndex(translationY: -24, itemCount: 4), 0)
        XCTAssertEqual(StackScrubMath.highlightedIndex(translationY: -70, itemCount: 4), 1)
        XCTAssertEqual(StackScrubMath.highlightedIndex(translationY: -120, itemCount: 4), 2)
        XCTAssertEqual(StackScrubMath.highlightedIndex(translationY: -500, itemCount: 4), 3)

        XCTAssertEqual(StackScrubMath.visibleIndices(itemCount: 4, highlightedIndex: 1, maxVisible: 7), [0, 1, 2, 3])
        XCTAssertEqual(StackScrubMath.visibleIndices(itemCount: 12, highlightedIndex: 6, maxVisible: 7), [3, 4, 5, 6, 7, 8, 9])
        XCTAssertEqual(StackScrubMath.visibleIndices(itemCount: 12, highlightedIndex: 11, maxVisible: 7), [5, 6, 7, 8, 9, 10, 11])
    }

    func testPasteIntoEmptyScratchpad() {
        let store = ScratchpadStore(directoryURL: tempDir)
        let range = store.insertPasted("First clip", at: nil, isFocused: false)
        XCTAssertEqual(store.text, "First clip")
        XCTAssertEqual(range, NSRange(location: 10, length: 0))
        XCTAssertTrue(store.canUndo)
    }

    func testPasteUnfocusedAppendsWithNewline() {
        let store = ScratchpadStore(directoryURL: tempDir)
        store.text = "First line"
        store.insertPasted("Second line", at: NSRange(location: 2, length: 0), isFocused: false)
        XCTAssertEqual(store.text, "First line\nSecond line")

        store.text = "Ends with newline\n"
        store.insertPasted("Third", at: nil, isFocused: false)
        XCTAssertEqual(store.text, "Ends with newline\nThird")
    }

    func testPasteFocusedInsertsAtCursorAndReplacesSelection() {
        let store = ScratchpadStore(directoryURL: tempDir)
        store.text = "Hello world"

        let r1 = store.insertPasted(" sweet", at: NSRange(location: 5, length: 0), isFocused: true)
        XCTAssertEqual(store.text, "Hello sweet world")
        XCTAssertEqual(r1, NSRange(location: 11, length: 0))

        let r2 = store.insertPasted("fast", at: NSRange(location: 6, length: 5), isFocused: true)
        XCTAssertEqual(store.text, "Hello fast world")
        XCTAssertEqual(r2, NSRange(location: 10, length: 0))
    }

    func testClearAndUndo() {
        let store = ScratchpadStore(directoryURL: tempDir)
        store.text = "Keep me safe"
        store.saveNow()

        XCTAssertTrue(store.clear())
        XCTAssertEqual(store.text, "")
        XCTAssertTrue(store.canUndo)
        store.saveNow()

        let reloadedCleared = ScratchpadStore(directoryURL: tempDir)
        XCTAssertEqual(reloadedCleared.text, "")

        let restoredRange = store.undoLastAction()
        XCTAssertEqual(store.text, "Keep me safe")
        XCTAssertEqual(restoredRange, NSRange(location: 12, length: 0))
        XCTAssertFalse(store.canUndo)
        store.saveNow()

        let reloadedRestored = ScratchpadStore(directoryURL: tempDir)
        XCTAssertEqual(reloadedRestored.text, "Keep me safe")
    }

    func testClearWhenEmptyReturnsFalse() {
        let store = ScratchpadStore(directoryURL: tempDir)
        XCTAssertFalse(store.clear())
        XCTAssertFalse(store.canUndo)
    }

    func testActionButtonStartsNewNoteAndReusesBlankNote() {
        let store = ScratchpadStore(directoryURL: tempDir)
        store.text = "Existing note"
        let firstID = store.activeNoteID

        // Non-empty active note -> creates new blank note and requests editor focus
        XCTAssertTrue(store.startNewNoteFromAction())
        XCTAssertEqual(store.notes.count, 2)
        XCTAssertNotEqual(store.activeNoteID, firstID)
        XCTAssertEqual(store.text, "")
        XCTAssertTrue(store.consumePendingActionFocus())
        XCTAssertFalse(store.consumePendingActionFocus())

        // Pressing Action Button again while already on a blank note -> reuses it
        let secondID = store.activeNoteID
        XCTAssertFalse(store.startNewNoteFromAction())
        XCTAssertEqual(store.notes.count, 2)
        XCTAssertEqual(store.activeNoteID, secondID)
        XCTAssertTrue(store.consumePendingActionFocus())
    }

    func testNotepadURLParsing() {
        XCTAssertTrue(NotepadURL.isNewNote(URL(string: "notepad://new")!))
        XCTAssertTrue(NotepadURL.isNewNote(URL(string: "NOTEPAD://NEW")!))
        XCTAssertTrue(NotepadURL.isNewNote(URL(string: "notepad:///new")!))
        XCTAssertFalse(NotepadURL.isNewNote(URL(string: "notepad://other")!))
        XCTAssertFalse(NotepadURL.isNewNote(URL(string: "https://example.com/new")!))
    }

    // MARK: - iCloud Sync & Unified Merge Tests

    func testUnifiedMergePreservesExistingNotesFromBothDevices() {
        let t1 = Date(timeIntervalSince1970: 1_700_000_100)
        let t2 = Date(timeIntervalSince1970: 1_700_000_200)
        let t3 = Date(timeIntervalSince1970: 1_700_000_300)

        let iPhoneNote = NoteItem(text: "iPhone note", createdAt: t1, updatedAt: t1)
        let iPadNote = NoteItem(text: "iPad note", createdAt: t2, updatedAt: t2)
        let newerIPadNote = NoteItem(text: "Newer iPad note", createdAt: t3, updatedAt: t3)

        let result = NoteMergeEngine.mergeRemote(
            localNotes: [iPhoneNote],
            activeNoteID: iPhoneNote.id,
            remoteUpserts: [iPadNote, newerIPadNote],
            remoteDeletes: [],
            pendingDeletes: [],
            untouchedInitialPlaceholderID: nil
        )

        XCTAssertTrue(result.didChange)
        XCTAssertFalse(result.replacedPlaceholder)
        XCTAssertEqual(result.notes.count, 3)
        XCTAssertEqual(result.notes.map(\.id), [newerIPadNote.id, iPadNote.id, iPhoneNote.id])
        // Active note stays focused on what the user was viewing
        XCTAssertEqual(result.activeNoteID, iPhoneNote.id)
    }

    func testRemoteSyncReplacesUntouchedBlankPlaceholder() {
        let store = ScratchpadStore(directoryURL: tempDir)
        XCTAssertEqual(store.notes.count, 1)
        XCTAssertTrue(store.notes[0].isBlank)

        let remoteNote = NoteItem(
            text: "Synced from iPhone",
            createdAt: Date(timeIntervalSince1970: 1_700_000_500),
            updatedAt: Date(timeIntervalSince1970: 1_700_000_500)
        )
        store.applyRemoteChanges(upserted: [remoteNote], deleted: [])

        XCTAssertEqual(store.notes.count, 1)
        XCTAssertEqual(store.activeNoteID, remoteNote.id)
        XCTAssertEqual(store.text, "Synced from iPhone")
    }

    func testRemoteUpdateUpdatesActiveNoteWithoutTriggeringUploadLoop() {
        let spy = SpySyncCoordinator()
        let store = ScratchpadStore(directoryURL: tempDir, syncCoordinator: spy)
        store.text = "Original text"
        let id = store.activeNoteID
        let createdAt = store.notes[0].createdAt
        let remoteTime = Date().addingTimeInterval(60)
        spy.reset()

        let remoteUpdated = NoteItem(id: id, text: "Edited on iPad", createdAt: createdAt, updatedAt: remoteTime)
        store.applyRemoteChanges(upserted: [remoteUpdated], deleted: [])

        XCTAssertEqual(store.text, "Edited on iPad")
        XCTAssertTrue(spy.changedEvents.isEmpty, "Applying a remote update must not re-enqueue an upload")
    }

    func testRemoteUpdateIgnoresStaleOlderVersion() {
        let store = ScratchpadStore(directoryURL: tempDir)
        store.text = "Newer local edit"
        let id = store.activeNoteID
        let olderTime = Date().addingTimeInterval(-300)

        let staleRemote = NoteItem(id: id, text: "Stale remote text", createdAt: olderTime, updatedAt: olderTime)
        store.applyRemoteChanges(upserted: [staleRemote], deleted: [])

        XCTAssertEqual(store.text, "Newer local edit")
    }

    func testConflictResolutionPreservesBothNonEmptyDivergentEdits() {
        let id = UUID()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let local = NoteItem(id: id, text: "Edited offline on iPhone", createdAt: t0, updatedAt: t0.addingTimeInterval(20))
        let server = NoteItem(id: id, text: "Edited offline on iPad", createdAt: t0, updatedAt: t0.addingTimeInterval(10))

        let res = NoteMergeEngine.resolveConflict(local: local, server: server)
        XCTAssertEqual(res.resolvedPrimary.id, id)
        XCTAssertEqual(res.resolvedPrimary.text, "Edited offline on iPhone")
        XCTAssertTrue(res.shouldReuploadPrimary)
        XCTAssertNotNil(res.conflictCopy)
        XCTAssertEqual(res.conflictCopy?.text, "Edited offline on iPad")
        XCTAssertNotEqual(res.conflictCopy?.id, id)
    }

    func testPendingLocalDeleteNotResurrectedByStaleFetch() {
        let noteA = NoteItem(text: "Keep me")
        let deletedB = NoteItem(text: "Deleted locally")

        let result = NoteMergeEngine.mergeRemote(
            localNotes: [noteA],
            activeNoteID: noteA.id,
            remoteUpserts: [deletedB],
            remoteDeletes: [],
            pendingDeletes: [deletedB.id],
            untouchedInitialPlaceholderID: nil
        )

        XCTAssertFalse(result.didChange)
        XCTAssertEqual(result.notes.map(\.id), [noteA.id])
    }

    func testSyncCoordinatorReceivesEditPasteClearDeleteSignals() {
        let spy = SpySyncCoordinator()
        let store = ScratchpadStore(directoryURL: tempDir, syncCoordinator: spy)
        store.startSyncIfNeeded()
        XCTAssertTrue(spy.started)

        // Typing emits debounced (non-immediate) change
        store.text = "Hello"
        XCTAssertEqual(spy.changedEvents.last?.immediate, false)

        // Paste emits immediate change
        store.insertPasted(" world", at: NSRange(location: 5, length: 0), isFocused: true)
        XCTAssertEqual(spy.changedEvents.last?.immediate, true)

        // Clear emits immediate blank change
        XCTAssertTrue(store.clear())
        XCTAssertEqual(spy.changedEvents.last?.isBlank, true)
        XCTAssertEqual(spy.changedEvents.last?.immediate, true)

        // Delete emits delete signal
        let idToDelete = store.activeNoteID
        store.deleteNote(id: idToDelete)
        XCTAssertEqual(spy.deletedIDs, [idToDelete])
    }

    // MARK: - Note Export (.txt / .md) Tests

    func testExportFormatsHaveExpectedExtensionsAndUTTypes() {
        XCTAssertEqual(NoteExportFormat.txt.fileExtension, "txt")
        XCTAssertEqual(NoteExportFormat.md.fileExtension, "md")
        XCTAssertEqual(NoteExportFormat.txt.contentType.preferredFilenameExtension, "txt")
        XCTAssertEqual(NoteExportFormat.md.contentType.preferredFilenameExtension, "md")
        XCTAssertTrue(NoteExportFormat.md.contentType.conforms(to: .plainText))
    }

    func testExportFilenameSanitization() {
        XCTAssertEqual(
            NoteExport.suggestedFilename(forTitle: "Meeting Notes", format: .txt),
            "Meeting Notes.txt"
        )
        XCTAssertEqual(
            NoteExport.suggestedFilename(forTitle: "## Project Plan", format: .md),
            "Project Plan.md"
        )
        XCTAssertEqual(
            NoteExport.suggestedFilename(forTitle: "Q4 / Budget: 2026 *final*?", format: .txt),
            "Q4 Budget 2026 final.txt"
        )
        XCTAssertEqual(
            NoteExport.suggestedFilename(forTitle: "   ...   ", format: .md),
            "Untitled.md"
        )
        XCTAssertEqual(
            NoteExport.suggestedFilename(forTitle: "", format: .txt),
            "Untitled.txt"
        )
        XCTAssertEqual(
            NoteExport.suggestedFilename(forTitle: "测量化学信号", format: .md),
            "测量化学信号.md"
        )

        let veryLongTitle = String(repeating: "a", count: 120)
        let stem = NoteExport.suggestedBaseFilename(forTitle: veryLongTitle)
        XCTAssertEqual(stem.count, NoteExport.maxBaseFilenameLength)
    }

    func testExportDataRoundTripUTF8() {
        let body = "# Notes\n- Item 1\n- 测量化学信号 ✨\n"
        let data = NoteExport.exportData(for: body)
        XCTAssertEqual(String(data: data, encoding: .utf8), body)

        let note = NoteItem(text: body)
        XCTAssertEqual(note.suggestedExportFilename(format: .md), "Notes.md")
        XCTAssertEqual(note.suggestedExportFilename(format: .txt), "Notes.txt")
    }

    func testWriteTemporaryExportFileForNativeShare() throws {
        let txtURL = try NoteExport.writeTemporaryExportFile(
            text: "Meeting / Notes\nAction items",
            title: "Meeting / Notes",
            format: .txt,
            baseDirectory: tempDir
        )
        XCTAssertEqual(txtURL.lastPathComponent, "Meeting Notes.txt")
        XCTAssertEqual(try String(contentsOf: txtURL, encoding: .utf8), "Meeting / Notes\nAction items")

        let mdURL = try NoteExport.writeTemporaryExportFile(
            text: "# Weekly Plan\n- Ship 1.6.1",
            title: "# Weekly Plan",
            format: .md,
            baseDirectory: tempDir
        )
        XCTAssertEqual(mdURL.lastPathComponent, "Weekly Plan.md")
        XCTAssertEqual(try String(contentsOf: mdURL, encoding: .utf8), "# Weekly Plan\n- Ship 1.6.1")
        XCTAssertNotEqual(txtURL.deletingLastPathComponent(), mdURL.deletingLastPathComponent())
    }
}

@MainActor
private final class SpySyncCoordinator: NotesSyncCoordinating {
    struct ChangeEvent {
        let id: UUID
        let isBlank: Bool
        let immediate: Bool
    }

    var started = false
    var changedEvents: [ChangeEvent] = []
    var flushedIDs: [UUID] = []
    var deletedIDs: [UUID] = []
    var fetchReasons: [String] = []
    var backgroundFlushed = false

    func reset() {
        changedEvents.removeAll()
        flushedIDs.removeAll()
        deletedIDs.removeAll()
        fetchReasons.removeAll()
        backgroundFlushed = false
    }

    func start(store: ScratchpadStore) { started = true }
    func noteDidChange(id: UUID, isBlank: Bool, immediate: Bool) {
        changedEvents.append(ChangeEvent(id: id, isBlank: isBlank, immediate: immediate))
    }
    func flushPendingChangeIfNeeded(id: UUID) { flushedIDs.append(id) }
    func noteDidDelete(id: UUID) { deletedIDs.append(id) }
    func fetchChangesIfNeeded(reason: String) { fetchReasons.append(reason) }
    func flushForBackground() { backgroundFlushed = true }
}

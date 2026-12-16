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

        let reloadedCleared = ScratchpadStore(directoryURL: tempDir)
        XCTAssertEqual(reloadedCleared.text, "")

        let restoredRange = store.undoLastAction()
        XCTAssertEqual(store.text, "Keep me safe")
        XCTAssertEqual(restoredRange, NSRange(location: 12, length: 0))
        XCTAssertFalse(store.canUndo)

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
}

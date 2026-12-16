import XCTest
@testable import Notepad

@MainActor
final class NotepadTests: XCTestCase {
    private var tempDir: URL!
    private var fileURL: URL!

    override func setUp() {
        super.setUp()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("NotepadTests-\(UUID().uuidString)", isDirectory: true)
        fileURL = tempDir.appendingPathComponent("scratchpad.txt")
    }

    override func tearDown() {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        super.tearDown()
    }

    func testPersistenceAcrossLaunches() {
        let store1 = ScratchpadStore(fileURL: fileURL)
        store1.text = "Hello scratchpad\nLine 2"
        store1.saveNow()

        let store2 = ScratchpadStore(fileURL: fileURL)
        XCTAssertEqual(store2.text, "Hello scratchpad\nLine 2")
    }

    func testPasteIntoEmptyScratchpad() {
        let store = ScratchpadStore(fileURL: fileURL)
        let range = store.insertPasted("First clip", at: nil, isFocused: false)
        XCTAssertEqual(store.text, "First clip")
        XCTAssertEqual(range, NSRange(location: 10, length: 0))
        XCTAssertTrue(store.canUndo)
    }

    func testPasteUnfocusedAppendsWithNewline() {
        let store = ScratchpadStore(fileURL: fileURL)
        store.text = "First line"
        store.insertPasted("Second line", at: NSRange(location: 2, length: 0), isFocused: false)
        XCTAssertEqual(store.text, "First line\nSecond line")

        store.text = "Ends with newline\n"
        store.insertPasted("Third", at: nil, isFocused: false)
        XCTAssertEqual(store.text, "Ends with newline\nThird")
    }

    func testPasteFocusedInsertsAtCursorAndReplacesSelection() {
        let store = ScratchpadStore(fileURL: fileURL)
        store.text = "Hello world"

        // Insert at cursor between "Hello" and " world"
        let r1 = store.insertPasted(" sweet", at: NSRange(location: 5, length: 0), isFocused: true)
        XCTAssertEqual(store.text, "Hello sweet world")
        XCTAssertEqual(r1, NSRange(location: 11, length: 0))

        // Replace "sweet" with "fast"
        let r2 = store.insertPasted("fast", at: NSRange(location: 6, length: 5), isFocused: true)
        XCTAssertEqual(store.text, "Hello fast world")
        XCTAssertEqual(r2, NSRange(location: 10, length: 0))
    }

    func testClearAndUndo() {
        let store = ScratchpadStore(fileURL: fileURL)
        store.text = "Keep me safe"
        store.saveNow()

        XCTAssertTrue(store.clear())
        XCTAssertEqual(store.text, "")
        XCTAssertTrue(store.canUndo)

        // Verify empty state persisted
        let reloadedCleared = ScratchpadStore(fileURL: fileURL)
        XCTAssertEqual(reloadedCleared.text, "")

        // Undo restores original text and persists
        let restoredRange = store.undoLastAction()
        XCTAssertEqual(store.text, "Keep me safe")
        XCTAssertEqual(restoredRange, NSRange(location: 12, length: 0))
        XCTAssertFalse(store.canUndo)

        let reloadedRestored = ScratchpadStore(fileURL: fileURL)
        XCTAssertEqual(reloadedRestored.text, "Keep me safe")
    }

    func testClearWhenEmptyReturnsFalse() {
        let store = ScratchpadStore(fileURL: fileURL)
        XCTAssertFalse(store.clear())
        XCTAssertFalse(store.canUndo)
    }
}

import Foundation

struct NoteItem: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var text: String
    let createdAt: Date
    var updatedAt: Date

    init(id: UUID = UUID(), text: String = "", createdAt: Date = Date(), updatedAt: Date? = nil) {
        self.id = id
        self.text = text
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
    }

    /// Title is always derived from the first line of the text (falling back to the first
    /// non-empty line if leading blank lines exist, or "Untitled" when empty).
    var displayTitle: String {
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        if let first = lines.first {
            let trimmed = first.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        for line in lines.dropFirst() {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return "Untitled"
    }

    var isBlank: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func suggestedExportFilename(format: NoteExportFormat) -> String {
        NoteExport.suggestedFilename(forTitle: displayTitle, format: format)
    }
}

private struct NotesDocument: Codable, Sendable {
    var notes: [NoteItem]
    var activeNoteID: UUID
}

/// Off-main-thread coalescing JSON writer so interactive edits never block `@MainActor`
/// on `JSONEncoder` or atomic `fsync`, while still supporting synchronous flush on backgrounding.
private final class LocalNotesWriter: @unchecked Sendable {
    private let queue = DispatchQueue(label: "notepad.local-io", qos: .utility)
    private let lock = NSLock()
    private var latest: (document: NotesDocument, url: URL)?
    private var isScheduled = false

    func enqueue(_ document: NotesDocument, to url: URL) {
        lock.lock()
        latest = (document, url)
        let shouldDispatch = !isScheduled
        isScheduled = true
        lock.unlock()

        if shouldDispatch {
            queue.async { [weak self] in
                self?.drain()
            }
        }
    }

    func flush() {
        queue.sync {}
    }

    private func drain() {
        while true {
            lock.lock()
            guard let job = latest else {
                isScheduled = false
                lock.unlock()
                return
            }
            latest = nil
            lock.unlock()

            Self.writeSync(job.document, to: job.url)
        }
    }

    static func writeSync(_ document: NotesDocument, to url: URL) {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(document) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

enum StackScrubMath {
    /// Maps vertical drag translation (negative = upward from the floating button) to a 0-based
    /// index into `notes` (0 = bottom-most item closest to the button, ascending upward).
    /// Returns `nil` when the finger is still down in the cancel zone on/below the button.
    static func highlightedIndex(
        translationY: CGFloat,
        itemCount: Int,
        activationOffset: CGFloat = 24,
        stepHeight: CGFloat = 46
    ) -> Int? {
        guard itemCount > 0, stepHeight > 0 else { return nil }
        let upwardDistance = -translationY
        guard upwardDistance >= activationOffset else { return nil }
        let rawIndex = Int((upwardDistance - activationOffset) / stepHeight)
        return min(max(0, rawIndex), itemCount - 1)
    }

    /// Computes a contiguous visible window of indices so large note lists remain easy to scrub.
    static func visibleIndices(
        itemCount: Int,
        highlightedIndex: Int?,
        maxVisible: Int = 7
    ) -> [Int] {
        guard itemCount > 0 else { return [] }
        if itemCount <= maxVisible {
            return Array(0..<itemCount)
        }
        let anchor = highlightedIndex ?? 0
        let half = maxVisible / 2
        let maxStart = itemCount - maxVisible
        let start = min(max(0, anchor - half), maxStart)
        return Array(start..<(start + maxVisible))
    }
}

@MainActor
final class ScratchpadStore: ObservableObject {
    @Published private(set) var notes: [NoteItem]
    @Published private(set) var activeNoteID: UUID
    @Published var text: String {
        didSet {
            guard !isSwitchingNote, !isApplyingRemoteUpdate, text != oldValue else { return }
            untouchedInitialPlaceholderID = nil
            let editedID = activeNoteID
            let editedIsBlank = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            syncActiveNoteText(text)
            scheduleSave()
            syncCoordinator?.noteDidChange(id: editedID, isBlank: editedIsBlank, immediate: false)
        }
    }

    @Published private(set) var undoSnapshot: String?
    @Published private(set) var actionRequestToken = UUID()
    @Published private(set) var syncStatus: NotesSyncStatus = .idle
    private(set) var hasPendingActionFocus = false

    var canUndo: Bool {
        undoSnapshot != nil
    }

    var hasMultipleNotes: Bool {
        notes.count > 1
    }

    var activeNoteIndex: Int {
        notes.firstIndex(where: { $0.id == activeNoteID }) ?? 0
    }

    let directoryURL: URL
    var notesFileURL: URL { directoryURL.appendingPathComponent("notes.json") }
    var legacyFileURL: URL { directoryURL.appendingPathComponent("scratchpad.txt") }

    private let localWriter = LocalNotesWriter()
    private let syncCoordinator: NotesSyncCoordinating?
    private var pendingSaveTask: Task<Void, Never>?
    private var isSwitchingNote = false
    private var isApplyingRemoteUpdate = false
    private var untouchedInitialPlaceholderID: UUID?

    init(
        directoryURL: URL? = nil,
        initialOverrideNotes: [String]? = nil,
        syncCoordinator: NotesSyncCoordinating? = nil
    ) {
        let resolvedDir = directoryURL ?? Self.defaultDirectoryURL()
        self.directoryURL = resolvedDir
        self.syncCoordinator = syncCoordinator

        let notesURL = resolvedDir.appendingPathComponent("notes.json")
        let legacyURL = resolvedDir.appendingPathComponent("scratchpad.txt")

        if let overrideTexts = initialOverrideNotes, !overrideTexts.isEmpty {
            let now = Date()
            let seeded = overrideTexts.enumerated().map { idx, body in
                NoteItem(text: body, createdAt: now.addingTimeInterval(Double(-idx)))
            }
            self.notes = seeded
            self.activeNoteID = seeded[0].id
            self.text = seeded[0].text
            self.untouchedInitialPlaceholderID = nil
        } else if let loaded = Self.loadDocument(from: notesURL), !loaded.notes.isEmpty {
            self.notes = loaded.notes
            if let match = loaded.notes.first(where: { $0.id == loaded.activeNoteID }) {
                self.activeNoteID = match.id
                self.text = match.text
            } else {
                self.activeNoteID = loaded.notes[0].id
                self.text = loaded.notes[0].text
            }
            if loaded.notes.count == 1 && loaded.notes[0].isBlank {
                self.untouchedInitialPlaceholderID = loaded.notes[0].id
            }
        } else if let legacyText = try? String(contentsOf: legacyURL, encoding: .utf8) {
            // Migrate existing v1.0.0 scratchpad.txt into the initial single note.
            let initial = NoteItem(text: legacyText)
            self.notes = [initial]
            self.activeNoteID = initial.id
            self.text = initial.text
            self.untouchedInitialPlaceholderID = initial.isBlank ? initial.id : nil
        } else {
            let initial = NoteItem(text: "")
            self.notes = [initial]
            self.activeNoteID = initial.id
            self.text = ""
            self.untouchedInitialPlaceholderID = initial.id
        }
    }

    static func defaultDirectoryURL() -> URL {
        let fm = FileManager.default
        let base = (try? fm.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? fm.temporaryDirectory
        return base.appendingPathComponent("Notepad", isDirectory: true)
    }

    func startSyncIfNeeded() {
        syncCoordinator?.start(store: self)
    }

    func handleSceneBecameActive() {
        syncCoordinator?.fetchChangesIfNeeded(reason: "scene-active")
    }

    func handleSceneEnteringBackground() {
        saveNow()
        syncCoordinator?.flushForBackground()
    }

    func syncNow() {
        saveAsync()
        syncCoordinator?.fetchChangesIfNeeded(reason: "manual")
    }

    func flushForTermination() async {
        saveNow()
        await syncCoordinator?.flushForTermination()
    }

    func updateSyncStatus(_ status: NotesSyncStatus) {
        if syncStatus != status {
            syncStatus = status
        }
    }

    @discardableResult
    func createNewNote() -> NoteItem {
        let previousID = activeNoteID
        let previousWasEdited = syncActiveNoteText(text)
        let previousIsBlank = notes.first(where: { $0.id == previousID })?.isBlank ?? true

        untouchedInitialPlaceholderID = nil
        let note = NoteItem(text: "")
        notes.insert(note, at: 0)
        undoSnapshot = nil
        switchToNote(note)
        saveAsync()

        if previousWasEdited {
            syncCoordinator?.noteDidChange(id: previousID, isBlank: previousIsBlank, immediate: true)
        } else {
            syncCoordinator?.flushPendingChangeIfNeeded(id: previousID)
        }
        return note
    }

    /// Triggered by the iPhone Action Button, Control Center control, Shortcut, or `notepad://new`.
    /// Creates a fresh blank note if the current note has content, or reuses the current note when
    /// it is already blank, then signals the UI to focus the editor immediately.
    @discardableResult
    func startNewNoteFromAction() -> Bool {
        let createdNew: Bool
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            undoSnapshot = nil
            if !text.isEmpty {
                text = ""
                saveAsync()
            }
            createdNew = false
        } else {
            createNewNote()
            createdNew = true
        }
        hasPendingActionFocus = true
        actionRequestToken = UUID()
        return createdNew
    }

    func consumePendingActionFocus() -> Bool {
        guard hasPendingActionFocus else { return false }
        hasPendingActionFocus = false
        return true
    }

    func selectNote(id: UUID) {
        guard id != activeNoteID, let target = notes.first(where: { $0.id == id }) else {
            return
        }
        let previousID = activeNoteID
        let previousWasEdited = syncActiveNoteText(text)
        let previousIsBlank = notes.first(where: { $0.id == previousID })?.isBlank ?? true

        undoSnapshot = nil
        switchToNote(target)
        saveAsync()

        if previousWasEdited {
            syncCoordinator?.noteDidChange(id: previousID, isBlank: previousIsBlank, immediate: true)
        } else {
            syncCoordinator?.flushPendingChangeIfNeeded(id: previousID)
        }
    }

    func deleteNote(id: UUID) {
        guard let idx = notes.firstIndex(where: { $0.id == id }) else { return }
        deleteNotes(at: IndexSet(integer: idx))
    }

    func deleteNotes(at offsets: IndexSet) {
        guard !offsets.isEmpty else { return }
        syncActiveNoteText(text)

        let wasActiveDeleted = offsets.contains(where: { idx in
            notes.indices.contains(idx) && notes[idx].id == activeNoteID
        })
        let previousActiveIdx = activeNoteIndex
        var deletedIDs: [UUID] = []

        for idx in offsets.sorted(by: >) where notes.indices.contains(idx) {
            deletedIDs.append(notes[idx].id)
            notes.remove(at: idx)
        }

        if notes.isEmpty {
            let replacement = NoteItem(text: "")
            notes = [replacement]
            undoSnapshot = nil
            untouchedInitialPlaceholderID = replacement.id
            switchToNote(replacement)
        } else if wasActiveDeleted {
            let nextIdx = min(previousActiveIdx, notes.count - 1)
            undoSnapshot = nil
            switchToNote(notes[nextIdx])
        }

        saveAsync()
        for deletedID in deletedIDs {
            syncCoordinator?.noteDidDelete(id: deletedID)
        }
    }

    /// Inserts pasted text at the active cursor/selection if focused, or appends cleanly to the end otherwise.
    /// Returns the updated UTF-16 selection range for the text view.
    @discardableResult
    func insertPasted(_ pasted: String, at selection: NSRange?, isFocused: Bool) -> NSRange {
        guard !pasted.isEmpty else {
            let len = (text as NSString).length
            return selection ?? NSRange(location: len, length: 0)
        }

        untouchedInitialPlaceholderID = nil
        undoSnapshot = text
        let nsText = text as NSString
        let totalLength = nsText.length

        if isFocused, let rawRange = selection {
            let safeLocation = min(max(0, rawRange.location), totalLength)
            let safeLength = min(max(0, rawRange.length), totalLength - safeLocation)
            let safeRange = NSRange(location: safeLocation, length: safeLength)

            let updated = nsText.replacingCharacters(in: safeRange, with: pasted)
            text = updated
            saveAsync()
            syncCoordinator?.noteDidChange(id: activeNoteID, isBlank: updated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, immediate: true)

            let pastedLength = (pasted as NSString).length
            return NSRange(location: safeLocation + pastedLength, length: 0)
        }

        if text.isEmpty {
            text = pasted
        } else if text.hasSuffix("\n") {
            text += pasted
        } else {
            text += "\n" + pasted
        }
        saveAsync()
        syncCoordinator?.noteDidChange(id: activeNoteID, isBlank: text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, immediate: true)

        return NSRange(location: (text as NSString).length, length: 0)
    }

    @discardableResult
    func clear() -> Bool {
        guard !text.isEmpty else { return false }
        untouchedInitialPlaceholderID = nil
        undoSnapshot = text
        text = ""
        saveAsync()
        syncCoordinator?.noteDidChange(id: activeNoteID, isBlank: true, immediate: true)
        return true
    }

    @discardableResult
    func undoLastAction() -> NSRange? {
        guard let previous = undoSnapshot else { return nil }
        untouchedInitialPlaceholderID = nil
        undoSnapshot = nil
        text = previous
        saveAsync()
        syncCoordinator?.noteDidChange(id: activeNoteID, isBlank: previous.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, immediate: true)
        return NSRange(location: (previous as NSString).length, length: 0)
    }

    func dismissUndo() {
        undoSnapshot = nil
    }

    /// Enqueues an off-main-thread atomic JSON write (~0.002 ms on `@MainActor`).
    func saveAsync() {
        pendingSaveTask?.cancel()
        pendingSaveTask = nil
        syncActiveNoteText(text)
        let doc = NotesDocument(notes: notes, activeNoteID: activeNoteID)
        localWriter.enqueue(doc, to: notesFileURL)
    }

    /// Persists immediately and blocks until disk write completes (used on backgrounding and tests).
    func saveNow() {
        saveAsync()
        localWriter.flush()
    }

    // MARK: - CloudKit Sync Integration Hooks

    func allNotesSnapshot() -> [NoteItem] {
        syncActiveNoteText(text)
        return notes
    }

    func noteSnapshot(id: UUID) -> NoteItem? {
        syncActiveNoteText(text)
        return notes.first(where: { $0.id == id })
    }

    func applyRemoteChanges(
        upserted: [NoteItem],
        deleted: Set<UUID>,
        pendingDeletes: Set<UUID> = []
    ) {
        syncActiveNoteText(text)
        let result = NoteMergeEngine.mergeRemote(
            localNotes: notes,
            activeNoteID: activeNoteID,
            remoteUpserts: upserted,
            remoteDeletes: deleted,
            pendingDeletes: pendingDeletes,
            untouchedInitialPlaceholderID: untouchedInitialPlaceholderID
        )
        guard result.didChange else { return }

        if result.replacedPlaceholder {
            untouchedInitialPlaceholderID = nil
        }

        isApplyingRemoteUpdate = true
        notes = result.notes
        if activeNoteID != result.activeNoteID {
            undoSnapshot = nil
            activeNoteID = result.activeNoteID
        }
        if let active = notes.first(where: { $0.id == activeNoteID }), text != active.text {
            text = active.text
        }
        isApplyingRemoteUpdate = false

        saveAsync()
    }

    func applyConflictResolution(resolvedPrimary: NoteItem, conflictCopy: NoteItem?) {
        isApplyingRemoteUpdate = true
        if let idx = notes.firstIndex(where: { $0.id == resolvedPrimary.id }) {
            notes[idx] = resolvedPrimary
        } else {
            notes.append(resolvedPrimary)
        }
        if let conflictCopy, !notes.contains(where: { $0.id == conflictCopy.id }) {
            notes.append(conflictCopy)
        }
        notes.sort { $0.updatedAt > $1.updatedAt }
        if activeNoteID == resolvedPrimary.id && text != resolvedPrimary.text {
            text = resolvedPrimary.text
        }
        isApplyingRemoteUpdate = false
        saveAsync()
    }

    // MARK: - Internals

    private func switchToNote(_ note: NoteItem) {
        isSwitchingNote = true
        activeNoteID = note.id
        text = note.text
        isSwitchingNote = false
    }

    @discardableResult
    private func syncActiveNoteText(_ currentText: String) -> Bool {
        guard let idx = notes.firstIndex(where: { $0.id == activeNoteID }) else { return false }
        if notes[idx].text != currentText {
            notes[idx].text = currentText
            notes[idx].updatedAt = Date()
            return true
        }
        return false
    }

    private func scheduleSave() {
        pendingSaveTask?.cancel()
        let doc = NotesDocument(notes: notes, activeNoteID: activeNoteID)
        let url = notesFileURL
        let writer = localWriter
        pendingSaveTask = Task {
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            writer.enqueue(doc, to: url)
        }
    }

    private static func loadDocument(from url: URL) -> NotesDocument? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(NotesDocument.self, from: data)
    }
}

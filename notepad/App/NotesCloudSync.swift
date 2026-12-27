import CloudKit
import Foundation
import OSLog
#if canImport(UIKit)
import UIKit
#endif

enum NotesSyncStatus: Equatable, Sendable {
    case idle
    case syncing
    case synced(Date)
    case unavailable(String)
    case error(String)
}

/// Protocol decoupling `ScratchpadStore` from live CloudKit so merge, debounce,
/// and deletion logic can be thoroughly unit-tested without network dependencies.
@MainActor
protocol NotesSyncCoordinating: AnyObject {
    func start(store: ScratchpadStore)
    func noteDidChange(id: UUID, isBlank: Bool, immediate: Bool)
    func flushPendingChangeIfNeeded(id: UUID)
    func noteDidDelete(id: UUID)
    func fetchChangesIfNeeded(reason: String)
    func flushForBackground()
    func flushForTermination() async
}

extension NotesSyncCoordinating {
    func flushForTermination() async {
        flushForBackground()
    }
}

// MARK: - Pure, Deterministic Merge & Conflict Resolution

struct RemoteMergeResult: Equatable {
    var notes: [NoteItem]
    var activeNoteID: UUID
    var didChange: Bool
    var replacedPlaceholder: Bool
}

struct ConflictResolutionResult: Equatable {
    var resolvedPrimary: NoteItem
    var conflictCopy: NoteItem?
    var shouldReuploadPrimary: Bool
}

enum NoteMergeEngine {
    /// Merges incoming remote upserts and deletions into the local notes array without
    /// ever losing local notes or leaving the store empty.
    static func mergeRemote(
        localNotes: [NoteItem],
        activeNoteID: UUID,
        remoteUpserts: [NoteItem],
        remoteDeletes: Set<UUID>,
        pendingDeletes: Set<UUID>,
        untouchedInitialPlaceholderID: UUID?
    ) -> RemoteMergeResult {
        var notes = localNotes
        var currentActiveID = activeNoteID
        var didChange = false
        var replacedPlaceholder = false

        // 1. Apply remote deletions (ignoring anything already gone locally).
        if !remoteDeletes.isEmpty {
            let previousActiveIdx = notes.firstIndex(where: { $0.id == currentActiveID }) ?? 0
            let beforeCount = notes.count
            notes.removeAll { remoteDeletes.contains($0.id) }
            if notes.count != beforeCount {
                didChange = true
                if !notes.contains(where: { $0.id == currentActiveID }) {
                    if notes.isEmpty {
                        let replacement = NoteItem(text: "")
                        notes = [replacement]
                        currentActiveID = replacement.id
                    } else {
                        let nextIdx = min(previousActiveIdx, notes.count - 1)
                        currentActiveID = notes[nextIdx].id
                    }
                }
            }
        }

        // 2. Apply remote upserts (skipping notes currently pending local deletion).
        let validUpserts = remoteUpserts.filter { !pendingDeletes.contains($0.id) }
        var insertedNewNoteIDs: [UUID] = []

        for remote in validUpserts {
            if let idx = notes.firstIndex(where: { $0.id == remote.id }) {
                let local = notes[idx]
                if remote.text == local.text {
                    if remote.updatedAt > local.updatedAt {
                        notes[idx].updatedAt = remote.updatedAt
                        didChange = true
                    }
                } else if remote.updatedAt > local.updatedAt {
                    notes[idx].text = remote.text
                    notes[idx].updatedAt = remote.updatedAt
                    didChange = true
                }
            } else {
                notes.append(remote)
                insertedNewNoteIDs.append(remote.id)
                didChange = true
            }
        }

        // 3. If this device only had a single untouched blank placeholder note and real remote
        // notes arrived, drop the placeholder and focus the freshest synced note.
        if let placeholderID = untouchedInitialPlaceholderID,
           !insertedNewNoteIDs.isEmpty,
           notes.contains(where: { $0.id != placeholderID && !$0.isBlank }),
           let placeholderIdx = notes.firstIndex(where: { $0.id == placeholderID && $0.isBlank }) {
            notes.remove(at: placeholderIdx)
            replacedPlaceholder = true
            didChange = true
        }

        // 4. Keep unified note ordering consistent across devices when remote records changed:
        // newest `updatedAt` first (stable tie-break by `createdAt` desc, then UUID string).
        if didChange {
            notes.sort { lhs, rhs in
                if lhs.updatedAt != rhs.updatedAt {
                    return lhs.updatedAt > rhs.updatedAt
                }
                if lhs.createdAt != rhs.createdAt {
                    return lhs.createdAt > rhs.createdAt
                }
                return lhs.id.uuidString < rhs.id.uuidString
            }

            if !notes.contains(where: { $0.id == currentActiveID }) {
                if let first = notes.first {
                    currentActiveID = first.id
                } else {
                    let replacement = NoteItem(text: "")
                    notes = [replacement]
                    currentActiveID = replacement.id
                }
            }
        }

        return RemoteMergeResult(
            notes: notes,
            activeNoteID: currentActiveID,
            didChange: didChange,
            replacedPlaceholder: replacedPlaceholder
        )
    }

    /// Resolves a `CKError.serverRecordChanged` conflict without losing either device's text.
    /// - If both versions have identical text -> converged, no re-upload needed.
    /// - If both versions have different non-blank text -> newer `updatedAt` stays on the
    ///   original UUID, and the older text is preserved as a separate note with a fresh UUID.
    /// - If one side is blank -> newer `updatedAt` wins cleanly without creating a blank copy.
    static func resolveConflict(local: NoteItem, server: NoteItem) -> ConflictResolutionResult {
        if local.text == server.text {
            let converged = NoteItem(
                id: local.id,
                text: local.text,
                createdAt: min(local.createdAt, server.createdAt),
                updatedAt: max(local.updatedAt, server.updatedAt)
            )
            return ConflictResolutionResult(
                resolvedPrimary: converged,
                conflictCopy: nil,
                shouldReuploadPrimary: false
            )
        }

        let localWins = local.updatedAt >= server.updatedAt
        let winner = localWins ? local : server
        let loser = localWins ? server : local

        let primary = NoteItem(
            id: local.id,
            text: winner.text,
            createdAt: min(local.createdAt, server.createdAt),
            updatedAt: winner.updatedAt
        )

        let conflictCopy: NoteItem?
        if !winner.isBlank && !loser.isBlank {
            conflictCopy = NoteItem(
                id: UUID(),
                text: loser.text,
                createdAt: loser.createdAt,
                updatedAt: loser.updatedAt
            )
        } else {
            conflictCopy = nil
        }

        return ConflictResolutionResult(
            resolvedPrimary: primary,
            conflictCopy: conflictCopy,
            shouldReuploadPrimary: localWins
        )
    }
}

// MARK: - Persisted CloudKit Sync Metadata

private struct NotesSyncStateFile: Codable {
    var engineStateData: Data?
    var systemFieldsByID: [UUID: Data] = [:]
    var syncedNoteIDs: Set<UUID> = []
    var pendingDeletes: Set<UUID> = []
    var zoneCreated: Bool = false
}

// MARK: - Local-First CloudKit CKSyncEngine Coordinator

@MainActor
final class CloudKitNotesSyncCoordinator: NotesSyncCoordinating {
    nonisolated static let recordType: CKRecord.RecordType = "Note"
    nonisolated static let zoneName = "NotesZone"
    nonisolated static let zoneID = CKRecordZone.ID(zoneName: zoneName, ownerName: CKCurrentUserDefaultName)

    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "Notepad",
        category: "CloudSync"
    )

    private let containerIdentifier: String?
    private let typingDebounceNanos: UInt64 = 800_000_000

    private weak var store: ScratchpadStore?
    private var worker: CloudKitSyncWorker?
    private var typingDebounceTasks: [UUID: Task<Void, Never>] = [:]
    private var pendingImmediateFlushIDs: Set<UUID> = []
    private var started = false

    init(containerIdentifier: String? = nil) {
        if let containerIdentifier, !containerIdentifier.isEmpty {
            self.containerIdentifier = containerIdentifier
        } else if let plistID = Bundle.main.object(forInfoDictionaryKey: "NotepadCloudKitContainer") as? String,
                  !plistID.isEmpty,
                  !plistID.contains("$(") {
            self.containerIdentifier = plistID
        } else {
            self.containerIdentifier = nil
        }
    }

    func start(store: ScratchpadStore) {
        guard !started else { return }
        started = true
        self.store = store

        let directoryURL = store.directoryURL
        let notesFileURL = store.notesFileURL
        let containerID = self.containerIdentifier
        let initialSnapshot = store.allNotesSnapshot()

        let worker = CloudKitSyncWorker(
            directoryURL: directoryURL,
            notesFileURL: notesFileURL,
            containerIdentifier: containerID,
            store: store
        )
        self.worker = worker

        // Critical: initialize CloudKit & CKSyncEngine completely off @MainActor so cold launch
        // stays at ~0 ms added latency.
        Task.detached(priority: .utility) {
            await worker.bootstrap(initialLocalNotes: initialSnapshot)
        }
    }

    func noteDidChange(id: UUID, isBlank: Bool, immediate: Bool) {
        guard let worker else { return }

        if immediate {
            typingDebounceTasks[id]?.cancel()
            typingDebounceTasks[id] = nil
            pendingImmediateFlushIDs.remove(id)
            Task.detached(priority: .utility) {
                await worker.enqueueSave(noteID: id, isBlank: isBlank, sendImmediately: true)
            }
            return
        }

        // Coalesce rapid typing keystrokes to avoid spamming CloudKit while keeping
        // main-thread overhead at a few microseconds.
        pendingImmediateFlushIDs.insert(id)
        typingDebounceTasks[id]?.cancel()
        typingDebounceTasks[id] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: self?.typingDebounceNanos ?? 800_000_000)
            guard !Task.isCancelled, let self else { return }
            self.typingDebounceTasks[id] = nil
            self.pendingImmediateFlushIDs.remove(id)
            let latestBlank = self.store?.noteSnapshot(id: id)?.isBlank ?? isBlank
            Task.detached(priority: .utility) {
                await worker.enqueueSave(noteID: id, isBlank: latestBlank, sendImmediately: true)
            }
        }
    }

    func flushPendingChangeIfNeeded(id: UUID) {
        guard pendingImmediateFlushIDs.remove(id) != nil else { return }
        typingDebounceTasks[id]?.cancel()
        typingDebounceTasks[id] = nil
        guard let worker else { return }
        let isBlank = store?.noteSnapshot(id: id)?.isBlank ?? true
        Task.detached(priority: .utility) {
            await worker.enqueueSave(noteID: id, isBlank: isBlank, sendImmediately: true)
        }
    }

    func noteDidDelete(id: UUID) {
        typingDebounceTasks[id]?.cancel()
        typingDebounceTasks[id] = nil
        pendingImmediateFlushIDs.remove(id)
        guard let worker else { return }
        Task.detached(priority: .utility) {
            await worker.enqueueDelete(noteID: id)
        }
    }

    func fetchChangesIfNeeded(reason: String) {
        guard let worker else { return }
        Task.detached(priority: .utility) {
            await worker.fetchChanges(reason: reason)
        }
    }

    func flushForBackground() {
        // Flush any pending typing debounce tasks immediately into CKSyncEngine.
        let flushedSnapshots = drainPendingDebounceSnapshots()
        guard let worker else { return }

        #if os(iOS)
        // Request brief background execution time so CloudKit finishes pushing the latest edit
        // even right after the user swipes home or locks the device.
        var bgTaskID: UIBackgroundTaskIdentifier = .invalid
        bgTaskID = UIApplication.shared.beginBackgroundTask(withName: "NotepadCloudSyncFlush") {
            if bgTaskID != .invalid {
                UIApplication.shared.endBackgroundTask(bgTaskID)
                bgTaskID = .invalid
            }
        }

        Task.detached(priority: .utility) {
            for (id, isBlank) in flushedSnapshots {
                await worker.enqueueSave(noteID: id, isBlank: isBlank, sendImmediately: false)
            }
            await worker.sendPendingChanges(reason: "background-flush")
            await MainActor.run {
                if bgTaskID != .invalid {
                    UIApplication.shared.endBackgroundTask(bgTaskID)
                    bgTaskID = .invalid
                }
            }
        }
        #else
        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.suddenTerminationDisabled, .automaticTerminationDisabled],
            reason: "NotepadCloudSyncFlush"
        )
        Task.detached(priority: .utility) {
            for (id, isBlank) in flushedSnapshots {
                await worker.enqueueSave(noteID: id, isBlank: isBlank, sendImmediately: false)
            }
            await worker.sendPendingChanges(reason: "background-flush")
            ProcessInfo.processInfo.endActivity(activity)
        }
        #endif
    }

    func flushForTermination() async {
        let flushedSnapshots = drainPendingDebounceSnapshots()
        guard let worker else { return }
        for (id, isBlank) in flushedSnapshots {
            await worker.enqueueSave(noteID: id, isBlank: isBlank, sendImmediately: false)
        }
        await worker.sendPendingChanges(reason: "termination-flush")
    }

    private func drainPendingDebounceSnapshots() -> [(UUID, Bool)] {
        let flushedIDs = Array(pendingImmediateFlushIDs)
        for id in flushedIDs {
            typingDebounceTasks[id]?.cancel()
            typingDebounceTasks[id] = nil
        }
        pendingImmediateFlushIDs.removeAll()

        return flushedIDs.compactMap { id in
            guard let note = store?.noteSnapshot(id: id) else { return nil }
            return (id, note.isBlank)
        }
    }
}

// MARK: - Off-Main-Thread CloudKit Actor

private actor CloudKitSyncWorker {
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "Notepad",
        category: "CloudSync"
    )

    private let directoryURL: URL
    private let notesFileURL: URL
    private let stateFileURL: URL
    private let backupFileURL: URL
    private let containerIdentifier: String?
    private weak var store: ScratchpadStore?

    private var stateFile: NotesSyncStateFile = NotesSyncStateFile()
    private var engine: CKSyncEngine?
    private var delegateProxy: SyncEngineDelegateProxy?
    private var pendingSavesBeforeReady: [(UUID, Bool)] = []
    private var pendingDeletesBeforeReady: [UUID] = []
    private var lastFetchAt: Date = .distantPast
    private var sendStartTimes: [UUID: UInt64] = [:]

    init(
        directoryURL: URL,
        notesFileURL: URL,
        containerIdentifier: String?,
        store: ScratchpadStore
    ) {
        self.directoryURL = directoryURL
        self.notesFileURL = notesFileURL
        self.stateFileURL = directoryURL.appendingPathComponent("cloud-sync-state.json")
        self.backupFileURL = directoryURL.appendingPathComponent("notes.pre-icloud-backup.json")
        self.containerIdentifier = containerIdentifier
        self.store = store
    }

    func bootstrap(initialLocalNotes: [NoteItem]) async {
        let t0 = DispatchTime.now().uptimeNanoseconds

        createOneTimeBackupIfNeeded()
        stateFile = loadStateFile()

        let container: CKContainer
        if let containerIdentifier {
            container = CKContainer(identifier: containerIdentifier)
        } else {
            container = CKContainer.default()
        }

        var savedSerialization: CKSyncEngine.State.Serialization?
        if let raw = stateFile.engineStateData {
            savedSerialization = try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: raw)
        }

        let proxy = SyncEngineDelegateProxy(worker: self)
        self.delegateProxy = proxy

        let config = CKSyncEngine.Configuration(
            database: container.privateCloudDatabase,
            stateSerialization: savedSerialization,
            delegate: proxy
        )
        let syncEngine = CKSyncEngine(config)
        self.engine = syncEngine

        let initMs = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0
        Self.logger.notice("CKSyncEngine initialized off-main in \(initMs, format: .fixed(precision: 2)) ms (container: \(container.containerIdentifier ?? "default", privacy: .public))")

        var accountAvailable = true
        if let accountStatus = try? await container.accountStatus() {
            switch accountStatus {
            case .available:
                accountAvailable = true
            case .noAccount:
                accountAvailable = false
                Self.logger.warning("iCloud account not signed in")
                await reportStatus(.unavailable("Sign in to iCloud in System Settings"))
            case .restricted:
                accountAvailable = false
                Self.logger.warning("iCloud account restricted")
                await reportStatus(.unavailable("iCloud is restricted on this device"))
            case .temporarilyUnavailable:
                accountAvailable = false
                Self.logger.warning("iCloud temporarily unavailable")
                await reportStatus(.unavailable("iCloud temporarily unavailable"))
            case .couldNotDetermine:
                accountAvailable = false
                Self.logger.warning("Could not determine iCloud account status")
                await reportStatus(.unavailable("iCloud status unavailable"))
            @unknown default:
                accountAvailable = true
            }
        }

        // Ensure custom NotesZone exists.
        if !stateFile.zoneCreated || savedSerialization == nil {
            let zone = CKRecordZone(zoneID: CloudKitNotesSyncCoordinator.zoneID)
            syncEngine.state.add(pendingDatabaseChanges: [.saveZone(zone)])
        }

        // Unify all pre-existing non-blank local notes into CloudKit on first sync (or if any
        // local note was created before iCloud was signed in).
        var migratedCount = 0
        var initialChanges: [CKSyncEngine.PendingRecordZoneChange] = []
        for note in initialLocalNotes {
            if !note.isBlank && !stateFile.syncedNoteIDs.contains(note.id) && !stateFile.pendingDeletes.contains(note.id) {
                initialChanges.append(.saveRecord(Self.recordID(for: note.id)))
                sendStartTimes[note.id] = DispatchTime.now().uptimeNanoseconds
                migratedCount += 1
            }
        }
        if !initialChanges.isEmpty {
            syncEngine.state.add(pendingRecordZoneChanges: initialChanges)
            Self.logger.notice("Enqueued \(migratedCount) existing local note(s) for unified CloudKit sync")
        }

        // Drain any edits/deletes that occurred in the few milliseconds while CKSyncEngine was initializing.
        let queuedSaves = pendingSavesBeforeReady
        let queuedDeletes = pendingDeletesBeforeReady
        pendingSavesBeforeReady.removeAll()
        pendingDeletesBeforeReady.removeAll()
        for (id, isBlank) in queuedSaves {
            await enqueueSave(noteID: id, isBlank: isBlank, sendImmediately: false)
        }
        for id in queuedDeletes {
            await enqueueDelete(noteID: id)
        }

        // Fetch remote notes immediately so both devices converge right away, then push any local changes.
        if accountAvailable {
            await fetchChanges(reason: "launch")
            if !syncEngine.state.pendingDatabaseChanges.isEmpty || !syncEngine.state.pendingRecordZoneChanges.isEmpty {
                await sendPendingChanges(reason: "launch-migration")
            }
        }
    }

    func enqueueSave(noteID: UUID, isBlank: Bool, sendImmediately: Bool) async {
        guard let engine else {
            pendingSavesBeforeReady.append((noteID, isBlank))
            return
        }

        // Do not upload brand-new untouched blank notes; DO upload clears of previously synced notes.
        if isBlank && !stateFile.syncedNoteIDs.contains(noteID) {
            return
        }

        stateFile.pendingDeletes.remove(noteID)
        sendStartTimes[noteID] = DispatchTime.now().uptimeNanoseconds
        engine.state.add(pendingRecordZoneChanges: [.saveRecord(Self.recordID(for: noteID))])

        if sendImmediately {
            await sendPendingChanges(reason: "edit")
        }
    }

    func enqueueDelete(noteID: UUID) async {
        guard let engine else {
            pendingDeletesBeforeReady.append(noteID)
            return
        }

        stateFile.pendingDeletes.insert(noteID)
        saveStateFile()

        let recID = Self.recordID(for: noteID)
        if stateFile.syncedNoteIDs.contains(noteID) || stateFile.systemFieldsByID[noteID] != nil {
            engine.state.add(pendingRecordZoneChanges: [.deleteRecord(recID)])
            await sendPendingChanges(reason: "delete")
        } else {
            // Never uploaded to CloudKit; cancel any pending save and drop tombstone.
            engine.state.remove(pendingRecordZoneChanges: [.saveRecord(recID)])
            stateFile.pendingDeletes.remove(noteID)
            saveStateFile()
        }
    }

    func fetchChanges(reason: String) async {
        guard let engine else { return }
        let now = Date()
        if reason != "launch" && reason != "manual" && now.timeIntervalSince(lastFetchAt) < 1.5 {
            return
        }
        lastFetchAt = now
        await reportStatus(.syncing)
        let t0 = DispatchTime.now().uptimeNanoseconds
        do {
            try await engine.fetchChanges()
            let dt = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0
            Self.logger.info("fetchChanges(\(reason, privacy: .public)) completed in \(dt, format: .fixed(precision: 1)) ms")
            await reportStatus(.synced(Date()))
        } catch {
            Self.logger.warning("fetchChanges(\(reason, privacy: .public)) failed: \(error.localizedDescription, privacy: .public)")
            await reportStatus(.error(error.localizedDescription))
        }
    }

    func sendPendingChanges(reason: String) async {
        guard let engine else { return }
        guard !engine.state.pendingDatabaseChanges.isEmpty || !engine.state.pendingRecordZoneChanges.isEmpty else {
            return
        }
        await reportStatus(.syncing)
        let t0 = DispatchTime.now().uptimeNanoseconds
        do {
            try await engine.sendChanges()
            let dt = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0
            Self.logger.info("sendChanges(\(reason, privacy: .public)) completed in \(dt, format: .fixed(precision: 1)) ms")
            await reportStatus(.synced(Date()))
        } catch {
            Self.logger.warning("sendChanges(\(reason, privacy: .public)) failed: \(error.localizedDescription, privacy: .public)")
            await reportStatus(.error(error.localizedDescription))
        }
    }

    private func reportStatus(_ status: NotesSyncStatus) async {
        await MainActor.run { [weak store] in
            store?.updateSyncStatus(status)
        }
    }

    // MARK: - CKSyncEngineDelegate Forwarding

    func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        switch event {
        case .stateUpdate(let stateUpdate):
            if let encoded = try? JSONEncoder().encode(stateUpdate.stateSerialization) {
                stateFile.engineStateData = encoded
                saveStateFile()
            }

        case .accountChange(let accountChange):
            await handleAccountChange(accountChange, syncEngine: syncEngine)

        case .fetchedDatabaseChanges(let dbChanges):
            for deletion in dbChanges.deletions where deletion.zoneID == CloudKitNotesSyncCoordinator.zoneID {
                Self.logger.warning("NotesZone deleted remotely; clearing CloudKit metadata and re-seeding local notes")
                stateFile.zoneCreated = false
                stateFile.systemFieldsByID.removeAll()
                stateFile.syncedNoteIDs.removeAll()
                saveStateFile()
                syncEngine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: CloudKitNotesSyncCoordinator.zoneID))])
                await enqueueAllUnsyncedLocalNotes(syncEngine: syncEngine)
            }

        case .fetchedRecordZoneChanges(let zoneChanges):
            await handleFetchedRecordZoneChanges(zoneChanges)

        case .sentDatabaseChanges(let sentDB):
            if sentDB.savedZones.contains(where: { $0.zoneID == CloudKitNotesSyncCoordinator.zoneID }) {
                stateFile.zoneCreated = true
                saveStateFile()
                Self.logger.notice("NotesZone ready in CloudKit Private DB")
            }

        case .sentRecordZoneChanges(let sentZone):
            await handleSentRecordZoneChanges(sentZone, syncEngine: syncEngine)

        case .willFetchChanges, .didFetchChanges, .willSendChanges, .didSendChanges,
             .willFetchRecordZoneChanges, .didFetchRecordZoneChanges:
            break

        @unknown default:
            break
        }
    }

    func nextRecordZoneChangeBatch(
        _ context: CKSyncEngine.SendChangesContext,
        syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.RecordZoneChangeBatch? {
        let scope = context.options.scope
        let pendingChanges = syncEngine.state.pendingRecordZoneChanges.filter { scope.contains($0) }
        guard !pendingChanges.isEmpty else { return nil }

        // Snapshot all local notes once off-lock before building the synchronous batch.
        let localNotes = await MainActor.run { [weak store] in
            store?.allNotesSnapshot() ?? []
        }
        let notesByID = Dictionary(uniqueKeysWithValues: localNotes.map { ($0.id, $0) })
        let cachedFields = stateFile.systemFieldsByID

        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: pendingChanges) { recordID in
            guard let id = UUID(uuidString: recordID.recordName),
                  let note = notesByID[id] else {
                // Note was deleted locally before this save ran; drop the stale save.
                syncEngine.state.remove(pendingRecordZoneChanges: [.saveRecord(recordID)])
                return nil
            }
            return Self.makeCKRecord(from: note, cachedSystemFields: cachedFields[id])
        }
    }

    // MARK: - Event Handlers

    private func handleAccountChange(
        _ accountChange: CKSyncEngine.Event.AccountChange,
        syncEngine: CKSyncEngine
    ) async {
        switch accountChange.changeType {
        case .signIn:
            Self.logger.notice("iCloud account signed in; unifying local notes")
            if !stateFile.zoneCreated {
                syncEngine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: CloudKitNotesSyncCoordinator.zoneID))])
            }
            await enqueueAllUnsyncedLocalNotes(syncEngine: syncEngine)
            // Never await CKSyncEngine.fetchChanges/sendChanges inside a delegate callback;
            // CKSyncEngine enforces serial delegate execution and traps on reentrant calls.
            Task.detached(priority: .utility) { [weak self] in
                await self?.fetchChanges(reason: "account-sign-in")
                await self?.sendPendingChanges(reason: "account-sign-in")
            }

        case .signOut:
            // Keep all local notes intact; clear only CloudKit sync metadata.
            Self.logger.notice("iCloud account signed out; preserving local notes")
            stateFile = NotesSyncStateFile()
            saveStateFile()
            await reportStatus(.unavailable("Sign in to iCloud in System Settings"))

        case .switchAccounts:
            // Preserve local notes, clear old account's system fields, and re-unify with new account.
            Self.logger.notice("iCloud account switched; re-unifying local notes")
            stateFile = NotesSyncStateFile()
            saveStateFile()
            syncEngine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: CloudKitNotesSyncCoordinator.zoneID))])
            await enqueueAllUnsyncedLocalNotes(syncEngine: syncEngine)
            Task.detached(priority: .utility) { [weak self] in
                await self?.fetchChanges(reason: "account-switch")
                await self?.sendPendingChanges(reason: "account-switch")
            }

        @unknown default:
            break
        }
    }

    private func handleFetchedRecordZoneChanges(
        _ event: CKSyncEngine.Event.FetchedRecordZoneChanges
    ) async {
        var upserts: [NoteItem] = []
        var deletes: Set<UUID> = []
        var stateChanged = false
        let now = Date()

        for mod in event.modifications {
            let record = mod.record
            guard record.recordType == CloudKitNotesSyncCoordinator.recordType,
                  let note = Self.noteItem(from: record) else {
                continue
            }
            if let encoded = Self.encodeSystemFields(of: record) {
                stateFile.systemFieldsByID[note.id] = encoded
            }
            stateFile.syncedNoteIDs.insert(note.id)
            stateChanged = true
            upserts.append(note)

            let deltaMs = now.timeIntervalSince(note.updatedAt) * 1000.0
            let shortID = String(note.id.uuidString.prefix(8))
            Self.logger.notice("Fetched note \(shortID, privacy: .public) (\(note.text.count) chars, age \(deltaMs, format: .fixed(precision: 0)) ms)")
        }

        for del in event.deletions {
            guard del.recordType == CloudKitNotesSyncCoordinator.recordType,
                  let id = UUID(uuidString: del.recordID.recordName) else {
                continue
            }
            stateFile.systemFieldsByID.removeValue(forKey: id)
            stateFile.syncedNoteIDs.remove(id)
            stateFile.pendingDeletes.remove(id)
            stateChanged = true
            deletes.insert(id)
        }

        if stateChanged {
            saveStateFile()
        }

        guard !upserts.isEmpty || !deletes.isEmpty else { return }
        let upsertsSnapshot = upserts
        let deletesSnapshot = deletes
        let pendingDeletesSnapshot = stateFile.pendingDeletes
        await MainActor.run { [weak store] in
            store?.applyRemoteChanges(
                upserted: upsertsSnapshot,
                deleted: deletesSnapshot,
                pendingDeletes: pendingDeletesSnapshot
            )
            store?.updateSyncStatus(.synced(Date()))
        }
    }

    private func handleSentRecordZoneChanges(
        _ event: CKSyncEngine.Event.SentRecordZoneChanges,
        syncEngine: CKSyncEngine
    ) async {
        var stateChanged = false
        var reenqueueChanges: [CKSyncEngine.PendingRecordZoneChange] = []
        var needsZoneSave = false

        for saved in event.savedRecords {
            guard let id = UUID(uuidString: saved.recordID.recordName) else { continue }
            if let encoded = Self.encodeSystemFields(of: saved) {
                stateFile.systemFieldsByID[id] = encoded
            }
            stateFile.syncedNoteIDs.insert(id)
            stateFile.zoneCreated = true
            stateChanged = true

            if let t0 = sendStartTimes.removeValue(forKey: id) {
                let dt = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0
                let shortID = String(id.uuidString.prefix(8))
                Self.logger.notice("Uploaded note \(shortID, privacy: .public) in \(dt, format: .fixed(precision: 1)) ms")
            }
        }

        for deletedID in event.deletedRecordIDs {
            guard let id = UUID(uuidString: deletedID.recordName) else { continue }
            stateFile.systemFieldsByID.removeValue(forKey: id)
            stateFile.syncedNoteIDs.remove(id)
            stateFile.pendingDeletes.remove(id)
            stateChanged = true
            let shortID = String(id.uuidString.prefix(8))
            Self.logger.notice("Deleted remote note \(shortID, privacy: .public)")
        }

        for failedSave in event.failedRecordSaves {
            let record = failedSave.record
            let error = failedSave.error
            guard let id = UUID(uuidString: record.recordID.recordName) else { continue }

            switch error.code {
            case .serverRecordChanged:
                if let serverRecord = error.serverRecord,
                   let serverNote = Self.noteItem(from: serverRecord) {
                    if let encoded = Self.encodeSystemFields(of: serverRecord) {
                        stateFile.systemFieldsByID[id] = encoded
                    }
                    stateFile.syncedNoteIDs.insert(id)
                    stateChanged = true

                    let localNote = await MainActor.run { [weak store] in
                        store?.noteSnapshot(id: id)
                    }
                    if let localNote {
                        let resolution = NoteMergeEngine.resolveConflict(local: localNote, server: serverNote)
                        await MainActor.run { [weak store] in
                            store?.applyConflictResolution(
                                resolvedPrimary: resolution.resolvedPrimary,
                                conflictCopy: resolution.conflictCopy
                            )
                        }
                        if resolution.shouldReuploadPrimary {
                            reenqueueChanges.append(.saveRecord(Self.recordID(for: id)))
                        }
                        if let copy = resolution.conflictCopy {
                            reenqueueChanges.append(.saveRecord(Self.recordID(for: copy.id)))
                        }
                    }
                }

            case .zoneNotFound, .userDeletedZone:
                stateFile.zoneCreated = false
                stateFile.systemFieldsByID.removeValue(forKey: id)
                stateChanged = true
                needsZoneSave = true
                reenqueueChanges.append(.saveRecord(record.recordID))

            case .unknownItem:
                // Cached system fields referenced a deleted record; recreate fresh.
                stateFile.systemFieldsByID.removeValue(forKey: id)
                stateChanged = true
                reenqueueChanges.append(.saveRecord(record.recordID))

            default:
                Self.logger.warning("Failed saving note \(String(id.uuidString.prefix(8)), privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }

        for (deletedRecordID, error) in event.failedRecordDeletes {
            guard let id = UUID(uuidString: deletedRecordID.recordName) else { continue }
            if error.code == .unknownItem || error.code == .zoneNotFound {
                stateFile.systemFieldsByID.removeValue(forKey: id)
                stateFile.syncedNoteIDs.remove(id)
                stateFile.pendingDeletes.remove(id)
                stateChanged = true
            }
        }

        if stateChanged {
            saveStateFile()
        }
        if needsZoneSave {
            syncEngine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: CloudKitNotesSyncCoordinator.zoneID))])
        }
        if !reenqueueChanges.isEmpty {
            syncEngine.state.add(pendingRecordZoneChanges: reenqueueChanges)
        }
    }

    private func enqueueAllUnsyncedLocalNotes(syncEngine: CKSyncEngine) async {
        let localNotes = await MainActor.run { [weak store] in
            store?.allNotesSnapshot() ?? []
        }
        let changes: [CKSyncEngine.PendingRecordZoneChange] = localNotes.compactMap { note in
            guard !note.isBlank,
                  !stateFile.syncedNoteIDs.contains(note.id),
                  !stateFile.pendingDeletes.contains(note.id) else {
                return nil
            }
            return .saveRecord(Self.recordID(for: note.id))
        }
        if !changes.isEmpty {
            syncEngine.state.add(pendingRecordZoneChanges: changes)
        }
    }

    // MARK: - Helpers

    private func createOneTimeBackupIfNeeded() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: notesFileURL.path),
              !fm.fileExists(atPath: backupFileURL.path) else {
            return
        }
        try? fm.copyItem(at: notesFileURL, to: backupFileURL)
    }

    private func loadStateFile() -> NotesSyncStateFile {
        guard let data = try? Data(contentsOf: stateFileURL),
              let decoded = try? JSONDecoder().decode(NotesSyncStateFile.self, from: data) else {
            return NotesSyncStateFile()
        }
        return decoded
    }

    private func saveStateFile() {
        let fm = FileManager.default
        if !fm.fileExists(atPath: directoryURL.path) {
            try? fm.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        }
        guard let data = try? JSONEncoder().encode(stateFile) else { return }
        try? data.write(to: stateFileURL, options: .atomic)
    }

    private static func recordID(for noteID: UUID) -> CKRecord.ID {
        CKRecord.ID(recordName: noteID.uuidString, zoneID: CloudKitNotesSyncCoordinator.zoneID)
    }

    private static func makeCKRecord(from note: NoteItem, cachedSystemFields: Data?) -> CKRecord {
        let record: CKRecord
        if let cachedSystemFields,
           let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: cachedSystemFields) {
            unarchiver.requiresSecureCoding = true
            let decoded = CKRecord(coder: unarchiver)
            unarchiver.finishDecoding()
            record = decoded ?? CKRecord(recordType: CloudKitNotesSyncCoordinator.recordType, recordID: recordID(for: note.id))
        } else {
            record = CKRecord(recordType: CloudKitNotesSyncCoordinator.recordType, recordID: recordID(for: note.id))
        }
        record["text"] = note.text as CKRecordValue
        record["createdAt"] = note.createdAt as CKRecordValue
        record["updatedAt"] = note.updatedAt as CKRecordValue
        return record
    }

    private static func noteItem(from record: CKRecord) -> NoteItem? {
        guard let id = UUID(uuidString: record.recordID.recordName) else { return nil }
        let text = (record["text"] as? String) ?? ""
        let createdAt = (record["createdAt"] as? Date) ?? record.creationDate ?? Date()
        let updatedAt = (record["updatedAt"] as? Date) ?? record.modificationDate ?? createdAt
        return NoteItem(id: id, text: text, createdAt: createdAt, updatedAt: updatedAt)
    }

    private static func encodeSystemFields(of record: CKRecord) -> Data? {
        let archiver = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: archiver)
        archiver.finishEncoding()
        return archiver.encodedData
    }
}

private final class SyncEngineDelegateProxy: NSObject, CKSyncEngineDelegate, @unchecked Sendable {
    private weak var worker: CloudKitSyncWorker?

    init(worker: CloudKitSyncWorker) {
        self.worker = worker
    }

    func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        await worker?.handleEvent(event, syncEngine: syncEngine)
    }

    func nextRecordZoneChangeBatch(
        _ context: CKSyncEngine.SendChangesContext,
        syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.RecordZoneChangeBatch? {
        await worker?.nextRecordZoneChangeBatch(context, syncEngine: syncEngine)
    }
}

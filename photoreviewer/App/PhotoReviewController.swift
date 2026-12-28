import Foundation
import Photos
import SwiftUI
import UIKit

struct LaunchConfiguration: Equatable {
    var isDemo: Bool = false
    var initialMode: ReviewMode = .swipe
    var demoPermissionState: PhotoAuthorizationState = .authorized
    var demoEmpty: Bool = false
    var preselectGalleryIDs: Bool = false
    var demoQueuedDeletes: Int = 0
    var openZoomOnLaunch: Bool = false
    var openTimelineOnLaunch: Bool = false
    var openInfoOnLaunch: Bool = false

    static func fromProcessArguments(
        _ arguments: [String] = ProcessInfo.processInfo.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> LaunchConfiguration {
        var config = LaunchConfiguration()
        if environment["XCTestConfigurationFilePath"] != nil {
            config.isDemo = true
        }
        if arguments.contains("-DemoSwipe") {
            config.isDemo = true
            config.initialMode = .swipe
        }
        if arguments.contains("-DemoGallery") {
            config.isDemo = true
            config.initialMode = .gallery
        }
        if arguments.contains("-DemoGallerySelect") {
            config.isDemo = true
            config.initialMode = .gallery
            config.preselectGalleryIDs = true
        }
        if arguments.contains("-DemoQueued") {
            config.isDemo = true
            config.initialMode = .swipe
            config.demoQueuedDeletes = 3
        }
        if arguments.contains("-DemoZoom") {
            config.isDemo = true
            config.initialMode = .gallery
            config.openZoomOnLaunch = true
        }
        if arguments.contains("-DemoTimeline") {
            config.isDemo = true
            config.initialMode = .swipe
            config.openTimelineOnLaunch = true
        }
        if arguments.contains("-DemoInfo") {
            config.isDemo = true
            config.initialMode = .swipe
            config.openInfoOnLaunch = true
        }
        if arguments.contains("-DemoEmpty") {
            config.isDemo = true
            config.demoEmpty = true
        }
        if arguments.contains("-DemoPermission") {
            config.isDemo = true
            config.demoPermissionState = .notDetermined
        }
        return config
    }
}

@MainActor
final class PhotoReviewController: ObservableObject {
    static let swipeTargetBuffer = 48
    static let galleryBatchSize = 96
    static let defaultDeleteBatchSize = 10
    static let minDeleteBatchSize = 1
    static let maxDeleteBatchSize = 500
    static let presetDeleteBatchSizes = [1, 5, 10, 20, 30, 50, 100]
    static let deleteBatchSizeDefaultsKey = "photoreviewer.deleteBatchThreshold"

    @Published var mode: ReviewMode
    @Published private(set) var authorizationState: PhotoAuthorizationState
    @Published private(set) var isPreparingLibrary: Bool = false
    @Published private(set) var totalLibraryCount: Int = 0

    // Swipe Mode state
    @Published private(set) var swipeQueue: [PhotoItem] = []
    @Published var inspectedTimelineNeighbor: PhotoItem?

    // Gallery Mode state
    @Published private(set) var galleryPhotos: [PhotoItem] = []
    @Published var isSelecting: Bool = false
    @Published var selectedIDs: Set<String> = []
    @Published var zoomedPhoto: PhotoItem?

    // Native context sheets
    @Published var timelineSheetAnchor: PhotoItem?
    @Published var infoSheetPhoto: PhotoItem?

    // Batched deletion queue (flushes automatically every `deleteBatchThreshold` delete decisions)
    @Published private(set) var deleteBatchThreshold: Int
    @Published private(set) var pendingDeleteItems: [PhotoItem] = []
    @Published private(set) var isFlushingDeletes: Bool = false
    @Published var isPresentingCustomBatchAlert: Bool = false

    // Session metrics & lightweight status notice
    @Published private(set) var deletedSessionCount: Int = 0
    @Published private(set) var keptSessionCount: Int = 0
    @Published private(set) var statusBannerMessage: String?

    // Timeline cache around active item for instant inline filmstrip
    @Published private(set) var activeInlineNeighbors: [PhotoItem] = []

    let backend: PhotoLibraryBackend
    let cache: BackgroundPhotoCache
    let locationResolver: LocationResolver
    let launchConfig: LaunchConfiguration
    private let userDefaults: UserDefaults?

    private var reviewedIDs: [String] = []
    private var reviewedIDSet: Set<String> = []
    private var hasBooted = false
    private var screenPixelSize: CGSize
    private var thumbnailPixelSize: CGSize
    private var bannerDismissTask: Task<Void, Never>?

    var currentSwipePhoto: PhotoItem? { swipeQueue.first }
    var nextSwipePhoto: PhotoItem? { swipeQueue.count > 1 ? swipeQueue[1] : nil }
    var displayedSwipePhoto: PhotoItem? { inspectedTimelineNeighbor ?? currentSwipePhoto }
    var pendingDeleteCount: Int { pendingDeleteItems.count }
    var effectiveLibraryCount: Int { max(0, totalLibraryCount - pendingDeleteItems.count) }

    private var pendingDeleteIDSet: Set<String> {
        Set(pendingDeleteItems.map(\.id))
    }

    init(
        backend: PhotoLibraryBackend,
        cache: BackgroundPhotoCache,
        locationResolver: LocationResolver,
        launchConfig: LaunchConfiguration = LaunchConfiguration(),
        deleteBatchThreshold: Int? = nil,
        userDefaults: UserDefaults? = nil
    ) {
        self.backend = backend
        self.cache = cache
        self.locationResolver = locationResolver
        self.launchConfig = launchConfig
        let resolvedDefaults = userDefaults ?? (launchConfig.isDemo ? nil : .standard)
        self.userDefaults = resolvedDefaults

        let initialThreshold: Int
        if let explicit = deleteBatchThreshold {
            initialThreshold = Self.clampBatchThreshold(explicit)
            resolvedDefaults?.set(initialThreshold, forKey: Self.deleteBatchSizeDefaultsKey)
        } else if let saved = resolvedDefaults?.object(forKey: Self.deleteBatchSizeDefaultsKey) as? Int {
            initialThreshold = Self.clampBatchThreshold(saved)
        } else {
            initialThreshold = Self.defaultDeleteBatchSize
        }
        self.deleteBatchThreshold = initialThreshold
        self.mode = launchConfig.initialMode
        self.authorizationState = backend.authorizationState()

        let scale = UIScreen.main.scale
        let bounds = UIScreen.main.bounds.size
        let maxScreenDim = max(bounds.width, bounds.height) * scale
        let minScreenDim = min(bounds.width, bounds.height) * scale
        self.screenPixelSize = CGSize(width: min(2048, minScreenDim), height: min(2400, maxScreenDim))
        self.thumbnailPixelSize = CGSize(width: 340, height: 340)

        backend.onLibraryExternalChange = { [weak self] in
            self?.reconcileWithExternalLibraryChange()
        }
    }

    static func makeLiveOrDemo(
        launchConfig: LaunchConfiguration = .fromProcessArguments()
    ) -> PhotoReviewController {
        if launchConfig.isDemo {
            let tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("PhotoReviewerDemo-\(UUID().uuidString)", isDirectory: true)
            let demoCache = BackgroundPhotoCache(directoryURL: tempDir)
            let demoBackend = DemoPhotoLibraryBackend(
                authorizationState: launchConfig.demoPermissionState,
                isEmpty: launchConfig.demoEmpty
            )
            let resolver = LocationResolver(
                cache: demoCache,
                seededPlaces: DemoPhotoLibraryBackend.seededPlaces
            )
            return PhotoReviewController(
                backend: demoBackend,
                cache: demoCache,
                locationResolver: resolver,
                launchConfig: launchConfig
            )
        } else {
            let liveCache = BackgroundPhotoCache()
            let liveBackend = SystemPhotoLibraryBackend()
            let resolver = LocationResolver(cache: liveCache)
            return PhotoReviewController(
                backend: liveBackend,
                cache: liveCache,
                locationResolver: resolver,
                launchConfig: launchConfig
            )
        }
    }

    // MARK: - Boot & Background Pre-warming

    func bootIfNeeded() async {
        guard !hasBooted else { return }
        hasBooted = true

        authorizationState = backend.authorizationState()
        if authorizationState == .notDetermined && !launchConfig.isDemo {
            authorizationState = await backend.requestAuthorization()
        }
        guard authorizationState.canReadPhotos else { return }

        // Phase 1: Instant cold-boot hydration from disk warm deck (<10 ms, zero spinner)
        if !launchConfig.isDemo, let persisted = cache.loadPersistedDeckSync() {
            reviewedIDs = persisted.reviewedIDs
            reviewedIDSet = Set(persisted.reviewedIDs)
            pendingDeleteItems = persisted.pendingDeleteItems
            let queuedDeleteIDs = Set(persisted.pendingDeleteItems.map(\.id))
            swipeQueue = persisted.swipeItems.filter { !queuedDeleteIDs.contains($0.id) }
            galleryPhotos = persisted.galleryItems.filter { !queuedDeleteIDs.contains($0.id) }

            // Synchronously warm the very first swipe card + first row of thumbnails into RAM
            for item in swipeQueue.prefix(2) {
                _ = cache.loadDiskImageSync(for: item.id, tier: .preview)
                _ = cache.loadDiskImageSync(for: item.id, tier: .thumbnail)
            }
            for item in galleryPhotos.prefix(16) {
                _ = cache.loadDiskImageSync(for: item.id, tier: .thumbnail)
            }
        }

        // Phase 2: Prepare full PhotoKit chronological fetch result and reconcile / top up deck
        await refreshLibraryAndWarmAhead(forceReshuffle: false)
        applyDemoLaunchHooksIfNeeded()
    }

    func requestPhotoAccess() async {
        let updated = await backend.requestAuthorization()
        authorizationState = updated
        if updated.canReadPhotos {
            await refreshLibraryAndWarmAhead(forceReshuffle: false)
        }
    }

    func refreshAuthorizationOnForeground() async {
        let latest = backend.authorizationState()
        guard latest != authorizationState else { return }
        authorizationState = latest
        if latest.canReadPhotos && swipeQueue.isEmpty && galleryPhotos.isEmpty {
            await refreshLibraryAndWarmAhead(forceReshuffle: false)
        }
    }

    func refreshLibraryAndWarmAhead(forceReshuffle: Bool) async {
        guard authorizationState.canReadPhotos else { return }
        if swipeQueue.isEmpty && galleryPhotos.isEmpty {
            isPreparingLibrary = true
        }

        let total = await backend.prepareLibrary()
        totalLibraryCount = total
        isPreparingLibrary = false

        guard total > 0 else {
            swipeQueue = []
            galleryPhotos = []
            pendingDeleteItems = []
            activeInlineNeighbors = []
            return
        }

        // Reconcile pending deletes against live library so externally deleted items don't linger
        if !pendingDeleteItems.isEmpty {
            pendingDeleteItems = backend.items(forIDs: pendingDeleteItems.map(\.id))
        }
        let queuedDeleteIDs = pendingDeleteIDSet

        if forceReshuffle {
            inspectedTimelineNeighbor = nil
            swipeQueue = []
            galleryPhotos = []
            selectedIDs.removeAll()
        } else {
            if !swipeQueue.isEmpty {
                swipeQueue = backend.items(forIDs: swipeQueue.map(\.id))
                    .filter { !queuedDeleteIDs.contains($0.id) }
            }
            if !galleryPhotos.isEmpty {
                galleryPhotos = backend.items(forIDs: galleryPhotos.map(\.id))
                    .filter { !queuedDeleteIDs.contains($0.id) }
            }
        }

        topUpSwipeQueueIfNeeded()
        topUpGalleryIfNeeded(minimumCount: min(effectiveLibraryCount, Self.galleryBatchSize))
        refreshInlineTimelineNeighbors()
        persistAndWarmAheadInBackground()
    }

    private func applyDemoLaunchHooksIfNeeded() {
        guard launchConfig.isDemo else { return }
        if launchConfig.preselectGalleryIDs {
            isSelecting = true
            selectedIDs = Set(galleryPhotos.prefix(3).map(\.id))
        }
        if launchConfig.demoQueuedDeletes > 0 {
            let count = min(launchConfig.demoQueuedDeletes, swipeQueue.count)
            if count > 0 {
                let removed = Array(swipeQueue.prefix(count))
                swipeQueue.removeFirst(count)
                let removedSet = Set(removed.map(\.id))
                galleryPhotos.removeAll { removedSet.contains($0.id) }
                pendingDeleteItems = removed
                refreshInlineTimelineNeighbors()
            }
        }
        if launchConfig.openZoomOnLaunch, let first = galleryPhotos.first {
            zoomedPhoto = first
            refreshInlineTimelineNeighbors(for: first)
        }
        if launchConfig.openTimelineOnLaunch, let first = currentSwipePhoto {
            timelineSheetAnchor = first
        }
        if launchConfig.openInfoOnLaunch, let first = currentSwipePhoto {
            infoSheetPhoto = first
        }
    }

    // MARK: - Random Sampling & Queue Management

    func shuffleRandomPhotos() {
        guard effectiveLibraryCount > 0 else { return }
        inspectedTimelineNeighbor = nil
        selectedIDs.removeAll()
        isSelecting = false

        let pendingIDs = pendingDeleteIDSet
        var excluded = reviewedIDSet.union(pendingIDs)
        var sampledSwipe = backend.sampleRandomItems(count: Self.swipeTargetBuffer, excludingIDs: excluded)
        if sampledSwipe.isEmpty {
            reviewedIDs.removeAll()
            reviewedIDSet.removeAll()
            excluded = pendingIDs
            sampledSwipe = backend.sampleRandomItems(count: Self.swipeTargetBuffer, excludingIDs: excluded)
        }
        swipeQueue = sampledSwipe

        var galleryExcluded = reviewedIDSet.union(pendingIDs)
        var sampledGallery = backend.sampleRandomItems(count: Self.galleryBatchSize, excludingIDs: galleryExcluded)
        if sampledGallery.count < min(effectiveLibraryCount, 24) {
            galleryExcluded = pendingIDs
            sampledGallery = backend.sampleRandomItems(count: Self.galleryBatchSize, excludingIDs: galleryExcluded)
        }
        if !launchConfig.isDemo {
            sampledGallery.shuffle()
        }
        galleryPhotos = sampledGallery

        refreshInlineTimelineNeighbors()
        persistAndWarmAheadInBackground()
    }

    func loadMoreGalleryPhotosIfNeeded(appearingItem: PhotoItem) {
        guard let index = galleryPhotos.firstIndex(where: { $0.id == appearingItem.id }) else { return }
        let windowStart = max(0, index - 8)
        let windowEnd = min(galleryPhotos.count, index + 28)
        if windowStart < windowEnd {
            let slice = Array(galleryPhotos[windowStart..<windowEnd])
            backend.preheat(items: slice, spec: .thumbnail, targetPixelSize: thumbnailPixelSize)
        }

        guard index >= galleryPhotos.count - 18, galleryPhotos.count < effectiveLibraryCount else { return }
        let existingIDs = Set(galleryPhotos.map(\.id)).union(pendingDeleteIDSet)
        let additional = backend.sampleRandomItems(count: 48, excludingIDs: existingIDs)
        if !additional.isEmpty {
            galleryPhotos.append(contentsOf: additional)
            persistAndWarmAheadInBackground()
        }
    }

    private func topUpSwipeQueueIfNeeded() {
        guard effectiveLibraryCount > 0 else { return }
        let needed = min(effectiveLibraryCount, Self.swipeTargetBuffer) - swipeQueue.count
        guard needed > 0 else { return }

        let pendingIDs = pendingDeleteIDSet
        var excluded = reviewedIDSet.union(swipeQueue.map(\.id)).union(pendingIDs)
        var sampled = backend.sampleRandomItems(count: needed, excludingIDs: excluded)

        if sampled.isEmpty && swipeQueue.isEmpty {
            reviewedIDs.removeAll()
            reviewedIDSet.removeAll()
            excluded = Set(swipeQueue.map(\.id)).union(pendingIDs)
            sampled = backend.sampleRandomItems(
                count: min(effectiveLibraryCount, Self.swipeTargetBuffer),
                excludingIDs: excluded
            )
        }

        let currentIDs = Set(swipeQueue.map(\.id))
        for item in sampled where !currentIDs.contains(item.id) && !pendingIDs.contains(item.id) {
            swipeQueue.append(item)
        }
    }

    private func topUpGalleryIfNeeded(minimumCount: Int) {
        guard effectiveLibraryCount > 0, galleryPhotos.count < minimumCount else { return }
        let needed = minimumCount - galleryPhotos.count
        let pendingIDs = pendingDeleteIDSet
        let existing = Set(galleryPhotos.map(\.id)).union(pendingIDs)
        var excluded = existing.union(reviewedIDSet)
        var sampled = backend.sampleRandomItems(count: needed, excludingIDs: excluded)
        if sampled.count < needed {
            excluded = existing
            let extra = backend.sampleRandomItems(
                count: needed - sampled.count,
                excludingIDs: excluded.union(sampled.map(\.id))
            )
            sampled.append(contentsOf: extra)
        }
        galleryPhotos.append(contentsOf: sampled)
    }

    // MARK: - Swipe Mode Actions

    /// Swipe Right = Keep / Save (no library action, mark reviewed, advance immediately).
    func keepCurrentSwipePhoto() {
        inspectedTimelineNeighbor = nil
        guard !swipeQueue.isEmpty else { return }
        let kept = swipeQueue.removeFirst()
        keptSessionCount += 1
        recordReviewed(id: kept.id)
        topUpSwipeQueueIfNeeded()
        refreshInlineTimelineNeighbors()
        persistAndWarmAheadInBackground()
    }

    /// Swipe Left = Queue photo for batched deletion; flushes to Apple Photos once every 10 delete decisions.
    func deleteCurrentSwipePhoto() async {
        if let neighbor = inspectedTimelineNeighbor, neighbor.id != currentSwipePhoto?.id {
            inspectedTimelineNeighbor = nil
            await queuePhotosForBatchedDelete([neighbor], origin: .timelineNeighbor)
            return
        }

        inspectedTimelineNeighbor = nil
        guard let target = swipeQueue.first else { return }
        await queuePhotosForBatchedDelete([target], origin: .swipeCard)
    }

    // MARK: - Gallery Multi-Select & Zoomed-In Actions

    func toggleGallerySelection(for item: PhotoItem) {
        if selectedIDs.contains(item.id) {
            selectedIDs.remove(item.id)
        } else {
            selectedIDs.insert(item.id)
        }
    }

    func setGallerySelection(_ selected: Bool, for id: String) {
        if selected {
            selectedIDs.insert(id)
        } else {
            selectedIDs.remove(id)
        }
    }

    func clearGallerySelection() {
        selectedIDs.removeAll()
        isSelecting = false
    }

    /// Explicit Multi-Select "Delete (N)" flushes immediately in a single system prompt (including any queued swipe deletes).
    func deleteSelectedGalleryPhotos() async {
        let ids = selectedIDs
        guard !ids.isEmpty else { return }
        let targets = galleryPhotos.filter { ids.contains($0.id) }
        guard !targets.isEmpty else {
            selectedIDs.removeAll()
            return
        }
        await deletePhotosImmediately(targets, origin: .galleryMultiSelect)
    }

    func openZoom(for item: PhotoItem) {
        zoomedPhoto = item
        refreshInlineTimelineNeighbors(for: item)
        locationResolver.resolveIfNeeded(item.coordinate)
        if let idx = galleryPhotos.firstIndex(where: { $0.id == item.id }) {
            let low = max(0, idx - 2)
            let high = min(galleryPhotos.count, idx + 4)
            backend.preheat(items: Array(galleryPhotos[low..<high]), spec: .screenPreview, targetPixelSize: screenPixelSize)
        }
    }

    func closeZoom() {
        zoomedPhoto = nil
        refreshInlineTimelineNeighbors()
    }

    func stepZoom(by offset: Int) {
        guard let current = zoomedPhoto,
              let idx = galleryPhotos.firstIndex(where: { $0.id == current.id }) else {
            return
        }
        let nextIdx = idx + offset
        guard nextIdx >= 0, nextIdx < galleryPhotos.count else { return }
        openZoom(for: galleryPhotos[nextIdx])
    }

    /// Single-photo Delete inside Zoomed-In Mode shares the 10-delete batch queue so inspecting one-by-one is uninterrupted.
    func deleteZoomedPhoto() async {
        guard let target = zoomedPhoto else { return }
        await queuePhotosForBatchedDelete([target], origin: .galleryZoom)
    }

    // MARK: - Batched & Immediate PhotoKit Deletion

    enum DeleteOrigin {
        case swipeCard
        case galleryMultiSelect
        case galleryZoom
        case timelineNeighbor
    }

    /// Used by Timeline multi-select (>1 photo) or single-photo deletes.
    func deletePhotosDirectly(_ items: [PhotoItem], origin: DeleteOrigin) async {
        if items.count > 1 || origin == .galleryMultiSelect {
            await deletePhotosImmediately(items, origin: origin)
        } else {
            await queuePhotosForBatchedDelete(items, origin: origin)
        }
    }

    /// Queues delete decisions locally and triggers a single iOS PhotoKit confirmation every `deleteBatchThreshold` (10) photos.
    func queuePhotosForBatchedDelete(_ items: [PhotoItem], origin: DeleteOrigin) async {
        guard !items.isEmpty else { return }
        let idSet = Set(items.map(\.id))

        var nextZoomCandidate: PhotoItem?
        if origin == .galleryZoom, let currentZoom = zoomedPhoto,
           let idx = galleryPhotos.firstIndex(where: { $0.id == currentZoom.id }) {
            if idx + 1 < galleryPhotos.count {
                nextZoomCandidate = galleryPhotos[idx + 1]
            } else if idx > 0 {
                nextZoomCandidate = galleryPhotos[idx - 1]
            }
        }

        // Remove immediately from active views
        swipeQueue.removeAll { idSet.contains($0.id) }
        galleryPhotos.removeAll { idSet.contains($0.id) }
        selectedIDs.subtract(idSet)
        if origin == .galleryZoom {
            zoomedPhoto = nextZoomCandidate
        } else if let currentZoom = zoomedPhoto, idSet.contains(currentZoom.id) {
            zoomedPhoto = nil
        }

        let existingPending = pendingDeleteIDSet
        for item in items where !existingPending.contains(item.id) {
            pendingDeleteItems.append(item)
        }

        topUpSwipeQueueIfNeeded()
        topUpGalleryIfNeeded(minimumCount: min(effectiveLibraryCount, Self.galleryBatchSize))
        refreshInlineTimelineNeighbors(for: zoomedPhoto ?? currentSwipePhoto)
        persistAndWarmAheadInBackground()

        if pendingDeleteItems.count >= deleteBatchThreshold {
            await flushPendingDeletes()
        }
    }

    /// Flushes all currently queued delete decisions in ONE single Apple PhotoKit `deleteAssets` prompt.
    @discardableResult
    func flushPendingDeletes() async -> Bool {
        guard !pendingDeleteItems.isEmpty, !isFlushingDeletes else { return false }
        isFlushingDeletes = true
        defer { isFlushingDeletes = false }

        let batch = pendingDeleteItems
        let batchIDs = batch.map(\.id)
        let batchIDSet = Set(batchIDs)

        do {
            let committed = try await backend.deleteAssets(ids: batchIDs)
            if committed {
                pendingDeleteItems.removeAll { batchIDSet.contains($0.id) }
                deletedSessionCount += batch.count
                totalLibraryCount = max(0, totalLibraryCount - batch.count)
                cache.removeCachedAssets(ids: batchIDs)
                topUpSwipeQueueIfNeeded()
                topUpGalleryIfNeeded(minimumCount: min(effectiveLibraryCount, Self.galleryBatchSize))
                refreshInlineTimelineNeighbors(for: zoomedPhoto ?? currentSwipePhoto)
                persistAndWarmAheadInBackground()
                return true
            } else {
                // Keep queued items intact so user can tap the trash pill to retry or ↶ to undo the last photo
                showBanner("Batch delete cancelled · Tap 🗑 \(pendingDeleteItems.count) to retry or ↶ to undo")
                return false
            }
        } catch {
            showBanner("Could not delete queued photos")
            return false
        }
    }

    nonisolated static func clampBatchThreshold(_ value: Int) -> Int {
        min(maxDeleteBatchSize, max(minDeleteBatchSize, value))
    }

    /// Updates the delete batch threshold (persisted across launches) and flushes immediately
    /// if the currently queued delete count already meets or exceeds the new threshold.
    func setDeleteBatchThreshold(_ newThreshold: Int) async {
        let clamped = Self.clampBatchThreshold(newThreshold)
        deleteBatchThreshold = clamped
        userDefaults?.set(clamped, forKey: Self.deleteBatchSizeDefaultsKey)
        if !pendingDeleteItems.isEmpty && pendingDeleteItems.count >= clamped {
            await flushPendingDeletes()
        }
    }

    /// Restores the most recently queued photo back onto the front of the deck before the batch flushes.
    func undoLastPendingDelete() {
        guard let restored = pendingDeleteItems.popLast() else { return }
        inspectedTimelineNeighbor = nil
        if !swipeQueue.contains(where: { $0.id == restored.id }) {
            swipeQueue.insert(restored, at: 0)
        }
        if !galleryPhotos.contains(where: { $0.id == restored.id }) {
            galleryPhotos.insert(restored, at: 0)
        }
        if mode == .gallery && zoomedPhoto != nil {
            zoomedPhoto = restored
        }
        refreshInlineTimelineNeighbors(for: zoomedPhoto ?? currentSwipePhoto)
        persistAndWarmAheadInBackground()
        showBanner("Undid delete")
    }

    /// Used when user explicitly multi-selects photos in Gallery / Timeline and taps "Delete (N)".
    /// Flushes the selected photos PLUS any pending swipe-queued photos together in ONE single system prompt.
    private func deletePhotosImmediately(_ items: [PhotoItem], origin: DeleteOrigin) async {
        let combinedItems = pendingDeleteItems + items.filter { item in
            !pendingDeleteItems.contains(where: { $0.id == item.id })
        }
        let combinedIDs = combinedItems.map(\.id)
        let explicitIDSet = Set(items.map(\.id))
        guard !combinedIDs.isEmpty else { return }

        let previousSwipe = swipeQueue
        let previousGallery = galleryPhotos
        let previousSelected = selectedIDs
        let previousZoomed = zoomedPhoto
        let previousTotal = totalLibraryCount
        let previousPending = pendingDeleteItems

        swipeQueue.removeAll { explicitIDSet.contains($0.id) }
        galleryPhotos.removeAll { explicitIDSet.contains($0.id) }
        selectedIDs.subtract(explicitIDSet)
        pendingDeleteItems.removeAll()
        if origin == .galleryMultiSelect && selectedIDs.isEmpty {
            isSelecting = false
        }
        totalLibraryCount = max(0, totalLibraryCount - combinedItems.count)
        refreshInlineTimelineNeighbors(for: zoomedPhoto ?? currentSwipePhoto)

        do {
            let committed = try await backend.deleteAssets(ids: combinedIDs)
            if committed {
                deletedSessionCount += combinedItems.count
                cache.removeCachedAssets(ids: combinedIDs)
                topUpSwipeQueueIfNeeded()
                topUpGalleryIfNeeded(minimumCount: min(effectiveLibraryCount, Self.galleryBatchSize))
                refreshInlineTimelineNeighbors(for: zoomedPhoto ?? currentSwipePhoto)
                persistAndWarmAheadInBackground()
            } else {
                swipeQueue = previousSwipe
                galleryPhotos = previousGallery
                selectedIDs = previousSelected
                zoomedPhoto = previousZoomed
                totalLibraryCount = previousTotal
                pendingDeleteItems = previousPending
                refreshInlineTimelineNeighbors(for: zoomedPhoto ?? currentSwipePhoto)
                showBanner("Deletion cancelled")
            }
        } catch {
            swipeQueue = previousSwipe
            galleryPhotos = previousGallery
            selectedIDs = previousSelected
            zoomedPhoto = previousZoomed
            totalLibraryCount = previousTotal
            pendingDeleteItems = previousPending
            refreshInlineTimelineNeighbors(for: zoomedPhoto ?? currentSwipePhoto)
            showBanner("Could not delete photos")
        }
    }

    // MARK: - Favorite & Native Context

    func toggleFavorite(for item: PhotoItem) async {
        let targetFavorite = !item.isFavorite
        let ok = await backend.setFavorite(id: item.id, isFavorite: targetFavorite)
        guard ok else { return }

        func updated(_ entry: PhotoItem) -> PhotoItem {
            guard entry.id == item.id else { return entry }
            var copy = entry
            if targetFavorite {
                copy.badges.insert(.favorite)
            } else {
                copy.badges.remove(.favorite)
            }
            return copy
        }

        swipeQueue = swipeQueue.map(updated)
        galleryPhotos = galleryPhotos.map(updated)
        activeInlineNeighbors = activeInlineNeighbors.map(updated)
        if let zoomed = zoomedPhoto, zoomed.id == item.id {
            zoomedPhoto = updated(zoomed)
        }
        if let neighbor = inspectedTimelineNeighbor, neighbor.id == item.id {
            inspectedTimelineNeighbor = updated(neighbor)
        }
        if let info = infoSheetPhoto, info.id == item.id {
            infoSheetPhoto = updated(info)
        }
    }

    func timelineWindow(around item: PhotoItem, radius: Int) -> [PhotoItem] {
        let pendingIDs = pendingDeleteIDSet
        let items = backend.timelineWindow(around: item, radius: radius)
            .filter { $0.id == item.id || !pendingIDs.contains($0.id) }
        backend.preheat(items: items, spec: .thumbnail, targetPixelSize: thumbnailPixelSize)
        return items
    }

    func refreshInlineTimelineNeighbors(for explicitAnchor: PhotoItem? = nil) {
        guard let anchor = explicitAnchor ?? zoomedPhoto ?? currentSwipePhoto else {
            activeInlineNeighbors = []
            return
        }
        let pendingIDs = pendingDeleteIDSet
        let neighbors = backend.timelineWindow(around: anchor, radius: 7)
            .filter { $0.id == anchor.id || !pendingIDs.contains($0.id) }
        activeInlineNeighbors = neighbors
        backend.preheat(items: neighbors, spec: .thumbnail, targetPixelSize: thumbnailPixelSize)
    }

    // MARK: - Image Loading Bridge (3-Tier Cache -> PhotoKit)

    func immediateImage(for id: String, tier: CachedImageTier) -> (image: UIImage, isFullTier: Bool)? {
        cache.bestImmediateImage(for: id, preferred: tier)
    }

    @discardableResult
    func loadImage(
        for id: String,
        spec: PhotoImageSpec,
        onImage: @escaping @MainActor (UIImage, Bool) -> Void
    ) -> Int32? {
        let tier: CachedImageTier = (spec == .thumbnail) ? .thumbnail : .preview

        if spec != .fullResolution, let memoryHit = cache.memoryImage(for: id, tier: tier) {
            onImage(memoryHit, true)
            return nil
        }

        if spec != .thumbnail, let quickThumb = cache.memoryImage(for: id, tier: .thumbnail) {
            onImage(quickThumb, false)
        }

        if spec != .fullResolution {
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let diskHit = await self.cache.loadDiskImageAsync(for: id, tier: tier) {
                    onImage(diskHit, true)
                }
            }
        }

        let targetSize: CGSize
        switch spec {
        case .thumbnail:
            targetSize = thumbnailPixelSize
        case .screenPreview:
            targetSize = screenPixelSize
        case .fullResolution:
            targetSize = CGSize(width: screenPixelSize.width * 2, height: screenPixelSize.height * 2)
        }

        return backend.requestImage(for: id, spec: spec, targetPixelSize: targetSize) { [weak self] image, isFinal in
            if let self {
                if spec == .thumbnail {
                    self.cache.storeInMemory(image, for: id, tier: .thumbnail)
                } else if isFinal {
                    self.cache.storeInMemory(image, for: id, tier: .preview)
                }
            }
            onImage(image, isFinal)
        }
    }

    // MARK: - Background Pre-Warming & Persistence

    private func recordReviewed(id: String) {
        guard reviewedIDSet.insert(id).inserted else { return }
        reviewedIDs.append(id)
        if reviewedIDs.count > BackgroundPhotoCache.maxPersistedReviewedIDs {
            let removed = reviewedIDs.removeFirst()
            reviewedIDSet.remove(removed)
        }
    }

    private func persistAndWarmAheadInBackground() {
        let warmPreviews = Array(swipeQueue.prefix(BackgroundPhotoCache.maxWarmDiskPreviews))
        let warmThumbs = Array(swipeQueue.prefix(24)) + Array(galleryPhotos.prefix(60))

        backend.preheat(items: Array(swipeQueue.prefix(14)), spec: .screenPreview, targetPixelSize: screenPixelSize)
        backend.preheat(items: Array(galleryPhotos.prefix(64)), spec: .thumbnail, targetPixelSize: thumbnailPixelSize)

        let upcomingCoords = swipeQueue.prefix(8).compactMap(\.coordinate)
        locationResolver.resolveBatch(upcomingCoords)

        guard !launchConfig.isDemo else { return }

        let deck = PersistedWarmDeck(
            savedAt: Date(),
            swipeItems: swipeQueue,
            galleryItems: galleryPhotos,
            reviewedIDs: reviewedIDs,
            pendingDeleteItems: pendingDeleteItems
        )
        cache.savePersistedDeck(deck)

        for item in warmPreviews.prefix(10) where cache.memoryImage(for: item.id, tier: .preview) == nil {
            _ = backend.requestImage(for: item.id, spec: .screenPreview, targetPixelSize: screenPixelSize) { [weak self] image, isFinal in
                guard isFinal else { return }
                self?.cache.storeImage(image, for: item.id, tier: .preview, persistToDisk: true)
            }
        }
        for item in warmThumbs.prefix(48) where cache.memoryImage(for: item.id, tier: .thumbnail) == nil {
            _ = backend.requestImage(for: item.id, spec: .thumbnail, targetPixelSize: thumbnailPixelSize) { [weak self] image, isFinal in
                guard isFinal else { return }
                self?.cache.storeImage(image, for: item.id, tier: .thumbnail, persistToDisk: true)
            }
        }

        let protectedPendingIDs = pendingDeleteIDSet
        cache.pruneDiskCache(
            keepingPreviewIDs: Set(warmPreviews.map(\.id)).union(protectedPendingIDs),
            keepingThumbnailIDs: Set(warmThumbs.map(\.id)).union(protectedPendingIDs)
        )
    }

    private func reconcileWithExternalLibraryChange() {
        let newTotal = backend.totalPhotoCount()
        totalLibraryCount = newTotal
        if !pendingDeleteItems.isEmpty {
            pendingDeleteItems = backend.items(forIDs: pendingDeleteItems.map(\.id))
        }
        let pendingIDs = pendingDeleteIDSet
        if !swipeQueue.isEmpty {
            swipeQueue = backend.items(forIDs: swipeQueue.map(\.id))
                .filter { !pendingIDs.contains($0.id) }
        }
        if !galleryPhotos.isEmpty {
            galleryPhotos = backend.items(forIDs: galleryPhotos.map(\.id))
                .filter { !pendingIDs.contains($0.id) }
        }
        let validGalleryIDs = Set(galleryPhotos.map(\.id))
        selectedIDs = selectedIDs.intersection(validGalleryIDs)
        if let zoomed = zoomedPhoto, !validGalleryIDs.contains(zoomed.id) {
            zoomedPhoto = nil
        }
        topUpSwipeQueueIfNeeded()
        topUpGalleryIfNeeded(minimumCount: min(effectiveLibraryCount, Self.galleryBatchSize))
        refreshInlineTimelineNeighbors(for: zoomedPhoto ?? currentSwipePhoto)
    }

    private func showBanner(_ text: String) {
        statusBannerMessage = text
        bannerDismissTask?.cancel()
        bannerDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            guard !Task.isCancelled else { return }
            self?.statusBannerMessage = nil
        }
    }
}

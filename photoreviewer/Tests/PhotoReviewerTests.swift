import Photos
import UIKit
import XCTest
@testable import PhotoReviewer

private struct SeededRNG: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { self.state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

private final class MockPhotoLibraryBackend: PhotoLibraryBackend {
    var onLibraryExternalChange: (@MainActor () -> Void)?
    var auth: PhotoAuthorizationState = .authorized
    var storedItems: [PhotoItem]
    var extraTagsByID: [String: Set<PhotoFilterTag>] = [:]
    var albumIDsByItemID: [String: Set<String>] = [:]
    var albums: [PhotoAlbumDescriptor] = []
    var activeFilter: PhotoLibraryFilter = .allPhotos
    var shouldAllowDelete: Bool = true
    private(set) var deletedBatches: [[String]] = []
    private let sampleImage: UIImage

    init(count: Int = 12) {
        let base = Date(timeIntervalSince1970: 1_760_000_000)
        let coord = PhotoCoordinate(latitude: 42.3601, longitude: -71.0942)
        self.storedItems = (0..<count).map { idx in
            PhotoItem(
                id: "asset-\(idx)",
                creationDate: base.addingTimeInterval(TimeInterval(idx * 15)),
                pixelWidth: 4032,
                pixelHeight: 3024,
                coordinate: coord,
                badges: idx % 3 == 0 ? [.livePhoto, .hdr] : [.hdr],
                chronologicalIndex: idx
            )
        }
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64))
        self.sampleImage = renderer.image { ctx in
            UIColor.systemBlue.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        }
    }

    func authorizationState() -> PhotoAuthorizationState { auth }
    func requestAuthorization() async -> PhotoAuthorizationState { auth }

    func prepareLibrary(filter: PhotoLibraryFilter) async -> LibraryPreparationResult {
        activeFilter = filter
        return LibraryPreparationResult(
            unfilteredCount: storedItems.count,
            filteredCount: filteredItems().count
        )
    }

    func applyFilter(_ filter: PhotoLibraryFilter) async -> Int {
        activeFilter = filter
        return filteredItems().count
    }

    func fetchCatalog() async -> PhotoLibraryCatalog {
        var counts: [PhotoFilterTag: Int] = [:]
        for tag in PhotoFilterTag.allCases {
            counts[tag] = storedItems.filter { tags(for: $0).contains(tag) }.count
        }
        return PhotoLibraryCatalog(albums: albums, tagCounts: counts)
    }

    func totalPhotoCount() -> Int { storedItems.count }
    func filteredPhotoCount() -> Int { filteredItems().count }

    func matchingFilteredIDs(from ids: [String]) -> Set<String> {
        let allowed = Set(filteredItems().map(\.id))
        return Set(ids).intersection(allowed)
    }

    private func tags(for item: PhotoItem) -> Set<PhotoFilterTag> {
        var result = extraTagsByID[item.id] ?? []
        if item.isScreenshot { result.insert(.screenshot) }
        if item.isFavorite { result.insert(.favorite) }
        if item.isLivePhoto { result.insert(.livePhoto) }
        if item.isDepthEffect { result.insert(.portrait) }
        if item.isPanorama { result.insert(.panorama) }
        if item.isHDR { result.insert(.hdr) }
        if item.coordinate != nil { result.insert(.geotagged) }
        return result
    }

    private func filteredItems() -> [PhotoItem] {
        guard !activeFilter.isUnfiltered else { return storedItems }
        return storedItems.filter { item in
            activeFilter.matches(
                tags: tags(for: item),
                albumIDs: albumIDsByItemID[item.id] ?? []
            )
        }
    }

    func items(forIDs ids: [String]) -> [PhotoItem] {
        let map = Dictionary(uniqueKeysWithValues: storedItems.enumerated().map { idx, item -> (String, PhotoItem) in
            var updated = item
            updated.chronologicalIndex = idx
            return (item.id, updated)
        })
        return ids.compactMap { map[$0] }
    }

    func sampleRandomItems(count: Int, excludingIDs: Set<String>) -> [PhotoItem] {
        let indexByID = Dictionary(uniqueKeysWithValues: storedItems.enumerated().map { ($0.element.id, $0.offset) })
        let filtered = filteredItems().compactMap { item -> PhotoItem? in
            guard !excludingIDs.contains(item.id) else { return nil }
            var copy = item
            copy.chronologicalIndex = indexByID[item.id]
            return copy
        }
        return Array(filtered.prefix(count))
    }

    func timelineWindow(around item: PhotoItem, radius: Int) -> [PhotoItem] {
        guard let idx = storedItems.firstIndex(where: { $0.id == item.id }) else { return [item] }
        let range = TimelineNeighborhood.windowRange(around: idx, totalCount: storedItems.count, radius: radius)
        return range.map { i in
            var copy = storedItems[i]
            copy.chronologicalIndex = i
            return copy
        }
    }

    func requestImage(
        for id: String,
        spec: PhotoImageSpec,
        targetPixelSize: CGSize,
        onUpdate: @escaping @MainActor (UIImage, Bool) -> Void
    ) -> Int32? {
        guard storedItems.contains(where: { $0.id == id }) else { return nil }
        let img = sampleImage
        Task { @MainActor in
            onUpdate(img, true)
        }
        return 42
    }

    func cancelImageRequest(_ requestID: Int32) {}
    func requestLivePhoto(for id: String, targetPixelSize: CGSize) async -> PHLivePhoto? { nil }
    func fetchExifSummary(for id: String) async -> PhotoExifSummary {
        PhotoExifSummary(cameraModel: "iPhone 17 Pro", lensModel: "24 mm", focalLengthMM: 24, aperture: 1.8, shutterSpeed: "1/120s", iso: 100)
    }
    func preheat(items: [PhotoItem], spec: PhotoImageSpec, targetPixelSize: CGSize) {}

    func deleteAssets(ids: [String]) async throws -> Bool {
        deletedBatches.append(ids)
        guard shouldAllowDelete else { return false }
        let set = Set(ids)
        storedItems.removeAll { set.contains($0.id) }
        return true
    }

    func setFavorite(id: String, isFavorite: Bool) async -> Bool {
        guard let idx = storedItems.firstIndex(where: { $0.id == id }) else { return false }
        if isFavorite {
            storedItems[idx].badges.insert(.favorite)
        } else {
            storedItems[idx].badges.remove(.favorite)
        }
        return true
    }
}

final class PhotoReviewerTests: XCTestCase {
    func testRandomDeckSamplerLargeLibraryAndExclusion() {
        var rng = SeededRNG(seed: 12345)
        let excluded: Set<Int> = [0, 1, 2, 500, 99_999]
        let sampled = RandomDeckSampler.sampleIndices(
            totalCount: 100_000,
            batchSize: 64,
            excludedIndices: excluded,
            using: &rng
        )
        XCTAssertEqual(sampled.count, 64)
        XCTAssertEqual(Set(sampled).count, 64, "Sampled indices must be unique")
        XCTAssertTrue(sampled.allSatisfy { $0 >= 0 && $0 < 100_000 && !excluded.contains($0) })

        // Nearly exhausted small library path (partial Fisher-Yates)
        let tightExcluded: Set<Int> = [0, 2, 4, 5, 7, 8]
        let remaining = RandomDeckSampler.sampleIndices(
            totalCount: 10,
            batchSize: 10,
            excludedIndices: tightExcluded,
            using: &rng
        )
        XCTAssertEqual(Set(remaining), Set([1, 3, 6, 9]))
    }

    func testCoordinateGridQuantizationSharesNearbyCells() {
        let spotA = PhotoCoordinate(latitude: 42.36010, longitude: -71.09420)
        let spotB = PhotoCoordinate(latitude: 42.36025, longitude: -71.09410)
        let distant = PhotoCoordinate(latitude: 35.01700, longitude: 135.67130)

        XCTAssertEqual(spotA.gridKey, spotB.gridKey)
        XCTAssertNotEqual(spotA.gridKey, distant.gridKey)
        XCTAssertTrue(spotA.formattedCoordinates.contains("N"))
        XCTAssertTrue(spotA.formattedCoordinates.contains("W"))
    }

    func testTimelineNeighborhoodBurstSummaryAndDayGrouping() {
        let t0 = Date(timeIntervalSince1970: 1_760_470_000)
        let items: [PhotoItem] = [
            PhotoItem(id: "a", creationDate: t0.addingTimeInterval(-8), pixelWidth: 4032, pixelHeight: 3024, coordinate: nil, badges: []),
            PhotoItem(id: "b", creationDate: t0, pixelWidth: 4032, pixelHeight: 3024, coordinate: nil, badges: []),
            PhotoItem(id: "c", creationDate: t0.addingTimeInterval(5), pixelWidth: 4032, pixelHeight: 3024, coordinate: nil, badges: []),
            PhotoItem(id: "d", creationDate: t0.addingTimeInterval(86_400 * 2), pixelWidth: 4032, pixelHeight: 3024, coordinate: nil, badges: []),
        ]

        let summary = TimelineNeighborhood.sameMomentSummary(anchor: items[1], neighbors: items)
        XCTAssertEqual(summary, "3 shots within 2 min")
        XCTAssertEqual(TimelineNeighborhood.relativeDeltaText(from: t0, to: t0), "Selected")
        XCTAssertEqual(TimelineNeighborhood.relativeDeltaText(from: t0, to: t0.addingTimeInterval(-8)), "−8s")
        XCTAssertEqual(TimelineNeighborhood.relativeDeltaText(from: t0, to: t0.addingTimeInterval(5)), "+5s")

        let groups = TimelineNeighborhood.groupByDay(items)
        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(groups[0].items.count, 3)
        XCTAssertEqual(groups[1].items.count, 1)
    }

    func testBackgroundPhotoCacheWarmDeckAndDiskImageRoundTrip() throws {
        let tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("PhotoReviewerCacheTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let cache = BackgroundPhotoCache(directoryURL: tempDir)
        let item = PhotoItem(
            id: "ED7AC36B-A150-4C38-BB8C-B6D696F4F2ED/L0/001",
            creationDate: Date(timeIntervalSince1970: 1_760_470_000),
            pixelWidth: 4032,
            pixelHeight: 3024,
            coordinate: PhotoCoordinate(latitude: 37.7749, longitude: -122.4194),
            badges: [.livePhoto, .hdr],
            chronologicalIndex: 12
        )

        let deck = PersistedWarmDeck(
            savedAt: Date(timeIntervalSince1970: 1_760_470_100),
            swipeItems: [item],
            galleryItems: [item],
            reviewedIDs: ["earlier-1"]
        )
        try cache.savePersistedDeckSync(deck)

        let loadedDeck = cache.loadPersistedDeckSync()
        XCTAssertEqual(loadedDeck?.swipeItems.first?.id, item.id)
        XCTAssertEqual(loadedDeck?.reviewedIDs, ["earlier-1"])

        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 80, height: 60))
        let img = renderer.image { ctx in
            UIColor.systemOrange.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 80, height: 60))
        }
        let diskURL = cache.imageFileURL(for: item.id, tier: .preview)
        try XCTUnwrap(img.jpegData(compressionQuality: 0.85)).write(to: diskURL)

        let reloadedCache = BackgroundPhotoCache(directoryURL: tempDir)
        let hydrated = reloadedCache.loadDiskImageSync(for: item.id, tier: .preview)
        XCTAssertNotNil(hydrated)
    }

    @MainActor
    func testSwipeRightKeepLeavesLibraryUntouchedAndAdvancesDeck() async {
        let tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("PhotoReviewerKeepTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let backend = MockPhotoLibraryBackend(count: 8)
        let cache = BackgroundPhotoCache(directoryURL: tempDir)
        let resolver = LocationResolver(cache: cache)
        let controller = PhotoReviewController(backend: backend, cache: cache, locationResolver: resolver)

        await controller.bootIfNeeded()
        let firstID = try? XCTUnwrap(controller.currentSwipePhoto?.id)
        let secondID = try? XCTUnwrap(controller.nextSwipePhoto?.id)
        XCTAssertNotNil(firstID)
        XCTAssertNotNil(secondID)

        controller.keepCurrentSwipePhoto()

        XCTAssertEqual(controller.currentSwipePhoto?.id, secondID)
        XCTAssertEqual(controller.keptSessionCount, 1)
        XCTAssertEqual(controller.deletedSessionCount, 0)
        XCTAssertTrue(backend.deletedBatches.isEmpty, "Swipe right (Save/Keep) must not modify or delete library assets")
        XCTAssertEqual(controller.totalLibraryCount, 8)
    }

    @MainActor
    func testSwipeDeletesBatchEveryTenDecisionsWithUndoAndManualFlush() async {
        let tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("PhotoReviewerBatchDeleteTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let backend = MockPhotoLibraryBackend(count: 16)
        let cache = BackgroundPhotoCache(directoryURL: tempDir)
        let resolver = LocationResolver(cache: cache)
        let controller = PhotoReviewController(backend: backend, cache: cache, locationResolver: resolver)
        XCTAssertEqual(controller.deleteBatchThreshold, 10)

        await controller.bootIfNeeded()

        // Swipes 1..9 queue silently without triggering any PhotoKit delete prompt
        var expectedBatchIDs: [String] = []
        for step in 1...9 {
            let currentID = controller.currentSwipePhoto!.id
            expectedBatchIDs.append(currentID)
            await controller.deleteCurrentSwipePhoto()
            XCTAssertTrue(backend.deletedBatches.isEmpty, "No system prompt should fire at \(step)/10")
            XCTAssertEqual(controller.pendingDeleteCount, step)
            XCTAssertEqual(controller.effectiveLibraryCount, 16 - step)
            XCTAssertFalse(controller.galleryPhotos.contains(where: { $0.id == currentID }))
        }

        // Test Undo on the 9th queued delete before reaching 10
        let ninthID = expectedBatchIDs.removeLast()
        controller.undoLastPendingDelete()
        XCTAssertEqual(controller.pendingDeleteCount, 8)
        XCTAssertEqual(controller.currentSwipePhoto?.id, ninthID)
        XCTAssertEqual(controller.effectiveLibraryCount, 8)

        // Re-delete 9th and then 10th -> triggers ONE single PhotoKit deleteAssets batch of all 10 IDs
        expectedBatchIDs.append(controller.currentSwipePhoto!.id)
        await controller.deleteCurrentSwipePhoto()
        XCTAssertEqual(controller.pendingDeleteCount, 9)
        XCTAssertTrue(backend.deletedBatches.isEmpty)

        expectedBatchIDs.append(controller.currentSwipePhoto!.id)
        await controller.deleteCurrentSwipePhoto()
        XCTAssertEqual(backend.deletedBatches.count, 1, "10th delete decision must flush once")
        XCTAssertEqual(backend.deletedBatches[0], expectedBatchIDs)
        XCTAssertEqual(controller.pendingDeleteCount, 0)
        XCTAssertEqual(controller.deletedSessionCount, 10)
        XCTAssertEqual(controller.totalLibraryCount, 6)

        // Queue 2 more and test manual flush when user declines vs accepts OS prompt
        let extra1 = controller.currentSwipePhoto!.id
        await controller.deleteCurrentSwipePhoto()
        let extra2 = controller.currentSwipePhoto!.id
        await controller.deleteCurrentSwipePhoto()
        XCTAssertEqual(controller.pendingDeleteCount, 2)

        backend.shouldAllowDelete = false
        let cancelledResult = await controller.flushPendingDeletes()
        XCTAssertFalse(cancelledResult)
        XCTAssertEqual(controller.pendingDeleteCount, 2, "Cancelled batch prompt preserves queued decisions for retry or undo")

        backend.shouldAllowDelete = true
        let retryResult = await controller.flushPendingDeletes()
        XCTAssertTrue(retryResult)
        XCTAssertEqual(controller.pendingDeleteCount, 0)
        XCTAssertEqual(backend.deletedBatches.last, [extra1, extra2])
        XCTAssertEqual(controller.deletedSessionCount, 12)
    }

    @MainActor
    func testGalleryMultiSelectBatchDeleteCombinesQueuedDeletesAndZoomQueues() async {
        let tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("PhotoReviewerGalleryTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let backend = MockPhotoLibraryBackend(count: 10)
        let cache = BackgroundPhotoCache(directoryURL: tempDir)
        let resolver = LocationResolver(cache: cache)
        let controller = PhotoReviewController(backend: backend, cache: cache, locationResolver: resolver)

        await controller.bootIfNeeded()
        XCTAssertEqual(controller.galleryPhotos.count, 10)

        // Queue 1 photo via Zoomed-In Delete (no immediate prompt)
        let zoomTarget = controller.galleryPhotos[0]
        let expectedNextAfterZoomDelete = controller.galleryPhotos[1]
        controller.openZoom(for: zoomTarget)
        await controller.deleteZoomedPhoto()
        XCTAssertEqual(controller.zoomedPhoto?.id, expectedNextAfterZoomDelete.id)
        XCTAssertEqual(controller.pendingDeleteCount, 1)
        XCTAssertTrue(backend.deletedBatches.isEmpty)
        controller.closeZoom()

        // Multi-select 3 photos in Gallery and tap Delete -> flushes all 4 (1 queued + 3 selected) in ONE prompt
        controller.isSelecting = true
        let batch = Array(controller.galleryPhotos.prefix(3))
        for item in batch {
            controller.toggleGallerySelection(for: item)
        }
        XCTAssertEqual(controller.selectedIDs.count, 3)

        await controller.deleteSelectedGalleryPhotos()
        XCTAssertEqual(backend.deletedBatches.count, 1)
        XCTAssertEqual(Set(backend.deletedBatches[0]), Set([zoomTarget.id] + batch.map(\.id)))
        XCTAssertEqual(controller.pendingDeleteCount, 0)
        XCTAssertFalse(controller.isSelecting)
        XCTAssertTrue(controller.selectedIDs.isEmpty)
        XCTAssertEqual(controller.galleryPhotos.count, 6)
    }

    func testPersistedWarmDeckDecodesLegacyV1WithoutPendingDeletes() throws {
        let v1JSON = """
        {
          "version": 1,
          "savedAt": "2026-12-27T23:00:00Z",
          "swipeItems": [],
          "galleryItems": [],
          "reviewedIDs": ["abc"]
        }
        """.data(using: .utf8)!
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(PersistedWarmDeck.self, from: v1JSON)
        XCTAssertEqual(decoded.reviewedIDs, ["abc"])
        XCTAssertTrue(decoded.pendingDeleteItems.isEmpty)
    }

    @MainActor
    func testControllerPersistsAndHydratesWarmDeckOnColdRelaunch() async throws {
        let tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("PhotoReviewerColdBootTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Session 1: Boot live controller (isDemo = false), review one photo, let background cache persist
        let backend1 = MockPhotoLibraryBackend(count: 10)
        let cache1 = BackgroundPhotoCache(directoryURL: tempDir)
        let resolver1 = LocationResolver(cache: cache1)
        let controller1 = PhotoReviewController(
            backend: backend1,
            cache: cache1,
            locationResolver: resolver1,
            launchConfig: LaunchConfiguration(isDemo: false)
        )

        await controller1.bootIfNeeded()
        let keptID = try XCTUnwrap(controller1.currentSwipePhoto?.id)
        controller1.keepCurrentSwipePhoto()
        let expectedNextFrontID = try XCTUnwrap(controller1.currentSwipePhoto?.id)

        // Allow async background IO queue to flush deck.json + JPEG files
        try await Task.sleep(nanoseconds: 250_000_000)

        // Session 2: Fresh cache + fresh controller cold-launches from tempDir
        let cache2 = BackgroundPhotoCache(directoryURL: tempDir)
        let persisted = try XCTUnwrap(cache2.loadPersistedDeckSync())
        XCTAssertEqual(persisted.swipeItems.first?.id, expectedNextFrontID)
        XCTAssertTrue(persisted.reviewedIDs.contains(keptID))
        XCTAssertNotNil(cache2.loadDiskImageSync(for: expectedNextFrontID, tier: .preview))

        let resolver2 = LocationResolver(cache: cache2)
        let controller2 = PhotoReviewController(
            backend: backend1,
            cache: cache2,
            locationResolver: resolver2,
            launchConfig: LaunchConfiguration(isDemo: false)
        )
        await controller2.bootIfNeeded()
        XCTAssertEqual(controller2.currentSwipePhoto?.id, expectedNextFrontID)
    }

    @MainActor
    func testAdjustableDeleteBatchThresholdPersistsAndAutoFlushesWhenLowered() async {
        let suiteName = "PhotoReviewerThresholdTest-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent(suiteName, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let backend = MockPhotoLibraryBackend(count: 12)
        let cache = BackgroundPhotoCache(directoryURL: tempDir)
        let resolver = LocationResolver(cache: cache)
        let controller = PhotoReviewController(
            backend: backend,
            cache: cache,
            locationResolver: resolver,
            userDefaults: defaults
        )

        // Default is 10
        XCTAssertEqual(controller.deleteBatchThreshold, 10)
        await controller.bootIfNeeded()

        // Raise to custom 25 -> persisted across instances
        await controller.setDeleteBatchThreshold(25)
        XCTAssertEqual(controller.deleteBatchThreshold, 25)

        let secondController = PhotoReviewController(
            backend: backend,
            cache: cache,
            locationResolver: resolver,
            userDefaults: defaults
        )
        XCTAssertEqual(secondController.deleteBatchThreshold, 25)

        // Queue 4 deletes without flushing
        for _ in 0..<4 {
            await controller.deleteCurrentSwipePhoto()
        }
        XCTAssertEqual(controller.pendingDeleteCount, 4)
        XCTAssertTrue(backend.deletedBatches.isEmpty)

        // Lower threshold to 3 -> immediately flushes the 4 queued items
        await controller.setDeleteBatchThreshold(3)
        XCTAssertEqual(controller.deleteBatchThreshold, 3)
        XCTAssertEqual(controller.pendingDeleteCount, 0)
        XCTAssertEqual(backend.deletedBatches.count, 1)
        XCTAssertEqual(backend.deletedBatches[0].count, 4)
    }

    func testPhotoLibraryFilterInvariantsPresetsAndCombinations() throws {
        // Default presets match bijectively
        XCTAssertEqual(PhotoLibraryFilter.allPhotos.matchedQuickPreset, .allPhotos)
        XCTAssertEqual(PhotoLibraryFilter.screenshotsOnly.matchedQuickPreset, .screenshotsOnly)
        XCTAssertEqual(PhotoLibraryFilter.excludeScreenshots.matchedQuickPreset, .excludeScreenshots)
        XCTAssertTrue(PhotoLibraryFilter.allPhotos.isUnfiltered)
        XCTAssertFalse(PhotoLibraryFilter.screenshotsOnly.isCustom)
        XCTAssertFalse(PhotoLibraryFilter.excludeScreenshots.isCustom)

        // Setting include clears exclude and vice versa (disjoint invariant)
        var filter = PhotoLibraryFilter.allPhotos
        filter.setState(.include, for: .screenshot)
        XCTAssertEqual(filter.state(for: .screenshot), .include)
        filter.setState(.exclude, for: .screenshot)
        XCTAssertEqual(filter.state(for: .screenshot), .exclude)
        XCTAssertFalse(filter.includedTags.contains(.screenshot))

        // Init normalizes contradictory inputs (exclude wins)
        let normalized = PhotoLibraryFilter(
            includedTags: [.screenshot, .favorite],
            excludedTags: [.screenshot],
            includedAlbumIDs: ["a1", "a2"],
            excludedAlbumIDs: ["a2"]
        )
        XCTAssertEqual(normalized.includedTags, [.favorite])
        XCTAssertEqual(normalized.excludedTags, [.screenshot])
        XCTAssertEqual(normalized.includedAlbumIDs, ["a1"])
        XCTAssertEqual(normalized.excludedAlbumIDs, ["a2"])
        XCTAssertTrue(normalized.isCustom)

        // Match Any vs Match All with exclusions always winning
        var anyFilter = PhotoLibraryFilter(
            includedTags: [.favorite],
            excludedTags: [.screenshot],
            includedAlbumIDs: ["album-travel"],
            includeMatchMode: .any
        )
        XCTAssertTrue(anyFilter.matches(tags: [.favorite], albumIDs: []))
        XCTAssertTrue(anyFilter.matches(tags: [.hdr], albumIDs: ["album-travel"]))
        XCTAssertFalse(anyFilter.matches(tags: [.favorite, .screenshot], albumIDs: ["album-travel"]))
        XCTAssertFalse(anyFilter.matches(tags: [.hdr], albumIDs: []))

        anyFilter.includeMatchMode = .all
        XCTAssertFalse(anyFilter.matches(tags: [.favorite], albumIDs: []))
        XCTAssertFalse(anyFilter.matches(tags: [.hdr], albumIDs: ["album-travel"]))
        XCTAssertTrue(anyFilter.matches(tags: [.favorite, .hdr], albumIDs: ["album-travel"]))
        XCTAssertFalse(anyFilter.matches(tags: [.favorite, .screenshot], albumIDs: ["album-travel"]))

        // Round-trip Codable
        let encoded = try JSONEncoder().encode(anyFilter)
        let decoded = try JSONDecoder().decode(PhotoLibraryFilter.self, from: encoded)
        XCTAssertEqual(decoded, anyFilter)
    }

    @MainActor
    func testControllerScreenshotAndCustomFiltersWithPendingDeletesAndPersistence() async throws {
        let suiteName = "PhotoReviewerFilterTest-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent(suiteName, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let backend = MockPhotoLibraryBackend(count: 6)
        // Configure:
        // asset-0: screenshot + album-receipts
        // asset-1: screenshot + album-travel
        // asset-2: favorite + album-travel
        // asset-3: normal photo + album-travel
        // asset-4: selfie + album-family
        // asset-5: favorite + normal
        backend.storedItems[0].badges = [.screenshot]
        backend.storedItems[1].badges = [.screenshot]
        backend.storedItems[2].badges = [.favorite, .hdr]
        backend.storedItems[3].badges = [.hdr]
        backend.storedItems[4].badges = [.livePhoto]
        backend.storedItems[5].badges = [.favorite]
        backend.extraTagsByID["asset-4"] = [.selfie]
        backend.albumIDsByItemID = [
            "asset-0": ["album-receipts"],
            "asset-1": ["album-travel"],
            "asset-2": ["album-travel"],
            "asset-3": ["album-travel"],
            "asset-4": ["album-family"],
        ]
        backend.albums = [
            PhotoAlbumDescriptor(id: "album-travel", title: "Travel", kind: .userAlbum, estimatedPhotoCount: 3),
            PhotoAlbumDescriptor(id: "album-receipts", title: "Receipts", kind: .userAlbum, estimatedPhotoCount: 1),
            PhotoAlbumDescriptor(id: "album-family", title: "Family", kind: .sharedAlbum, estimatedPhotoCount: 1),
        ]

        let cache = BackgroundPhotoCache(directoryURL: tempDir)
        let resolver = LocationResolver(cache: cache)
        let controller = PhotoReviewController(
            backend: backend,
            cache: cache,
            locationResolver: resolver,
            launchConfig: LaunchConfiguration(isDemo: false),
            userDefaults: defaults
        )

        await controller.bootIfNeeded()
        XCTAssertEqual(controller.unfilteredLibraryCount, 6)
        XCTAssertEqual(controller.effectiveLibraryCount, 6)

        // 1. Switch to Screenshots Only -> exactly 2 screenshots
        await controller.applyQuickPreset(.screenshotsOnly)
        XCTAssertEqual(controller.totalLibraryCount, 2)
        XCTAssertEqual(controller.effectiveLibraryCount, 2)
        XCTAssertEqual(Set(controller.swipeQueue.map(\.id)), Set(["asset-0", "asset-1"]))

        // Queue 1 screenshot delete (stays pending, not flushed)
        await controller.deleteCurrentSwipePhoto()
        XCTAssertEqual(controller.pendingDeleteCount, 1)
        XCTAssertEqual(controller.effectiveLibraryCount, 1)

        // 2. Switch to All Except Screenshots -> pending screenshot does NOT reduce non-screenshot count (4)
        await controller.applyQuickPreset(.excludeScreenshots)
        XCTAssertEqual(controller.totalLibraryCount, 4)
        XCTAssertEqual(controller.effectiveLibraryCount, 4)
        XCTAssertEqual(controller.pendingDeleteCount, 1)
        XCTAssertEqual(Set(controller.swipeQueue.map(\.id)), Set(["asset-2", "asset-3", "asset-4", "asset-5"]))

        // Undo the queued screenshot while in Exclude Screenshots -> removes pending delete without injecting screenshot into deck
        controller.undoLastPendingDelete()
        XCTAssertEqual(controller.pendingDeleteCount, 0)
        XCTAssertFalse(controller.swipeQueue.contains(where: { $0.isScreenshot }))

        // 3. Custom combination: Album "Travel" + Exclude Screenshots -> asset-2 and asset-3
        await controller.setFilterAlbumState(.include, forAlbumID: "album-travel")
        XCTAssertEqual(Set(controller.swipeQueue.map(\.id)), Set(["asset-2", "asset-3"]))

        // 4. Add Include Favorite + Match All -> only asset-2
        await controller.setFilterTagState(.include, for: .favorite)
        await controller.setFilterIncludeMatchMode(.all)
        XCTAssertEqual(controller.swipeQueue.map(\.id), ["asset-2"])

        // 5. Save custom filter and verify both activeFilter and savedFilters persist across controller relaunch
        controller.saveCurrentFilter(named: "Best Travel")
        XCTAssertEqual(controller.savedFilters.count, 1)
        XCTAssertEqual(controller.activeFilterCompactLabel, "Best Travel")

        let relaunched = PhotoReviewController(
            backend: backend,
            cache: cache,
            locationResolver: resolver,
            launchConfig: LaunchConfiguration(isDemo: false),
            userDefaults: defaults
        )
        XCTAssertEqual(relaunched.activeFilter, controller.activeFilter)
        XCTAssertEqual(relaunched.savedFilters.map(\.name), ["Best Travel"])
    }
}

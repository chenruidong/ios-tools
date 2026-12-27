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
    func prepareLibrary() async -> Int { storedItems.count }
    func totalPhotoCount() -> Int { storedItems.count }

    func items(forIDs ids: [String]) -> [PhotoItem] {
        let map = Dictionary(uniqueKeysWithValues: storedItems.enumerated().map { idx, item -> (String, PhotoItem) in
            var updated = item
            updated.chronologicalIndex = idx
            return (item.id, updated)
        })
        return ids.compactMap { map[$0] }
    }

    func sampleRandomItems(count: Int, excludingIDs: Set<String>) -> [PhotoItem] {
        let filtered = storedItems.enumerated().compactMap { idx, item -> PhotoItem? in
            guard !excludingIDs.contains(item.id) else { return nil }
            var copy = item
            copy.chronologicalIndex = idx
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
    func testSwipeLeftDeletesDirectlyAndRollsBackWhenSystemPromptCancelled() async {
        let tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("PhotoReviewerDeleteTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let backend = MockPhotoLibraryBackend(count: 6)
        let cache = BackgroundPhotoCache(directoryURL: tempDir)
        let resolver = LocationResolver(cache: cache)
        let controller = PhotoReviewController(backend: backend, cache: cache, locationResolver: resolver)

        await controller.bootIfNeeded()
        let firstID = controller.currentSwipePhoto!.id
        let secondID = controller.nextSwipePhoto!.id

        // Direct delete succeeds without extra in-app confirmation
        await controller.deleteCurrentSwipePhoto()
        XCTAssertEqual(backend.deletedBatches, [[firstID]])
        XCTAssertEqual(controller.deletedSessionCount, 1)
        XCTAssertEqual(controller.totalLibraryCount, 5)
        XCTAssertEqual(controller.currentSwipePhoto?.id, secondID)
        XCTAssertFalse(controller.galleryPhotos.contains(where: { $0.id == firstID }))

        // Simulate user declining iOS TCC delete prompt: item must roll back cleanly
        backend.shouldAllowDelete = false
        await controller.deleteCurrentSwipePhoto()
        XCTAssertEqual(controller.currentSwipePhoto?.id, secondID)
        XCTAssertEqual(controller.totalLibraryCount, 5)
        XCTAssertEqual(controller.deletedSessionCount, 1)
    }

    @MainActor
    func testGalleryMultiSelectBatchDeleteAndZoomDelete() async {
        let tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("PhotoReviewerGalleryTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let backend = MockPhotoLibraryBackend(count: 10)
        let cache = BackgroundPhotoCache(directoryURL: tempDir)
        let resolver = LocationResolver(cache: cache)
        let controller = PhotoReviewController(backend: backend, cache: cache, locationResolver: resolver)

        await controller.bootIfNeeded()
        XCTAssertEqual(controller.galleryPhotos.count, 10)

        // Multi-select 3 photos and delete in a single batch
        controller.isSelecting = true
        let batch = Array(controller.galleryPhotos.prefix(3))
        for item in batch {
            controller.toggleGallerySelection(for: item)
        }
        XCTAssertEqual(controller.selectedIDs.count, 3)

        await controller.deleteSelectedGalleryPhotos()
        XCTAssertEqual(backend.deletedBatches.count, 1)
        XCTAssertEqual(Set(backend.deletedBatches[0]), Set(batch.map(\.id)))
        XCTAssertFalse(controller.isSelecting)
        XCTAssertTrue(controller.selectedIDs.isEmpty)
        XCTAssertEqual(controller.galleryPhotos.count, 7)

        // Tap first remaining photo to zoom in, then hit Delete in zoomed mode -> advances automatically
        let zoomTarget = controller.galleryPhotos[0]
        let expectedNextAfterZoomDelete = controller.galleryPhotos[1]
        controller.openZoom(for: zoomTarget)
        XCTAssertEqual(controller.zoomedPhoto?.id, zoomTarget.id)

        await controller.deleteZoomedPhoto()
        XCTAssertEqual(controller.zoomedPhoto?.id, expectedNextAfterZoomDelete.id)
        XCTAssertEqual(controller.galleryPhotos.count, 6)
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
}

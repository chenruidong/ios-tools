import CoreLocation
import CryptoKit
import Foundation
import UIKit

struct PersistedWarmDeck: Codable, Equatable, Sendable {
    var version: Int = 3
    var savedAt: Date
    var filter: PhotoLibraryFilter
    var swipeItems: [PhotoItem]
    var galleryItems: [PhotoItem]
    var reviewedIDs: [String]
    var pendingDeleteItems: [PhotoItem]

    init(
        version: Int = 3,
        savedAt: Date,
        filter: PhotoLibraryFilter = .allPhotos,
        swipeItems: [PhotoItem],
        galleryItems: [PhotoItem],
        reviewedIDs: [String],
        pendingDeleteItems: [PhotoItem] = []
    ) {
        self.version = version
        self.savedAt = savedAt
        self.filter = filter
        self.swipeItems = swipeItems
        self.galleryItems = galleryItems
        self.reviewedIDs = reviewedIDs
        self.pendingDeleteItems = pendingDeleteItems
    }

    enum CodingKeys: String, CodingKey {
        case version
        case savedAt
        case filter
        case swipeItems
        case galleryItems
        case reviewedIDs
        case pendingDeleteItems
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        self.savedAt = try container.decode(Date.self, forKey: .savedAt)
        self.filter = try container.decodeIfPresent(PhotoLibraryFilter.self, forKey: .filter) ?? .allPhotos
        self.swipeItems = try container.decode([PhotoItem].self, forKey: .swipeItems)
        self.galleryItems = try container.decode([PhotoItem].self, forKey: .galleryItems)
        self.reviewedIDs = try container.decode([String].self, forKey: .reviewedIDs)
        self.pendingDeleteItems = try container.decodeIfPresent([PhotoItem].self, forKey: .pendingDeleteItems) ?? []
    }
}

enum CachedImageTier: String, Sendable {
    case thumbnail = "thumb"
    case preview = "preview"
}

/// Three-tier warm cache (NSCache in RAM + persistent disk warm deck + background JPEG pre-renderer)
/// so reopening Photo Reviewer displays crisp random photos immediately with zero loading spinner.
final class BackgroundPhotoCache: @unchecked Sendable {
    static let maxPersistedReviewedIDs = 2_400
    static let maxWarmDiskPreviews = 18
    static let maxWarmDiskThumbnails = 84

    private let rootURL: URL
    private let imagesURL: URL
    private let manifestURL: URL
    private let placesURL: URL

    private let thumbnailMemoryCache = NSCache<NSString, UIImage>()
    private let previewMemoryCache = NSCache<NSString, UIImage>()
    private let ioQueue = DispatchQueue(label: "local.photoreviewer.warmcache.io", qos: .utility)
    private let fileManager = FileManager.default
    private var memoryWarningObserver: NSObjectProtocol?

    init(directoryURL: URL? = nil) {
        if let directoryURL {
            self.rootURL = directoryURL
        } else {
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            self.rootURL = caches.appendingPathComponent("PhotoReviewerWarmDeck", isDirectory: true)
        }
        self.imagesURL = rootURL.appendingPathComponent("images", isDirectory: true)
        self.manifestURL = rootURL.appendingPathComponent("deck.json")
        self.placesURL = rootURL.appendingPathComponent("places.json")

        try? fileManager.createDirectory(at: imagesURL, withIntermediateDirectories: true)

        thumbnailMemoryCache.countLimit = 420
        thumbnailMemoryCache.totalCostLimit = 85 * 1024 * 1024

        previewMemoryCache.countLimit = 28
        previewMemoryCache.totalCostLimit = 150 * 1024 * 1024

        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.clearMemoryCaches()
        }
    }

    deinit {
        if let observer = memoryWarningObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func clearMemoryCaches() {
        thumbnailMemoryCache.removeAllObjects()
        previewMemoryCache.removeAllObjects()
    }

    // MARK: - Memory + Disk Image Access

    func memoryImage(for id: String, tier: CachedImageTier) -> UIImage? {
        let key = id as NSString
        switch tier {
        case .thumbnail:
            return thumbnailMemoryCache.object(forKey: key)
        case .preview:
            return previewMemoryCache.object(forKey: key)
        }
    }

    /// Returns the best immediately available image in memory without blocking.
    func bestImmediateImage(for id: String, preferred: CachedImageTier) -> (image: UIImage, isFullTier: Bool)? {
        switch preferred {
        case .preview:
            if let preview = memoryImage(for: id, tier: .preview) {
                return (preview, true)
            }
            if let thumb = memoryImage(for: id, tier: .thumbnail) {
                return (thumb, false)
            }
            return nil
        case .thumbnail:
            if let thumb = memoryImage(for: id, tier: .thumbnail) {
                return (thumb, true)
            }
            if let preview = memoryImage(for: id, tier: .preview) {
                return (preview, true)
            }
            return nil
        }
    }

    func storeInMemory(_ image: UIImage, for id: String, tier: CachedImageTier) {
        let cost = Int(image.size.width * image.scale * image.size.height * image.scale * 4)
        let key = id as NSString
        switch tier {
        case .thumbnail:
            thumbnailMemoryCache.setObject(image, forKey: key, cost: max(1, cost))
        case .preview:
            previewMemoryCache.setObject(image, forKey: key, cost: max(1, cost))
        }
    }

    /// Fast synchronous disk warm-load used for the initial visible screen on cold boot.
    func loadDiskImageSync(for id: String, tier: CachedImageTier) -> UIImage? {
        if let hit = memoryImage(for: id, tier: tier) {
            return hit
        }
        let url = imageFileURL(for: id, tier: tier)
        guard let data = try? Data(contentsOf: url),
              let decoded = UIImage(data: data) else {
            return nil
        }
        let prepared = decoded.preparingForDisplay() ?? decoded
        storeInMemory(prepared, for: id, tier: tier)
        return prepared
    }

    func loadDiskImageAsync(for id: String, tier: CachedImageTier) async -> UIImage? {
        if let hit = memoryImage(for: id, tier: tier) {
            return hit
        }
        let url = imageFileURL(for: id, tier: tier)
        return await withCheckedContinuation { continuation in
            ioQueue.async { [weak self] in
                guard let data = try? Data(contentsOf: url),
                      let decoded = UIImage(data: data) else {
                    continuation.resume(returning: nil)
                    return
                }
                let prepared = decoded.preparingForDisplay() ?? decoded
                self?.storeInMemory(prepared, for: id, tier: tier)
                continuation.resume(returning: prepared)
            }
        }
    }

    func storeImage(_ image: UIImage, for id: String, tier: CachedImageTier, persistToDisk: Bool) {
        storeInMemory(image, for: id, tier: tier)
        guard persistToDisk else { return }
        let url = imageFileURL(for: id, tier: tier)
        let quality: CGFloat = (tier == .preview) ? 0.84 : 0.76
        ioQueue.async { [fileManager, imagesURL] in
            guard !fileManager.fileExists(atPath: url.path) else { return }
            try? fileManager.createDirectory(at: imagesURL, withIntermediateDirectories: true)
            guard let jpeg = image.jpegData(compressionQuality: quality) else { return }
            try? jpeg.write(to: url, options: .atomic)
        }
    }

    func removeCachedAssets(ids: [String]) {
        for id in ids {
            let key = id as NSString
            thumbnailMemoryCache.removeObject(forKey: key)
            previewMemoryCache.removeObject(forKey: key)
        }
        let urls = ids.flatMap { [imageFileURL(for: $0, tier: .thumbnail), imageFileURL(for: $0, tier: .preview)] }
        ioQueue.async { [fileManager] in
            for url in urls {
                try? fileManager.removeItem(at: url)
            }
        }
    }

    /// Prunes stale disk JPEGs that are no longer part of the active warm deck.
    func pruneDiskCache(keepingPreviewIDs: Set<String>, keepingThumbnailIDs: Set<String>) {
        var allowedFilenames = Set<String>()
        for id in keepingPreviewIDs {
            allowedFilenames.insert(imageFilename(for: id, tier: .preview))
        }
        for id in keepingThumbnailIDs {
            allowedFilenames.insert(imageFilename(for: id, tier: .thumbnail))
        }
        let dir = imagesURL
        ioQueue.async { [fileManager] in
            guard let files = try? fileManager.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
                return
            }
            for fileURL in files where !allowedFilenames.contains(fileURL.lastPathComponent) {
                try? fileManager.removeItem(at: fileURL)
            }
        }
    }

    // MARK: - Warm Deck Manifest

    func loadPersistedDeckSync() -> PersistedWarmDeck? {
        guard let data = try? Data(contentsOf: manifestURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(PersistedWarmDeck.self, from: data)
    }

    func savePersistedDeck(_ deck: PersistedWarmDeck) {
        var trimmed = deck
        if trimmed.reviewedIDs.count > Self.maxPersistedReviewedIDs {
            trimmed.reviewedIDs = Array(trimmed.reviewedIDs.suffix(Self.maxPersistedReviewedIDs))
        }
        if trimmed.swipeItems.count > 120 {
            trimmed.swipeItems = Array(trimmed.swipeItems.prefix(120))
        }
        if trimmed.galleryItems.count > 180 {
            trimmed.galleryItems = Array(trimmed.galleryItems.prefix(180))
        }
        let url = manifestURL
        let root = rootURL
        ioQueue.async { [fileManager] in
            try? fileManager.createDirectory(at: root, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            guard let data = try? encoder.encode(trimmed) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }

    /// Synchronous helper for deterministic tests.
    func savePersistedDeckSync(_ deck: PersistedWarmDeck) throws {
        try fileManager.createDirectory(at: rootURL, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(deck)
        try data.write(to: manifestURL, options: .atomic)
    }

    // MARK: - Persistent Reverse-Geocoded Places

    func loadPlacesCacheSync() -> [String: String] {
        guard let data = try? Data(contentsOf: placesURL),
              let dict = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        return dict
    }

    func savePlacesCache(_ places: [String: String]) {
        let url = placesURL
        let root = rootURL
        ioQueue.async { [fileManager] in
            try? fileManager.createDirectory(at: root, withIntermediateDirectories: true)
            guard let data = try? JSONEncoder().encode(places) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }

    // MARK: - Hashing

    func imageFilename(for id: String, tier: CachedImageTier) -> String {
        let digest = SHA256.hash(data: Data(id.utf8))
        let hex = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
        return "\(tier.rawValue)_\(hex).jpg"
    }

    func imageFileURL(for id: String, tier: CachedImageTier) -> URL {
        imagesURL.appendingPathComponent(imageFilename(for: id, tier: tier))
    }
}

/// Throttled, persistent reverse-geocoding resolver keyed by ~330m coordinate cells.
@MainActor
final class LocationResolver: ObservableObject {
    @Published private(set) var placesByGridKey: [String: String]

    private let cache: BackgroundPhotoCache
    private var pendingKeys = Set<String>()
    private var queue: [PhotoCoordinate] = []
    private var isProcessingQueue = false
    private let geocoder = CLGeocoder()

    init(cache: BackgroundPhotoCache, seededPlaces: [String: String] = [:]) {
        self.cache = cache
        var loaded = cache.loadPlacesCacheSync()
        for (key, value) in seededPlaces {
            loaded[key] = value
        }
        self.placesByGridKey = loaded
    }

    func placeName(for coordinate: PhotoCoordinate?) -> String? {
        guard let coordinate else { return nil }
        return placesByGridKey[coordinate.gridKey]
    }

    func resolveIfNeeded(_ coordinate: PhotoCoordinate?) {
        guard let coordinate else { return }
        let key = coordinate.gridKey
        guard placesByGridKey[key] == nil, !pendingKeys.contains(key) else { return }
        pendingKeys.insert(key)
        queue.append(coordinate)
        processNextIfNeeded()
    }

    func resolveBatch(_ coordinates: [PhotoCoordinate]) {
        for coordinate in coordinates.prefix(12) {
            resolveIfNeeded(coordinate)
        }
    }

    private func processNextIfNeeded() {
        guard !isProcessingQueue, !queue.isEmpty else { return }
        isProcessingQueue = true
        let next = queue.removeFirst()
        let key = next.gridKey

        Task { @MainActor in
            let location = CLLocation(latitude: next.latitude, longitude: next.longitude)
            var formatted: String?
            if let placemarks = try? await geocoder.reverseGeocodeLocation(location),
               let placemark = placemarks.first {
                formatted = Self.formatPlacemark(placemark)
            }
            if let formatted, !formatted.isEmpty {
                placesByGridKey[key] = formatted
                cache.savePlacesCache(placesByGridKey)
            }
            pendingKeys.remove(key)
            // Brief spacing keeps Apple's CLGeocoder comfortably under burst limits
            try? await Task.sleep(nanoseconds: 140_000_000)
            isProcessingQueue = false
            processNextIfNeeded()
        }
    }

    nonisolated static func formatPlacemark(_ placemark: CLPlacemark) -> String {
        let neighborhood = placemark.subLocality
        let city = placemark.locality ?? placemark.subAdministrativeArea
        let region = placemark.administrativeArea
        let country = placemark.country

        if let neighborhood, let city, neighborhood != city {
            return "\(neighborhood) · \(city)"
        }
        if let city, let region, !region.isEmpty, city != region {
            return "\(city), \(region)"
        }
        if let city, let country {
            return "\(city), \(country)"
        }
        return [placemark.name, city, region, country]
            .compactMap { $0 }
            .first ?? ""
    }
}

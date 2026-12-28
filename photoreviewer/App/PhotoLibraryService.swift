import CoreGraphics
import CoreLocation
import Foundation
import ImageIO
import Photos
import UIKit

enum PhotoImageSpec: Sendable {
    case thumbnail
    case screenPreview
    case fullResolution
}

struct LibraryPreparationResult: Equatable, Sendable {
    let unfilteredCount: Int
    let filteredCount: Int
}

protocol PhotoLibraryBackend: AnyObject {
    var onLibraryExternalChange: (@MainActor () -> Void)? { get set }

    func authorizationState() -> PhotoAuthorizationState
    func requestAuthorization() async -> PhotoAuthorizationState
    func prepareLibrary(filter: PhotoLibraryFilter) async -> LibraryPreparationResult
    func applyFilter(_ filter: PhotoLibraryFilter) async -> Int
    func fetchCatalog() async -> PhotoLibraryCatalog
    func totalPhotoCount() -> Int
    func filteredPhotoCount() -> Int
    func matchingFilteredIDs(from ids: [String]) -> Set<String>

    func items(forIDs ids: [String]) -> [PhotoItem]
    func sampleRandomItems(count: Int, excludingIDs: Set<String>) -> [PhotoItem]
    func timelineWindow(around item: PhotoItem, radius: Int) -> [PhotoItem]

    @discardableResult
    func requestImage(
        for id: String,
        spec: PhotoImageSpec,
        targetPixelSize: CGSize,
        onUpdate: @escaping @MainActor (UIImage, Bool) -> Void
    ) -> Int32?

    func cancelImageRequest(_ requestID: Int32)
    func requestLivePhoto(for id: String, targetPixelSize: CGSize) async -> PHLivePhoto?
    func fetchExifSummary(for id: String) async -> PhotoExifSummary

    func preheat(items: [PhotoItem], spec: PhotoImageSpec, targetPixelSize: CGSize)
    func deleteAssets(ids: [String]) async throws -> Bool
    func setFavorite(id: String, isFavorite: Bool) async -> Bool
}

// MARK: - Live Apple Photos Backend

final class SystemPhotoLibraryBackend: NSObject, PhotoLibraryBackend, PHPhotoLibraryChangeObserver {
    private enum FilteredAssetPool {
        case fetchResult(PHFetchResult<PHAsset>, excludedIDs: Set<String>, exactCount: Int)
        case explicitAssets([PHAsset])

        var count: Int {
            switch self {
            case let .fetchResult(_, _, exactCount):
                return exactCount
            case let .explicitAssets(assets):
                return assets.count
            }
        }
    }

    var onLibraryExternalChange: (@MainActor () -> Void)?

    private let lock = NSLock()
    private let cachingManager = PHCachingImageManager()
    private var chronologicalFetch: PHFetchResult<PHAsset>?
    private var activeFilter: PhotoLibraryFilter = .allPhotos
    private var filteredPool: FilteredAssetPool?
    private var preheatedPreviewAssets: [PHAsset] = []
    private var preheatedPreviewSize: CGSize = .zero
    private var preheatedThumbAssets: [PHAsset] = []
    private var preheatedThumbSize: CGSize = .zero
    private var isObserving = false

    override init() {
        super.init()
        cachingManager.allowsCachingHighQualityImages = true
    }

    deinit {
        if isObserving {
            PHPhotoLibrary.shared().unregisterChangeObserver(self)
        }
    }

    func authorizationState() -> PhotoAuthorizationState {
        Self.mapStatus(PHPhotoLibrary.authorizationStatus(for: .readWrite))
    }

    func requestAuthorization() async -> PhotoAuthorizationState {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        return Self.mapStatus(status)
    }

    private static func mapStatus(_ status: PHAuthorizationStatus) -> PhotoAuthorizationState {
        switch status {
        case .authorized:
            return .authorized
        case .limited:
            return .limited
        case .notDetermined:
            return .notDetermined
        case .denied, .restricted:
            return .denied
        @unknown default:
            return .denied
        }
    }

    func prepareLibrary(filter: PhotoLibraryFilter) async -> LibraryPreparationResult {
        guard authorizationState().canReadPhotos else {
            return LibraryPreparationResult(unfilteredCount: 0, filteredCount: 0)
        }
        startObservingIfNeeded()

        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let self else {
                    continuation.resume(returning: LibraryPreparationResult(unfilteredCount: 0, filteredCount: 0))
                    return
                }
                let options = PHFetchOptions()
                options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
                options.includeHiddenAssets = false
                options.includeAllBurstAssets = false
                let fetched = PHAsset.fetchAssets(with: .image, options: options)
                let pool = self.buildFilteredPool(for: filter, chronologicalFetch: fetched)

                self.lock.lock()
                self.chronologicalFetch = fetched
                self.activeFilter = filter
                self.filteredPool = pool
                let result = LibraryPreparationResult(
                    unfilteredCount: fetched.count,
                    filteredCount: pool.count
                )
                self.lock.unlock()

                continuation.resume(returning: result)
            }
        }
    }

    func applyFilter(_ filter: PhotoLibraryFilter) async -> Int {
        guard authorizationState().canReadPhotos else { return 0 }
        startObservingIfNeeded()

        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let self else {
                    continuation.resume(returning: 0)
                    return
                }
                self.lock.lock()
                let existingChrono = self.chronologicalFetch
                self.lock.unlock()

                let chrono: PHFetchResult<PHAsset>
                if let existingChrono {
                    chrono = existingChrono
                } else {
                    let options = PHFetchOptions()
                    options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
                    options.includeHiddenAssets = false
                    options.includeAllBurstAssets = false
                    chrono = PHAsset.fetchAssets(with: .image, options: options)
                }

                let pool = self.buildFilteredPool(for: filter, chronologicalFetch: chrono)

                self.lock.lock()
                self.chronologicalFetch = chrono
                self.activeFilter = filter
                self.filteredPool = pool
                let count = pool.count
                self.lock.unlock()

                continuation.resume(returning: count)
            }
        }
    }

    func fetchCatalog() async -> PhotoLibraryCatalog {
        guard authorizationState().canReadPhotos else { return PhotoLibraryCatalog() }

        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let imageOptions = Self.makeImageFetchOptions(extraPredicates: [], sorted: false)
                var albums: [PhotoAlbumDescriptor] = []
                var seenAlbumIDs = Set<String>()

                func collectAlbums(
                    subtype: PHAssetCollectionSubtype,
                    kind: PhotoAlbumKind
                ) {
                    let collections = PHAssetCollection.fetchAssetCollections(with: .album, subtype: subtype, options: nil)
                    collections.enumerateObjects { collection, _, _ in
                        guard seenAlbumIDs.insert(collection.localIdentifier).inserted else { return }
                        let title = collection.localizedTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        guard !title.isEmpty else { return }
                        let count = PHAsset.fetchAssets(in: collection, options: imageOptions).count
                        guard count > 0 else { return }
                        albums.append(
                            PhotoAlbumDescriptor(
                                id: collection.localIdentifier,
                                title: title,
                                kind: kind,
                                estimatedPhotoCount: count
                            )
                        )
                    }
                }

                collectAlbums(subtype: .albumRegular, kind: .userAlbum)
                collectAlbums(subtype: .albumSyncedAlbum, kind: .userAlbum)
                collectAlbums(subtype: .albumImported, kind: .userAlbum)
                collectAlbums(subtype: .albumCloudShared, kind: .sharedAlbum)

                albums.sort { lhs, rhs in
                    if lhs.kind != rhs.kind {
                        return lhs.kind == .userAlbum
                    }
                    return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
                }

                var tagCounts: [PhotoFilterTag: Int] = [:]
                for tag in PhotoFilterTag.allCases {
                    if let smartSubtype = tag.smartAlbumSubtype {
                        if let smartAlbum = PHAssetCollection.fetchAssetCollections(
                            with: .smartAlbum,
                            subtype: smartSubtype,
                            options: nil
                        ).firstObject {
                            tagCounts[tag] = PHAsset.fetchAssets(in: smartAlbum, options: imageOptions).count
                        } else {
                            tagCounts[tag] = 0
                        }
                    } else if let pred = Self.nativeTagPredicate(for: tag, include: true) {
                        let opts = Self.makeImageFetchOptions(extraPredicates: [pred], sorted: false)
                        tagCounts[tag] = PHAsset.fetchAssets(with: .image, options: opts).count
                    }
                }

                continuation.resume(returning: PhotoLibraryCatalog(albums: albums, tagCounts: tagCounts))
            }
        }
    }

    private func startObservingIfNeeded() {
        lock.lock()
        defer { lock.unlock() }
        guard !isObserving else { return }
        isObserving = true
        PHPhotoLibrary.shared().register(self)
    }

    func photoLibraryDidChange(_ changeInstance: PHChange) {
        var didMutate = false
        lock.lock()
        if let current = chronologicalFetch,
           let details = changeInstance.changeDetails(for: current) {
            chronologicalFetch = details.fetchResultAfterChanges
            didMutate = true
        }
        if case let .fetchResult(fetch, excludedIDs, _) = filteredPool,
           let details = changeInstance.changeDetails(for: fetch) {
            let updated = details.fetchResultAfterChanges
            if excludedIDs.isEmpty {
                filteredPool = .fetchResult(updated, excludedIDs: [], exactCount: updated.count)
            } else {
                // Keep approximate count until controller reconciles asynchronously
                let approx = max(0, updated.count - min(updated.count, excludedIDs.count))
                filteredPool = .fetchResult(updated, excludedIDs: excludedIDs, exactCount: approx)
            }
            didMutate = true
        }
        lock.unlock()

        if didMutate {
            Task { @MainActor [weak self] in
                self?.onLibraryExternalChange?()
            }
        }
    }

    func totalPhotoCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return chronologicalFetch?.count ?? 0
    }

    func filteredPhotoCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return filteredPool?.count ?? chronologicalFetch?.count ?? 0
    }

    func matchingFilteredIDs(from ids: [String]) -> Set<String> {
        guard !ids.isEmpty else { return [] }
        lock.lock()
        let filter = activeFilter
        let pool = filteredPool
        lock.unlock()

        if filter.isUnfiltered {
            let existing = Set(items(forIDs: ids).map(\.id))
            return existing
        }

        switch pool {
        case let .explicitAssets(assets):
            let allowed = Set(assets.map(\.localIdentifier))
            return Set(ids).intersection(allowed)
        case let .fetchResult(fetch, excludedIDs, _):
            let candidates = ids.filter { !excludedIDs.contains($0) }
            guard !candidates.isEmpty else { return [] }
            let fetched = Self.fetchAssetsInChunks(localIdentifiers: candidates, options: nil)
            var matched = Set<String>()
            for asset in fetched where fetch.index(of: asset) != NSNotFound {
                matched.insert(asset.localIdentifier)
            }
            return matched
        case nil:
            return []
        }
    }

    func items(forIDs ids: [String]) -> [PhotoItem] {
        guard !ids.isEmpty, authorizationState().canReadPhotos else { return [] }
        let fetchedAssets = Self.fetchAssetsInChunks(localIdentifiers: ids, options: nil)
        guard !fetchedAssets.isEmpty else { return [] }

        var byID: [String: PHAsset] = [:]
        byID.reserveCapacity(fetchedAssets.count)
        for asset in fetchedAssets {
            byID[asset.localIdentifier] = asset
        }

        return ids.compactMap { id in
            guard let asset = byID[id] else { return nil }
            let idx = resolveChronologicalIndex(for: asset, hint: nil)
            return Self.makePhotoItem(from: asset, chronologicalIndex: idx)
        }
    }

    func sampleRandomItems(count: Int, excludingIDs: Set<String>) -> [PhotoItem] {
        lock.lock()
        let pool = filteredPool ?? chronologicalFetch.map { .fetchResult($0, excludedIDs: [], exactCount: $0.count) }
        lock.unlock()

        guard let pool, count > 0 else { return [] }

        switch pool {
        case let .fetchResult(fetch, poolExcludedIDs, _):
            let total = fetch.count
            guard total > 0 else { return [] }
            let combinedExcluded = poolExcludedIDs.isEmpty ? excludingIDs : excludingIDs.union(poolExcludedIDs)

            // Use fast rejection sampling on PHFetchResult indices so we only fault the chosen assets
            var rng = SystemRandomNumberGenerator()
            var pickedIndices = Set<Int>()
            var results: [PhotoItem] = []
            results.reserveCapacity(min(count, total))

            let maxFastAttempts = max(count * 10, 96)
            var attempts = 0
            while results.count < count && attempts < maxFastAttempts && pickedIndices.count < total {
                attempts += 1
                let idx = Int.random(in: 0..<total, using: &rng)
                guard pickedIndices.insert(idx).inserted else { continue }
                let asset = fetch.object(at: idx)
                if !combinedExcluded.contains(asset.localIdentifier) {
                    let chronoIdx = resolveChronologicalIndex(for: asset, hint: nil)
                    results.append(Self.makePhotoItem(from: asset, chronologicalIndex: chronoIdx))
                }
            }

            // Fallback linear scan when pool is small or nearly every photo is in combinedExcluded
            if results.count < count && total <= 5_000 {
                var remainingIndices: [Int] = []
                for idx in 0..<total where !pickedIndices.contains(idx) {
                    let asset = fetch.object(at: idx)
                    if !combinedExcluded.contains(asset.localIdentifier) {
                        remainingIndices.append(idx)
                    }
                }
                remainingIndices.shuffle(using: &rng)
                for idx in remainingIndices.prefix(count - results.count) {
                    let asset = fetch.object(at: idx)
                    let chronoIdx = resolveChronologicalIndex(for: asset, hint: nil)
                    results.append(Self.makePhotoItem(from: asset, chronologicalIndex: chronoIdx))
                }
            }

            return results

        case let .explicitAssets(assets):
            let total = assets.count
            guard total > 0 else { return [] }
            var rng = SystemRandomNumberGenerator()
            var pickedIndices = Set<Int>()
            var results: [PhotoItem] = []
            results.reserveCapacity(min(count, total))

            let maxFastAttempts = max(count * 10, 96)
            var attempts = 0
            while results.count < count && attempts < maxFastAttempts && pickedIndices.count < total {
                attempts += 1
                let idx = Int.random(in: 0..<total, using: &rng)
                guard pickedIndices.insert(idx).inserted else { continue }
                let asset = assets[idx]
                if !excludingIDs.contains(asset.localIdentifier) {
                    let chronoIdx = resolveChronologicalIndex(for: asset, hint: nil)
                    results.append(Self.makePhotoItem(from: asset, chronologicalIndex: chronoIdx))
                }
            }

            if results.count < count {
                var remaining: [PHAsset] = []
                for idx in 0..<total where !pickedIndices.contains(idx) {
                    let asset = assets[idx]
                    if !excludingIDs.contains(asset.localIdentifier) {
                        remaining.append(asset)
                    }
                }
                remaining.shuffle(using: &rng)
                for asset in remaining.prefix(count - results.count) {
                    let chronoIdx = resolveChronologicalIndex(for: asset, hint: nil)
                    results.append(Self.makePhotoItem(from: asset, chronologicalIndex: chronoIdx))
                }
            }

            return results
        }
    }

    // MARK: - Filter Evaluation Engine

    private func buildFilteredPool(
        for filter: PhotoLibraryFilter,
        chronologicalFetch: PHFetchResult<PHAsset>
    ) -> FilteredAssetPool {
        if filter.isUnfiltered {
            return .fetchResult(chronologicalFetch, excludedIDs: [], exactCount: chronologicalFetch.count)
        }

        let nativeIncTags = filter.includedTags.filter(\.supportsNativeFetchPredicate)
        let nativeExcTags = filter.excludedTags.filter(\.supportsNativeFetchPredicate)
        let smartIncTags = filter.includedTags.filter(\.requiresSmartAlbumLookup)
        let smartExcTags = filter.excludedTags.filter(\.requiresSmartAlbumLookup)
        let needsGeoInc = filter.includedTags.contains(.geotagged)
        let needsGeoExc = filter.excludedTags.contains(.geotagged)
        let incAlbums = filter.includedAlbumIDs
        let excAlbums = filter.excludedAlbumIDs

        let nativeExcPreds = nativeExcTags.compactMap { Self.nativeTagPredicate(for: $0, include: false) }

        // Path 2: Pure SQLite-native predicates (Screenshots Only, No Screenshots, Favorites, Live Photos, etc.)
        if smartIncTags.isEmpty && smartExcTags.isEmpty && incAlbums.isEmpty && excAlbums.isEmpty && !needsGeoInc && !needsGeoExc {
            var predicates = nativeExcPreds
            if !nativeIncTags.isEmpty {
                let incPreds = nativeIncTags.compactMap { Self.nativeTagPredicate(for: $0, include: true) }
                let compoundType: NSCompoundPredicate.LogicalType = (filter.includeMatchMode == .all) ? .and : .or
                predicates.append(NSCompoundPredicate(type: compoundType, subpredicates: incPreds))
            }
            let opts = Self.makeImageFetchOptions(extraPredicates: predicates, sorted: false)
            let fetched = PHAsset.fetchAssets(with: .image, options: opts)
            return .fetchResult(fetched, excludedIDs: [], exactCount: fetched.count)
        }

        // Gather excluded asset IDs from excluded albums and smart-album-backed excluded tags
        var excludedIDs = Set<String>()
        if !excAlbums.isEmpty {
            for set in Self.fetchAssetIDs(forAlbumIDs: excAlbums).values {
                excludedIDs.formUnion(set)
            }
        }
        for tag in smartExcTags {
            excludedIDs.formUnion(Self.fetchAssetIDs(forSmartTag: tag))
        }

        // Path 3: Pure exclusions without geotagged exclusion -> O(K) exact count without full scan
        if filter.includeRuleCount == 0 && !needsGeoExc {
            let baseFetch: PHFetchResult<PHAsset>
            if nativeExcPreds.isEmpty {
                baseFetch = chronologicalFetch
            } else {
                let opts = Self.makeImageFetchOptions(extraPredicates: nativeExcPreds, sorted: false)
                baseFetch = PHAsset.fetchAssets(with: .image, options: opts)
            }
            if excludedIDs.isEmpty {
                return .fetchResult(baseFetch, excludedIDs: [], exactCount: baseFetch.count)
            }
            let overlapOptions = Self.makeImageFetchOptions(extraPredicates: nativeExcPreds, sorted: false, includeMediaTypePredicate: true)
            let overlapCount = Self.fetchAssetsInChunks(localIdentifiers: Array(excludedIDs), options: overlapOptions).count
            let exactCount = max(0, baseFetch.count - overlapCount)
            return .fetchResult(baseFetch, excludedIDs: excludedIDs, exactCount: exactCount)
        }

        // Path 4A: Pure exclusions including "Exclude With Location"
        if filter.includeRuleCount == 0 {
            let opts = Self.makeImageFetchOptions(extraPredicates: nativeExcPreds, sorted: false)
            let baseFetch = nativeExcPreds.isEmpty ? chronologicalFetch : PHAsset.fetchAssets(with: .image, options: opts)
            var matches: [PHAsset] = []
            baseFetch.enumerateObjects { asset, _, _ in
                guard !excludedIDs.contains(asset.localIdentifier) else { return }
                if !needsGeoExc || asset.location == nil {
                    matches.append(asset)
                }
            }
            return .explicitAssets(matches)
        }

        // Path 4B: Match ALL included criteria (intersection)
        if filter.includeMatchMode == .all {
            let nativeIncPreds = nativeIncTags.compactMap { Self.nativeTagPredicate(for: $0, include: true) }
            var requiredIDSets: [Set<String>] = []
            if !incAlbums.isEmpty {
                let albumMap = Self.fetchAssetIDs(forAlbumIDs: incAlbums)
                for albumID in incAlbums {
                    requiredIDSets.append(albumMap[albumID] ?? [])
                }
            }
            for tag in smartIncTags {
                requiredIDSets.append(Self.fetchAssetIDs(forSmartTag: tag))
            }

            if !requiredIDSets.isEmpty {
                requiredIDSets.sort { $0.count < $1.count }
                var candidateIDs = requiredIDSets[0]
                for nextSet in requiredIDSets.dropFirst() {
                    candidateIDs.formIntersection(nextSet)
                    if candidateIDs.isEmpty { break }
                }
                candidateIDs.subtract(excludedIDs)
                guard !candidateIDs.isEmpty else { return .explicitAssets([]) }

                let opts = Self.makeImageFetchOptions(
                    extraPredicates: nativeExcPreds + nativeIncPreds,
                    sorted: false,
                    includeMediaTypePredicate: true
                )
                let fetched = Self.fetchAssetsInChunks(localIdentifiers: Array(candidateIDs), options: opts)
                let filtered = fetched.filter { asset in
                    if needsGeoInc && asset.location == nil { return false }
                    if needsGeoExc && asset.location != nil { return false }
                    return true
                }
                return .explicitAssets(filtered)
            } else {
                // Only native tags + geotagged included
                let opts = Self.makeImageFetchOptions(extraPredicates: nativeExcPreds + nativeIncPreds, sorted: false)
                let fetched = PHAsset.fetchAssets(with: .image, options: opts)
                var matches: [PHAsset] = []
                fetched.enumerateObjects { asset, _, _ in
                    guard !excludedIDs.contains(asset.localIdentifier) else { return }
                    if needsGeoInc && asset.location == nil { return }
                    if needsGeoExc && asset.location != nil { return }
                    matches.append(asset)
                }
                return .explicitAssets(matches)
            }
        }

        // Path 4C: Match ANY included criteria (union)
        var seenIDs = Set<String>()
        var matches: [PHAsset] = []

        func appendIfValid(_ asset: PHAsset) {
            let id = asset.localIdentifier
            guard !excludedIDs.contains(id) else { return }
            if needsGeoExc && asset.location != nil { return }
            if seenIDs.insert(id).inserted {
                matches.append(asset)
            }
        }

        var collectionIncludedIDs = Set<String>()
        if !incAlbums.isEmpty {
            for set in Self.fetchAssetIDs(forAlbumIDs: incAlbums).values {
                collectionIncludedIDs.formUnion(set)
            }
        }
        for tag in smartIncTags {
            collectionIncludedIDs.formUnion(Self.fetchAssetIDs(forSmartTag: tag))
        }
        collectionIncludedIDs.subtract(excludedIDs)

        if !collectionIncludedIDs.isEmpty {
            let opts = Self.makeImageFetchOptions(
                extraPredicates: nativeExcPreds,
                sorted: false,
                includeMediaTypePredicate: true
            )
            let fetched = Self.fetchAssetsInChunks(localIdentifiers: Array(collectionIncludedIDs), options: opts)
            for asset in fetched {
                appendIfValid(asset)
            }
        }

        if !nativeIncTags.isEmpty {
            let incPreds = nativeIncTags.compactMap { Self.nativeTagPredicate(for: $0, include: true) }
            let orPred = NSCompoundPredicate(orPredicateWithSubpredicates: incPreds)
            let opts = Self.makeImageFetchOptions(extraPredicates: nativeExcPreds + [orPred], sorted: false)
            let fetched = PHAsset.fetchAssets(with: .image, options: opts)
            fetched.enumerateObjects { asset, _, _ in
                appendIfValid(asset)
            }
        }

        if needsGeoInc {
            let opts = Self.makeImageFetchOptions(extraPredicates: nativeExcPreds, sorted: false)
            let fetched = nativeExcPreds.isEmpty ? chronologicalFetch : PHAsset.fetchAssets(with: .image, options: opts)
            fetched.enumerateObjects { asset, _, _ in
                guard asset.location != nil else { return }
                appendIfValid(asset)
            }
        }

        return .explicitAssets(matches)
    }

    private static func nativeTagPredicate(for tag: PhotoFilterTag, include: Bool) -> NSPredicate? {
        if tag == .favorite {
            return NSPredicate(format: include ? "favorite == YES" : "favorite == NO")
        }
        if let subtype = tag.mediaSubtype {
            return NSPredicate(
                format: include ? "(mediaSubtypes & %d) != 0" : "(mediaSubtypes & %d) == 0",
                subtype.rawValue
            )
        }
        return nil
    }

    private static func makeImageFetchOptions(
        extraPredicates: [NSPredicate],
        sorted: Bool,
        includeMediaTypePredicate: Bool = false
    ) -> PHFetchOptions {
        let options = PHFetchOptions()
        options.includeHiddenAssets = false
        options.includeAllBurstAssets = false
        if sorted {
            options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        }
        var predicates: [NSPredicate] = []
        if includeMediaTypePredicate {
            predicates.append(NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue))
        }
        predicates.append(contentsOf: extraPredicates)
        if predicates.count == 1 {
            options.predicate = predicates[0]
        } else if predicates.count > 1 {
            options.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
        }
        return options
    }

    private static func fetchAssetIDs(forAlbumIDs albumIDs: Set<String>) -> [String: Set<String>] {
        guard !albumIDs.isEmpty else { return [:] }
        let imageOptions = makeImageFetchOptions(extraPredicates: [], sorted: false, includeMediaTypePredicate: true)
        let collections = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: Array(albumIDs), options: nil)
        var result: [String: Set<String>] = [:]
        collections.enumerateObjects { collection, _, _ in
            let fetched = PHAsset.fetchAssets(in: collection, options: imageOptions)
            var ids = Set<String>(minimumCapacity: fetched.count)
            fetched.enumerateObjects { asset, _, _ in
                ids.insert(asset.localIdentifier)
            }
            result[collection.localIdentifier] = ids
        }
        return result
    }

    private static func fetchAssetIDs(forSmartTag tag: PhotoFilterTag) -> Set<String> {
        guard let subtype = tag.smartAlbumSubtype,
              let smartAlbum = PHAssetCollection.fetchAssetCollections(
                  with: .smartAlbum,
                  subtype: subtype,
                  options: nil
              ).firstObject else {
            return []
        }
        let imageOptions = makeImageFetchOptions(extraPredicates: [], sorted: false, includeMediaTypePredicate: true)
        let fetched = PHAsset.fetchAssets(in: smartAlbum, options: imageOptions)
        var ids = Set<String>(minimumCapacity: fetched.count)
        fetched.enumerateObjects { asset, _, _ in
            ids.insert(asset.localIdentifier)
        }
        return ids
    }

    private static func fetchAssetsInChunks(localIdentifiers ids: [String], options: PHFetchOptions?) -> [PHAsset] {
        guard !ids.isEmpty else { return [] }
        let chunkSize = 4_000
        if ids.count <= chunkSize {
            let fetched = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: options)
            var out: [PHAsset] = []
            out.reserveCapacity(fetched.count)
            fetched.enumerateObjects { asset, _, _ in
                out.append(asset)
            }
            return out
        }
        var out: [PHAsset] = []
        out.reserveCapacity(ids.count)
        var start = 0
        while start < ids.count {
            let end = min(ids.count, start + chunkSize)
            let slice = Array(ids[start..<end])
            let fetched = PHAsset.fetchAssets(withLocalIdentifiers: slice, options: options)
            fetched.enumerateObjects { asset, _, _ in
                out.append(asset)
            }
            start = end
        }
        return out
    }

    func timelineWindow(around item: PhotoItem, radius: Int) -> [PhotoItem] {
        lock.lock()
        let fetch = chronologicalFetch
        lock.unlock()

        guard let fetch, fetch.count > 0 else { return [item] }

        var anchorIndex: Int?
        if let hint = item.chronologicalIndex,
           hint >= 0,
           hint < fetch.count,
           fetch.object(at: hint).localIdentifier == item.id {
            anchorIndex = hint
        } else if let asset = fetchAsset(for: item.id) {
            anchorIndex = resolveChronologicalIndex(for: asset, hint: item.chronologicalIndex)
        }

        guard let resolvedIndex = anchorIndex else { return [item] }
        let range = TimelineNeighborhood.windowRange(
            around: resolvedIndex,
            totalCount: fetch.count,
            radius: radius
        )
        var neighbors: [PhotoItem] = []
        neighbors.reserveCapacity(range.count)
        for idx in range {
            let asset = fetch.object(at: idx)
            neighbors.append(Self.makePhotoItem(from: asset, chronologicalIndex: idx))
        }
        return neighbors
    }

    private func resolveChronologicalIndex(for asset: PHAsset, hint: Int?) -> Int? {
        lock.lock()
        let fetch = chronologicalFetch
        lock.unlock()

        guard let fetch, fetch.count > 0 else { return nil }
        let total = fetch.count

        if let hint, hint >= 0, hint < total, fetch.object(at: hint).localIdentifier == asset.localIdentifier {
            return hint
        }

        // Binary search by creationDate for O(log N) lookup on 100k+ photo libraries
        if let targetDate = asset.creationDate {
            var low = 0
            var high = total - 1
            while low <= high {
                let mid = (low + high) / 2
                let midAsset = fetch.object(at: mid)
                if midAsset.localIdentifier == asset.localIdentifier {
                    return mid
                }
                if let midDate = midAsset.creationDate {
                    if midDate < targetDate {
                        low = mid + 1
                    } else {
                        high = mid - 1
                    }
                } else {
                    break
                }
            }
            let scanLower = max(0, low - 24)
            let scanUpper = min(total - 1, low + 24)
            if scanLower <= scanUpper {
                for idx in scanLower...scanUpper where fetch.object(at: idx).localIdentifier == asset.localIdentifier {
                    return idx
                }
            }
        }

        let direct = fetch.index(of: asset)
        return direct == NSNotFound ? nil : direct
    }

    @discardableResult
    func requestImage(
        for id: String,
        spec: PhotoImageSpec,
        targetPixelSize: CGSize,
        onUpdate: @escaping @MainActor (UIImage, Bool) -> Void
    ) -> Int32? {
        guard let asset = fetchAsset(for: id) else { return nil }

        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        switch spec {
        case .thumbnail:
            options.deliveryMode = .opportunistic
            options.resizeMode = .fast
        case .screenPreview:
            options.deliveryMode = .opportunistic
            options.resizeMode = .exact
        case .fullResolution:
            options.deliveryMode = .highQualityFormat
            options.resizeMode = .none
        }

        let size: CGSize
        if spec == .fullResolution {
            size = PHImageManagerMaximumSize
        } else {
            size = CGSize(
                width: max(120, targetPixelSize.width),
                height: max(120, targetPixelSize.height)
            )
        }

        let contentMode: PHImageContentMode = (spec == .thumbnail) ? .aspectFill : .aspectFit

        let requestID = cachingManager.requestImage(
            for: asset,
            targetSize: size,
            contentMode: contentMode,
            options: options
        ) { image, info in
            guard let image else { return }
            let cancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
            guard !cancelled else { return }
            let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    onUpdate(image, !isDegraded)
                }
            } else {
                Task { @MainActor in
                    onUpdate(image, !isDegraded)
                }
            }
        }
        return requestID
    }

    func cancelImageRequest(_ requestID: Int32) {
        cachingManager.cancelImageRequest(requestID)
    }

    func requestLivePhoto(for id: String, targetPixelSize: CGSize) async -> PHLivePhoto? {
        guard let asset = fetchAsset(for: id),
              asset.mediaSubtypes.contains(.photoLive) else {
            return nil
        }

        return await withCheckedContinuation { continuation in
            let options = PHLivePhotoRequestOptions()
            options.deliveryMode = .highQualityFormat
            options.isNetworkAccessAllowed = true

            var didResume = false
            let lock = NSLock()
            cachingManager.requestLivePhoto(
                for: asset,
                targetSize: targetPixelSize,
                contentMode: .aspectFit,
                options: options
            ) { livePhoto, info in
                let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                let cancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
                let hasError = info?[PHImageErrorKey] != nil
                guard !degraded || cancelled || hasError else { return }

                lock.lock()
                let shouldResume = !didResume
                didResume = true
                lock.unlock()

                if shouldResume {
                    continuation.resume(returning: livePhoto)
                }
            }
        }
    }

    func fetchExifSummary(for id: String) async -> PhotoExifSummary {
        guard let asset = fetchAsset(for: id) else { return PhotoExifSummary() }

        let resources = PHAssetResource.assetResources(for: asset)
        let primaryResource = resources.first(where: { $0.type == .photo || $0.type == .fullSizePhoto }) ?? resources.first
        let filename = primaryResource?.originalFilename
        let fileSize = (primaryResource?.value(forKey: "fileSize") as? Int64)
        let uti = primaryResource?.uniformTypeIdentifier
        let formatLabel = uti?.components(separatedBy: ".").last?.uppercased()

        return await withCheckedContinuation { continuation in
            let options = PHImageRequestOptions()
            options.isNetworkAccessAllowed = true
            options.deliveryMode = .highQualityFormat
            options.version = .current

            cachingManager.requestImageDataAndOrientation(for: asset, options: options) { data, dataUTI, _, _ in
                var summary = PhotoExifSummary(
                    filename: filename,
                    fileSizeBytes: fileSize ?? (data.map { Int64($0.count) }),
                    formatLabel: formatLabel ?? dataUTI?.components(separatedBy: ".").last?.uppercased()
                )
                if let data,
                   let source = CGImageSourceCreateWithData(data as CFData, nil),
                   let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
                    if let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                        summary.cameraModel = tiff[kCGImagePropertyTIFFModel] as? String
                    }
                    if let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] {
                        summary.lensModel = exif[kCGImagePropertyExifLensModel] as? String
                        summary.focalLengthMM = (exif[kCGImagePropertyExifFocalLenIn35mmFilm] as? Double)
                            ?? (exif[kCGImagePropertyExifFocalLength] as? Double)
                        summary.aperture = exif[kCGImagePropertyExifFNumber] as? Double
                        if let exposure = exif[kCGImagePropertyExifExposureTime] as? Double, exposure > 0 {
                            if exposure >= 1.0 {
                                summary.shutterSpeed = String(format: "%.1fs", exposure)
                            } else {
                                summary.shutterSpeed = "1/\(max(1, Int((1.0 / exposure).rounded())))s"
                            }
                        }
                        if let isos = exif[kCGImagePropertyExifISOSpeedRatings] as? [Int], let first = isos.first {
                            summary.iso = first
                        }
                    }
                }
                continuation.resume(returning: summary)
            }
        }
    }

    func preheat(items: [PhotoItem], spec: PhotoImageSpec, targetPixelSize: CGSize) {
        let ids = items.map(\.id)
        guard !ids.isEmpty, authorizationState().canReadPhotos else { return }
        let size = CGSize(width: max(120, targetPixelSize.width), height: max(120, targetPixelSize.height))

        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            let fetched = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
            var newAssets: [PHAsset] = []
            newAssets.reserveCapacity(fetched.count)
            fetched.enumerateObjects { asset, _, _ in
                newAssets.append(asset)
            }

            let options = PHImageRequestOptions()
            options.isNetworkAccessAllowed = true
            let contentMode: PHImageContentMode

            switch spec {
            case .thumbnail:
                options.deliveryMode = .opportunistic
                options.resizeMode = .fast
                contentMode = .aspectFill

                self.lock.lock()
                let previous = self.preheatedThumbAssets
                let previousSize = self.preheatedThumbSize
                self.preheatedThumbAssets = newAssets
                self.preheatedThumbSize = size
                self.lock.unlock()

                if !previous.isEmpty && previousSize != .zero {
                    self.cachingManager.stopCachingImages(
                        for: previous,
                        targetSize: previousSize,
                        contentMode: .aspectFill,
                        options: options
                    )
                }
                if !newAssets.isEmpty {
                    self.cachingManager.startCachingImages(
                        for: newAssets,
                        targetSize: size,
                        contentMode: contentMode,
                        options: options
                    )
                }

            case .screenPreview, .fullResolution:
                options.deliveryMode = .highQualityFormat
                options.resizeMode = .exact
                contentMode = .aspectFit

                self.lock.lock()
                let previous = self.preheatedPreviewAssets
                let previousSize = self.preheatedPreviewSize
                self.preheatedPreviewAssets = newAssets
                self.preheatedPreviewSize = size
                self.lock.unlock()

                if !previous.isEmpty && previousSize != .zero {
                    self.cachingManager.stopCachingImages(
                        for: previous,
                        targetSize: previousSize,
                        contentMode: .aspectFit,
                        options: options
                    )
                }
                if !newAssets.isEmpty {
                    self.cachingManager.startCachingImages(
                        for: newAssets,
                        targetSize: size,
                        contentMode: contentMode,
                        options: options
                    )
                }
            }
        }
    }

    /// Moves assets directly to Apple Photos' Recently Deleted album with zero extra in-app confirmation.
    func deleteAssets(ids: [String]) async throws -> Bool {
        guard !ids.isEmpty else { return true }
        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        guard fetched.count > 0 else { return true }

        return try await withCheckedThrowingContinuation { continuation in
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.deleteAssets(fetched)
            }) { success, error in
                if let error {
                    // User declining the system TCC prompt reports an error; return false cleanly for rollback
                    let nsError = error as NSError
                    if nsError.domain == PHPhotosErrorDomain {
                        continuation.resume(returning: false)
                    } else {
                        continuation.resume(throwing: error)
                    }
                    return
                }
                continuation.resume(returning: success)
            }
        }
    }

    func setFavorite(id: String, isFavorite: Bool) async -> Bool {
        guard let asset = fetchAsset(for: id) else { return false }
        return await withCheckedContinuation { continuation in
            PHPhotoLibrary.shared().performChanges({
                let request = PHAssetChangeRequest(for: asset)
                request.isFavorite = isFavorite
            }) { success, _ in
                continuation.resume(returning: success)
            }
        }
    }

    private func fetchAsset(for id: String) -> PHAsset? {
        PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject
    }

    private static func makePhotoItem(from asset: PHAsset, chronologicalIndex: Int?) -> PhotoItem {
        var badges: PhotoMediaBadges = []
        if asset.mediaSubtypes.contains(.photoLive) { badges.insert(.livePhoto) }
        if asset.mediaSubtypes.contains(.photoHDR) { badges.insert(.hdr) }
        if asset.mediaSubtypes.contains(.photoScreenshot) { badges.insert(.screenshot) }
        if asset.mediaSubtypes.contains(.photoPanorama) { badges.insert(.panorama) }
        if asset.mediaSubtypes.contains(.photoDepthEffect) { badges.insert(.depthEffect) }
        if asset.isFavorite { badges.insert(.favorite) }

        let coord: PhotoCoordinate?
        if let location = asset.location, CLLocationCoordinate2DIsValid(location.coordinate) {
            coord = PhotoCoordinate(
                latitude: location.coordinate.latitude,
                longitude: location.coordinate.longitude
            )
        } else {
            coord = nil
        }

        return PhotoItem(
            id: asset.localIdentifier,
            creationDate: asset.creationDate,
            pixelWidth: asset.pixelWidth,
            pixelHeight: asset.pixelHeight,
            coordinate: coord,
            badges: badges,
            chronologicalIndex: chronologicalIndex
        )
    }
}

// MARK: - Deterministic Demo Backend (Visual Verification & Simulator Preview)

final class DemoPhotoLibraryBackend: PhotoLibraryBackend {
    struct SceneSpec {
        let id: String
        let title: String
        let dateOffsetSeconds: TimeInterval
        let width: Int
        let height: Int
        let coordinate: PhotoCoordinate?
        let placeLabel: String?
        let badges: PhotoMediaBadges
        let extraTags: Set<PhotoFilterTag>
        let albumIDs: Set<String>
        let palette: [(CGFloat, CGFloat, CGFloat)]
        let motif: Motif
        let exif: PhotoExifSummary

        var filterTags: Set<PhotoFilterTag> {
            var tags = extraTags
            if badges.contains(.screenshot) { tags.insert(.screenshot) }
            if badges.contains(.favorite) { tags.insert(.favorite) }
            if badges.contains(.livePhoto) { tags.insert(.livePhoto) }
            if badges.contains(.depthEffect) { tags.insert(.portrait) }
            if badges.contains(.panorama) { tags.insert(.panorama) }
            if badges.contains(.hdr) { tags.insert(.hdr) }
            if coordinate != nil { tags.insert(.geotagged) }
            return tags
        }

        enum Motif {
            case mountains
            case riverSunset
            case coffeeBurst(shift: CGFloat, softFocus: Bool)
            case receiptScreenshot
            case coastalPanorama
            case forestPath
            case nightCity
            case courtyardArch
        }
    }

    var onLibraryExternalChange: (@MainActor () -> Void)?
    private var authState: PhotoAuthorizationState
    private var scenes: [SceneSpec]
    private var activeFilter: PhotoLibraryFilter = .allPhotos
    private var renderedCache: [String: UIImage] = [:]

    private static let demoAlbumMetadata: [(id: String, title: String, kind: PhotoAlbumKind)] = [
        ("demo-album-travel", "Travel Highlights", .userAlbum),
        ("demo-album-cambridge", "Boston & Cambridge", .userAlbum),
        ("demo-album-receipts", "Receipts & Notes", .userAlbum),
        ("demo-album-shared-trips", "Weekend Trips", .sharedAlbum),
    ]

    static var seededPlaces: [String: String] {
        var dict: [String: String] = [:]
        for scene in defaultScenes() {
            if let coord = scene.coordinate, let place = scene.placeLabel {
                dict[coord.gridKey] = place
            }
        }
        return dict
    }

    init(
        authorizationState: PhotoAuthorizationState = .authorized,
        isEmpty: Bool = false
    ) {
        self.authState = authorizationState
        self.scenes = isEmpty ? [] : Self.defaultScenes()
    }

    func authorizationState() -> PhotoAuthorizationState { authState }

    func requestAuthorization() async -> PhotoAuthorizationState {
        if authState == .notDetermined {
            authState = .authorized
        }
        return authState
    }

    func prepareLibrary(filter: PhotoLibraryFilter) async -> LibraryPreparationResult {
        activeFilter = filter
        return LibraryPreparationResult(
            unfilteredCount: scenes.count,
            filteredCount: filteredScenes().count
        )
    }

    func applyFilter(_ filter: PhotoLibraryFilter) async -> Int {
        activeFilter = filter
        return filteredScenes().count
    }

    func fetchCatalog() async -> PhotoLibraryCatalog {
        let albums: [PhotoAlbumDescriptor] = Self.demoAlbumMetadata.compactMap { entry in
            let count = scenes.filter { $0.albumIDs.contains(entry.id) }.count
            guard count > 0 else { return nil }
            return PhotoAlbumDescriptor(
                id: entry.id,
                title: entry.title,
                kind: entry.kind,
                estimatedPhotoCount: count
            )
        }
        var tagCounts: [PhotoFilterTag: Int] = [:]
        for tag in PhotoFilterTag.allCases {
            tagCounts[tag] = scenes.filter { $0.filterTags.contains(tag) }.count
        }
        return PhotoLibraryCatalog(albums: albums, tagCounts: tagCounts)
    }

    func totalPhotoCount() -> Int { scenes.count }
    func filteredPhotoCount() -> Int { filteredScenes().count }

    func matchingFilteredIDs(from ids: [String]) -> Set<String> {
        let allowed = Set(filteredScenes().map(\.id))
        return Set(ids).intersection(allowed)
    }

    func items(forIDs ids: [String]) -> [PhotoItem] {
        let all = chronologicalItems()
        let map = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
        return ids.compactMap { map[$0] }
    }

    func sampleRandomItems(count: Int, excludingIDs: Set<String>) -> [PhotoItem] {
        let chronoMap = Dictionary(uniqueKeysWithValues: chronologicalItems().map { ($0.id, $0) })
        let shuffledOrder = filteredScenes().compactMap { scene -> PhotoItem? in
            guard !excludingIDs.contains(scene.id) else { return nil }
            return chronoMap[scene.id]
        }
        return Array(shuffledOrder.prefix(count))
    }

    private func filteredScenes() -> [SceneSpec] {
        guard !activeFilter.isUnfiltered else { return scenes }
        return scenes.filter { activeFilter.matches(tags: $0.filterTags, albumIDs: $0.albumIDs) }
    }

    func timelineWindow(around item: PhotoItem, radius: Int) -> [PhotoItem] {
        let all = chronologicalItems()
        guard let idx = all.firstIndex(where: { $0.id == item.id }) else { return [item] }
        let range = TimelineNeighborhood.windowRange(around: idx, totalCount: all.count, radius: radius)
        return Array(all[range])
    }

    @discardableResult
    func requestImage(
        for id: String,
        spec: PhotoImageSpec,
        targetPixelSize: CGSize,
        onUpdate: @escaping @MainActor (UIImage, Bool) -> Void
    ) -> Int32? {
        guard let scene = scenes.first(where: { $0.id == id }) else { return nil }
        let image: UIImage
        if let cached = renderedCache[id] {
            image = cached
        } else {
            let rendered = Self.renderScene(scene)
            renderedCache[id] = rendered
            image = rendered
        }
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                onUpdate(image, true)
            }
        } else {
            Task { @MainActor in
                onUpdate(image, true)
            }
        }
        return 1
    }

    func cancelImageRequest(_ requestID: Int32) {}
    func requestLivePhoto(for id: String, targetPixelSize: CGSize) async -> PHLivePhoto? { nil }

    func fetchExifSummary(for id: String) async -> PhotoExifSummary {
        scenes.first(where: { $0.id == id })?.exif ?? PhotoExifSummary()
    }

    func preheat(items: [PhotoItem], spec: PhotoImageSpec, targetPixelSize: CGSize) {}

    func deleteAssets(ids: [String]) async throws -> Bool {
        let set = Set(ids)
        scenes.removeAll { set.contains($0.id) }
        for id in ids {
            renderedCache.removeValue(forKey: id)
        }
        return true
    }

    func setFavorite(id: String, isFavorite: Bool) async -> Bool {
        guard let index = scenes.firstIndex(where: { $0.id == id }) else { return false }
        var updated = scenes[index]
        var badges = updated.badges
        if isFavorite {
            badges.insert(.favorite)
        } else {
            badges.remove(.favorite)
        }
        scenes[index] = SceneSpec(
            id: updated.id,
            title: updated.title,
            dateOffsetSeconds: updated.dateOffsetSeconds,
            width: updated.width,
            height: updated.height,
            coordinate: updated.coordinate,
            placeLabel: updated.placeLabel,
            badges: badges,
            extraTags: updated.extraTags,
            albumIDs: updated.albumIDs,
            palette: updated.palette,
            motif: updated.motif,
            exif: updated.exif
        )
        return true
    }

    private func chronologicalItems() -> [PhotoItem] {
        let baseDate = Date(timeIntervalSince1970: 1_760_470_000) // Oct 14, 2025 afternoon
        let sorted = scenes.sorted { $0.dateOffsetSeconds < $1.dateOffsetSeconds }
        return sorted.enumerated().map { idx, scene in
            PhotoItem(
                id: scene.id,
                creationDate: baseDate.addingTimeInterval(scene.dateOffsetSeconds),
                pixelWidth: scene.width,
                pixelHeight: scene.height,
                coordinate: scene.coordinate,
                badges: scene.badges,
                chronologicalIndex: idx
            )
        }
    }

    private static func defaultScenes() -> [SceneSpec] {
        let cambridge = PhotoCoordinate(latitude: 42.3601, longitude: -71.0942)
        let marin = PhotoCoordinate(latitude: 37.8270, longitude: -122.4994)
        let kyoto = PhotoCoordinate(latitude: 35.0170, longitude: 135.6713)
        let bigSur = PhotoCoordinate(latitude: 36.2704, longitude: -121.8081)
        let dolomites = PhotoCoordinate(latitude: 46.5405, longitude: 12.1357)
        let boston = PhotoCoordinate(latitude: 42.3554, longitude: -71.0655)

        return [
            // Burst of 4 espresso shots within 18 seconds so "In Time" immediately reveals near-duplicates
            SceneSpec(
                id: "demo-espresso-2",
                title: "Morning Espresso (Soft Focus)",
                dateOffsetSeconds: 0,
                width: 4032,
                height: 3024,
                coordinate: cambridge,
                placeLabel: "Kendall Square · Cambridge",
                badges: [.livePhoto, .hdr],
                extraTags: [.burst],
                albumIDs: ["demo-album-cambridge"],
                palette: [(0.24, 0.16, 0.12), (0.58, 0.39, 0.25), (0.93, 0.84, 0.72)],
                motif: .coffeeBurst(shift: -14, softFocus: true),
                exif: PhotoExifSummary(
                    cameraModel: "iPhone 17 Pro",
                    lensModel: "Main Camera — 24 mm",
                    focalLengthMM: 24,
                    aperture: 1.78,
                    shutterSpeed: "1/60s",
                    iso: 160,
                    filename: "IMG_4821.HEIC",
                    fileSizeBytes: 2_840_000,
                    formatLabel: "HEIF"
                )
            ),
            SceneSpec(
                id: "demo-marin-ridge",
                title: "Marin Headlands Sunset",
                dateOffsetSeconds: -86_400 * 14,
                width: 5712,
                height: 4284,
                coordinate: marin,
                placeLabel: "Marin Headlands · Sausalito",
                badges: [.hdr, .favorite],
                extraTags: [.raw],
                albumIDs: ["demo-album-travel", "demo-album-shared-trips"],
                palette: [(0.11, 0.16, 0.34), (0.85, 0.42, 0.27), (0.99, 0.77, 0.42)],
                motif: .mountains,
                exif: PhotoExifSummary(
                    cameraModel: "iPhone 17 Pro",
                    lensModel: "Fusion Camera — 24 mm",
                    focalLengthMM: 24,
                    aperture: 1.78,
                    shutterSpeed: "1/420s",
                    iso: 64,
                    filename: "IMG_4108.HEIC",
                    fileSizeBytes: 4_610_000,
                    formatLabel: "HEIF"
                )
            ),
            SceneSpec(
                id: "demo-parking-screenshot",
                title: "Expired Parking Meter Screenshot",
                dateOffsetSeconds: -86_400 * 6,
                width: 1206,
                height: 2622,
                coordinate: nil,
                placeLabel: nil,
                badges: [.screenshot],
                extraTags: [],
                albumIDs: ["demo-album-receipts"],
                palette: [(0.94, 0.95, 0.97), (0.84, 0.87, 0.92), (0.20, 0.47, 0.96)],
                motif: .receiptScreenshot,
                exif: PhotoExifSummary(
                    cameraModel: nil,
                    lensModel: nil,
                    focalLengthMM: nil,
                    aperture: nil,
                    shutterSpeed: nil,
                    iso: nil,
                    filename: "IMG_4519.PNG",
                    fileSizeBytes: 612_000,
                    formatLabel: "PNG"
                )
            ),
            SceneSpec(
                id: "demo-charles-river",
                title: "Charles River Golden Hour",
                dateOffsetSeconds: 7_200,
                width: 4032,
                height: 3024,
                coordinate: cambridge,
                placeLabel: "Kendall Square · Cambridge",
                badges: [.livePhoto, .hdr],
                extraTags: [],
                albumIDs: ["demo-album-cambridge", "demo-album-shared-trips"],
                palette: [(0.12, 0.24, 0.46), (0.92, 0.56, 0.31), (0.22, 0.36, 0.54)],
                motif: .riverSunset,
                exif: PhotoExifSummary(
                    cameraModel: "iPhone 17 Pro",
                    lensModel: "Telephoto — 77 mm",
                    focalLengthMM: 77,
                    aperture: 2.8,
                    shutterSpeed: "1/320s",
                    iso: 80,
                    filename: "IMG_4849.HEIC",
                    fileSizeBytes: 3_420_000,
                    formatLabel: "HEIF"
                )
            ),
            SceneSpec(
                id: "demo-kyoto-grove",
                title: "Arashiyama Bamboo Trail",
                dateOffsetSeconds: -86_400 * 48,
                width: 4032,
                height: 3024,
                coordinate: kyoto,
                placeLabel: "Arashiyama · Kyoto",
                badges: [.depthEffect, .hdr],
                extraTags: [.selfie],
                albumIDs: ["demo-album-travel"],
                palette: [(0.08, 0.24, 0.18), (0.19, 0.52, 0.34), (0.72, 0.88, 0.65)],
                motif: .forestPath,
                exif: PhotoExifSummary(
                    cameraModel: "iPhone 17 Pro",
                    lensModel: "Main Camera — 35 mm",
                    focalLengthMM: 35,
                    aperture: 1.78,
                    shutterSpeed: "1/120s",
                    iso: 200,
                    filename: "IMG_3290.HEIC",
                    fileSizeBytes: 3_980_000,
                    formatLabel: "HEIF"
                )
            ),
            SceneSpec(
                id: "demo-bigsur-pano",
                title: "Big Sur Coastline Panorama",
                dateOffsetSeconds: -86_400 * 21,
                width: 8420,
                height: 3024,
                coordinate: bigSur,
                placeLabel: "Bixby Creek · Big Sur",
                badges: [.panorama, .hdr],
                extraTags: [],
                albumIDs: ["demo-album-travel", "demo-album-shared-trips"],
                palette: [(0.09, 0.35, 0.56), (0.16, 0.62, 0.72), (0.91, 0.83, 0.68)],
                motif: .coastalPanorama,
                exif: PhotoExifSummary(
                    cameraModel: "iPhone 17 Pro",
                    lensModel: "Main Camera — 24 mm",
                    focalLengthMM: 24,
                    aperture: 1.78,
                    shutterSpeed: "1/1200s",
                    iso: 50,
                    filename: "IMG_3912.HEIC",
                    fileSizeBytes: 9_140_000,
                    formatLabel: "HEIF"
                )
            ),
            SceneSpec(
                id: "demo-espresso-1",
                title: "Morning Espresso Frame 1",
                dateOffsetSeconds: -7,
                width: 4032,
                height: 3024,
                coordinate: cambridge,
                placeLabel: "Kendall Square · Cambridge",
                badges: [.livePhoto],
                extraTags: [.burst],
                albumIDs: ["demo-album-cambridge"],
                palette: [(0.22, 0.15, 0.11), (0.55, 0.36, 0.23), (0.90, 0.81, 0.69)],
                motif: .coffeeBurst(shift: -32, softFocus: false),
                exif: PhotoExifSummary(
                    cameraModel: "iPhone 17 Pro",
                    lensModel: "Main Camera — 24 mm",
                    focalLengthMM: 24,
                    aperture: 1.78,
                    shutterSpeed: "1/120s",
                    iso: 125,
                    filename: "IMG_4820.HEIC",
                    fileSizeBytes: 3_110_000,
                    formatLabel: "HEIF"
                )
            ),
            SceneSpec(
                id: "demo-espresso-3",
                title: "Morning Espresso Sharp Hero",
                dateOffsetSeconds: 4,
                width: 4032,
                height: 3024,
                coordinate: cambridge,
                placeLabel: "Kendall Square · Cambridge",
                badges: [.livePhoto, .hdr, .favorite],
                extraTags: [.burst],
                albumIDs: ["demo-album-cambridge"],
                palette: [(0.25, 0.16, 0.11), (0.63, 0.42, 0.26), (0.96, 0.89, 0.78)],
                motif: .coffeeBurst(shift: 4, softFocus: false),
                exif: PhotoExifSummary(
                    cameraModel: "iPhone 17 Pro",
                    lensModel: "Main Camera — 24 mm",
                    focalLengthMM: 24,
                    aperture: 1.78,
                    shutterSpeed: "1/125s",
                    iso: 100,
                    filename: "IMG_4822.HEIC",
                    fileSizeBytes: 3_540_000,
                    formatLabel: "HEIF"
                )
            ),
            SceneSpec(
                id: "demo-espresso-4",
                title: "Morning Espresso Frame 4",
                dateOffsetSeconds: 11,
                width: 4032,
                height: 3024,
                coordinate: cambridge,
                placeLabel: "Kendall Square · Cambridge",
                badges: [.livePhoto],
                extraTags: [.burst],
                albumIDs: ["demo-album-cambridge"],
                palette: [(0.21, 0.14, 0.10), (0.53, 0.35, 0.22), (0.89, 0.80, 0.68)],
                motif: .coffeeBurst(shift: 26, softFocus: false),
                exif: PhotoExifSummary(
                    cameraModel: "iPhone 17 Pro",
                    lensModel: "Main Camera — 24 mm",
                    focalLengthMM: 24,
                    aperture: 1.78,
                    shutterSpeed: "1/100s",
                    iso: 125,
                    filename: "IMG_4823.HEIC",
                    fileSizeBytes: 3_090_000,
                    formatLabel: "HEIF"
                )
            ),
            SceneSpec(
                id: "demo-dolomites",
                title: "Tre Cime Alpine Glow",
                dateOffsetSeconds: -86_400 * 92,
                width: 5712,
                height: 4284,
                coordinate: dolomites,
                placeLabel: "Cortina d'Ampezzo · Belluno",
                badges: [.hdr, .favorite],
                extraTags: [.raw],
                albumIDs: ["demo-album-travel"],
                palette: [(0.13, 0.22, 0.41), (0.64, 0.48, 0.56), (0.97, 0.78, 0.66)],
                motif: .mountains,
                exif: PhotoExifSummary(
                    cameraModel: "iPhone 17 Pro",
                    lensModel: "Ultra Wide — 13 mm",
                    focalLengthMM: 13,
                    aperture: 2.2,
                    shutterSpeed: "1/640s",
                    iso: 50,
                    filename: "IMG_2184.HEIC",
                    fileSizeBytes: 5_210_000,
                    formatLabel: "HEIF"
                )
            ),
            SceneSpec(
                id: "demo-boston-night",
                title: "Beacon Hill Lamplight",
                dateOffsetSeconds: -86_400 * 3,
                width: 3024,
                height: 4032,
                coordinate: boston,
                placeLabel: "Beacon Hill · Boston",
                badges: [.hdr, .livePhoto],
                extraTags: [],
                albumIDs: ["demo-album-cambridge"],
                palette: [(0.06, 0.09, 0.18), (0.16, 0.22, 0.38), (0.98, 0.72, 0.35)],
                motif: .nightCity,
                exif: PhotoExifSummary(
                    cameraModel: "iPhone 17 Pro",
                    lensModel: "Main Camera — 24 mm",
                    focalLengthMM: 24,
                    aperture: 1.78,
                    shutterSpeed: "1/15s",
                    iso: 800,
                    filename: "IMG_4702.HEIC",
                    fileSizeBytes: 3_320_000,
                    formatLabel: "HEIF"
                )
            ),
            SceneSpec(
                id: "demo-courtyard",
                title: "Killian Court Colonnade",
                dateOffsetSeconds: 1_900,
                width: 4032,
                height: 3024,
                coordinate: cambridge,
                placeLabel: "Kendall Square · Cambridge",
                badges: [.hdr],
                extraTags: [],
                albumIDs: ["demo-album-cambridge"],
                palette: [(0.19, 0.38, 0.68), (0.78, 0.74, 0.66), (0.94, 0.91, 0.85)],
                motif: .courtyardArch,
                exif: PhotoExifSummary(
                    cameraModel: "iPhone 17 Pro",
                    lensModel: "Main Camera — 28 mm",
                    focalLengthMM: 28,
                    aperture: 1.78,
                    shutterSpeed: "1/950s",
                    iso: 50,
                    filename: "IMG_4835.HEIC",
                    fileSizeBytes: 3_760_000,
                    formatLabel: "HEIF"
                )
            ),
            SceneSpec(
                id: "demo-boarding-screenshot",
                title: "Flight Boarding Pass Screenshot",
                dateOffsetSeconds: -86_400 * 12,
                width: 1206,
                height: 2622,
                coordinate: nil,
                placeLabel: nil,
                badges: [.screenshot],
                extraTags: [],
                albumIDs: ["demo-album-receipts", "demo-album-travel"],
                palette: [(0.92, 0.96, 0.99), (0.80, 0.89, 0.97), (0.12, 0.52, 0.78)],
                motif: .receiptScreenshot,
                exif: PhotoExifSummary(
                    cameraModel: nil,
                    lensModel: nil,
                    focalLengthMM: nil,
                    aperture: nil,
                    shutterSpeed: nil,
                    iso: nil,
                    filename: "IMG_4210.PNG",
                    fileSizeBytes: 540_000,
                    formatLabel: "PNG"
                )
            ),
        ]
    }

    private static func renderScene(_ scene: SceneSpec) -> UIImage {
        let maxEdge: CGFloat = 960
        let ratio = CGFloat(scene.width) / CGFloat(max(1, scene.height))
        let canvasSize: CGSize
        if ratio >= 1 {
            canvasSize = CGSize(width: maxEdge, height: round(maxEdge / ratio))
        } else {
            canvasSize = CGSize(width: round(maxEdge * ratio), height: maxEdge)
        }

        let renderer = UIGraphicsImageRenderer(size: canvasSize)
        return renderer.image { rendererCtx in
            let ctx = rendererCtx.cgContext
            let w = canvasSize.width
            let h = canvasSize.height
            let colorSpace = CGColorSpaceCreateDeviceRGB()

            let cgColors = scene.palette.map {
                CGColor(red: $0.0, green: $0.1, blue: $0.2, alpha: 1.0)
            } as CFArray
            if let gradient = CGGradient(colorsSpace: colorSpace, colors: cgColors, locations: [0.0, 0.55, 1.0]) {
                ctx.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: w * 0.2, y: 0),
                    end: CGPoint(x: w * 0.8, y: h),
                    options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
                )
            }

            switch scene.motif {
            case .mountains:
                ctx.setFillColor(UIColor(white: 1.0, alpha: 0.85).cgColor)
                ctx.fillEllipse(in: CGRect(x: w * 0.66, y: h * 0.18, width: w * 0.14, height: w * 0.14))

                let backPeak = UIBezierPath()
                backPeak.move(to: CGPoint(x: 0, y: h))
                backPeak.addLine(to: CGPoint(x: w * 0.25, y: h * 0.44))
                backPeak.addLine(to: CGPoint(x: w * 0.52, y: h * 0.62))
                backPeak.addLine(to: CGPoint(x: w * 0.78, y: h * 0.36))
                backPeak.addLine(to: CGPoint(x: w, y: h * 0.55))
                backPeak.addLine(to: CGPoint(x: w, y: h))
                backPeak.close()
                UIColor(red: 0.14, green: 0.16, blue: 0.28, alpha: 0.76).setFill()
                backPeak.fill()

                let frontPeak = UIBezierPath()
                frontPeak.move(to: CGPoint(x: 0, y: h))
                frontPeak.addLine(to: CGPoint(x: w * 0.14, y: h * 0.64))
                frontPeak.addLine(to: CGPoint(x: w * 0.45, y: h * 0.48))
                frontPeak.addLine(to: CGPoint(x: w * 0.72, y: h * 0.69))
                frontPeak.addLine(to: CGPoint(x: w, y: h * 0.58))
                frontPeak.addLine(to: CGPoint(x: w, y: h))
                frontPeak.close()
                UIColor(red: 0.08, green: 0.09, blue: 0.16, alpha: 0.92).setFill()
                frontPeak.fill()

            case .riverSunset:
                UIColor(red: 1.0, green: 0.86, blue: 0.54, alpha: 0.90).setFill()
                ctx.fillEllipse(in: CGRect(x: w * 0.44, y: h * 0.28, width: w * 0.12, height: w * 0.12))
                // Skyline silhouette
                UIColor(red: 0.09, green: 0.12, blue: 0.20, alpha: 0.92).setFill()
                let blocks: [(CGFloat, CGFloat, CGFloat)] = [
                    (0.04, 0.10, 0.16), (0.15, 0.08, 0.24), (0.25, 0.11, 0.20),
                    (0.40, 0.09, 0.14), (0.54, 0.12, 0.26), (0.68, 0.09, 0.19), (0.80, 0.14, 0.15),
                ]
                for (x, bw, bh) in blocks {
                    ctx.fill(CGRect(x: w * x, y: h * 0.54 - h * bh, width: w * bw, height: h * bh))
                }
                // Water reflection bars
                UIColor(red: 1.0, green: 0.75, blue: 0.45, alpha: 0.34).setFill()
                for i in 0..<8 {
                    let ry = h * 0.58 + CGFloat(i) * (h * 0.045)
                    let rw = w * (0.26 - CGFloat(i) * 0.022)
                    ctx.fill(CGRect(x: w * 0.50 - rw / 2, y: ry, width: rw, height: 6))
                }

            case let .coffeeBurst(shift, softFocus):
                let center = CGPoint(x: w * 0.5 + shift, y: h * 0.52)
                let saucerR = min(w, h) * 0.36
                let cupR = min(w, h) * 0.24
                let alphaScale: CGFloat = softFocus ? 0.62 : 0.96

                UIColor(white: 0.96, alpha: alphaScale).setFill()
                ctx.fillEllipse(in: CGRect(x: center.x - saucerR, y: center.y - saucerR, width: saucerR * 2, height: saucerR * 2))

                UIColor(red: 0.46, green: 0.27, blue: 0.14, alpha: alphaScale).setFill()
                ctx.fillEllipse(in: CGRect(x: center.x - cupR, y: center.y - cupR, width: cupR * 2, height: cupR * 2))

                // Rosetta latte art heart
                UIColor(red: 0.96, green: 0.90, blue: 0.80, alpha: softFocus ? 0.45 : 0.92).setFill()
                ctx.fillEllipse(in: CGRect(x: center.x - cupR * 0.44, y: center.y - cupR * 0.32, width: cupR * 0.48, height: cupR * 0.52))
                ctx.fillEllipse(in: CGRect(x: center.x - cupR * 0.04, y: center.y - cupR * 0.32, width: cupR * 0.48, height: cupR * 0.52))
                if softFocus {
                    // Subtle motion ghost ring so user visually spots why this burst shot is softer
                    UIColor(white: 1.0, alpha: 0.24).setStroke()
                    ctx.setLineWidth(12)
                    ctx.strokeEllipse(in: CGRect(x: center.x - cupR + 16, y: center.y - cupR + 8, width: cupR * 2, height: cupR * 2))
                }

            case .receiptScreenshot:
                let card = CGRect(x: w * 0.10, y: h * 0.12, width: w * 0.80, height: h * 0.74)
                let path = UIBezierPath(roundedRect: card, cornerRadius: 28)
                UIColor.white.setFill()
                path.fill()
                UIColor(red: 0.18, green: 0.45, blue: 0.94, alpha: 1.0).setFill()
                UIBezierPath(roundedRect: CGRect(x: card.minX + 32, y: card.minY + 38, width: card.width - 64, height: 64), cornerRadius: 16).fill()
                UIColor(white: 0.82, alpha: 1.0).setFill()
                for row in 0..<6 {
                    let y = card.minY + 146 + CGFloat(row) * 58
                    let widthFactor: CGFloat = (row % 2 == 0) ? 0.72 : 0.52
                    UIBezierPath(roundedRect: CGRect(x: card.minX + 36, y: y, width: (card.width - 72) * widthFactor, height: 24), cornerRadius: 10).fill()
                }

            case .coastalPanorama:
                let cliff = UIBezierPath()
                cliff.move(to: CGPoint(x: 0, y: h * 0.32))
                cliff.addCurve(
                    to: CGPoint(x: w * 0.58, y: h),
                    controlPoint1: CGPoint(x: w * 0.32, y: h * 0.38),
                    controlPoint2: CGPoint(x: w * 0.38, y: h * 0.82)
                )
                cliff.addLine(to: CGPoint(x: 0, y: h))
                cliff.close()
                UIColor(red: 0.24, green: 0.33, blue: 0.21, alpha: 0.94).setFill()
                cliff.fill()

            case .forestPath:
                for col in 0..<11 {
                    let x = w * (0.05 + CGFloat(col) * 0.09)
                    let bw: CGFloat = (col % 2 == 0) ? 24 : 18
                    UIColor(red: 0.14, green: 0.38, blue: 0.24, alpha: 0.72).setFill()
                    ctx.fill(CGRect(x: x, y: 0, width: bw, height: h))
                }

            case .nightCity:
                let glows: [(CGFloat, CGFloat, CGFloat)] = [
                    (0.28, 0.44, 48), (0.52, 0.50, 62), (0.71, 0.47, 42), (0.40, 0.64, 34), (0.64, 0.68, 52),
                ]
                for (gx, gy, gr) in glows {
                    UIColor(red: 1.0, green: 0.76, blue: 0.36, alpha: 0.42).setFill()
                    ctx.fillEllipse(in: CGRect(x: w * gx - gr, y: h * gy - gr, width: gr * 2, height: gr * 2))
                }

            case .courtyardArch:
                UIColor(red: 0.88, green: 0.85, blue: 0.79, alpha: 0.95).setFill()
                ctx.fill(CGRect(x: w * 0.08, y: h * 0.22, width: w * 0.84, height: h * 0.10))
                for col in 0..<5 {
                    let x = w * (0.12 + CGFloat(col) * 0.175)
                    ctx.fill(CGRect(x: x, y: h * 0.32, width: w * 0.065, height: h * 0.48))
                }
            }
        }
    }
}

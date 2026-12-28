import Foundation
import Photos

/// Built-in Apple Photos labels & media traits that can be included or excluded in any combination.
enum PhotoFilterTag: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case screenshot
    case favorite
    case selfie
    case livePhoto
    case portrait
    case panorama
    case hdr
    case burst
    case raw
    case geotagged

    var id: String { rawValue }

    var title: String {
        switch self {
        case .screenshot: return "Screenshots"
        case .favorite: return "Favorites"
        case .selfie: return "Selfies"
        case .livePhoto: return "Live Photos"
        case .portrait: return "Portraits"
        case .panorama: return "Panoramas"
        case .hdr: return "HDR"
        case .burst: return "Bursts"
        case .raw: return "RAW"
        case .geotagged: return "With Location"
        }
    }

    var shortTitle: String {
        switch self {
        case .screenshot: return "Screenshots"
        case .favorite: return "Favorites"
        case .selfie: return "Selfies"
        case .livePhoto: return "Live"
        case .portrait: return "Portraits"
        case .panorama: return "Panos"
        case .hdr: return "HDR"
        case .burst: return "Bursts"
        case .raw: return "RAW"
        case .geotagged: return "Location"
        }
    }

    var symbolName: String {
        switch self {
        case .screenshot: return "camera.viewfinder"
        case .favorite: return "heart.fill"
        case .selfie: return "person.crop.square"
        case .livePhoto: return "livephoto"
        case .portrait: return "f.cursive.circle"
        case .panorama: return "pano"
        case .hdr: return "sparkles"
        case .burst: return "square.stack.3d.down.right"
        case .raw: return "camera.aperture"
        case .geotagged: return "location.fill"
        }
    }

    /// Corresponding `PHAssetMediaSubtype` when backed by a bitmask column on `PHAsset`.
    var mediaSubtype: PHAssetMediaSubtype? {
        switch self {
        case .screenshot: return .photoScreenshot
        case .livePhoto: return .photoLive
        case .portrait: return .photoDepthEffect
        case .panorama: return .photoPanorama
        case .hdr: return .photoHDR
        case .favorite, .selfie, .burst, .raw, .geotagged:
            return nil
        }
    }

    /// Corresponding Apple Photos Smart Album subtype when PhotoKit maintains a dedicated smart album.
    var smartAlbumSubtype: PHAssetCollectionSubtype? {
        switch self {
        case .screenshot: return .smartAlbumScreenshots
        case .favorite: return .smartAlbumFavorites
        case .selfie: return .smartAlbumSelfPortraits
        case .livePhoto: return .smartAlbumLivePhotos
        case .portrait: return .smartAlbumDepthEffect
        case .panorama: return .smartAlbumPanoramas
        case .burst: return .smartAlbumBursts
        case .raw: return .smartAlbumRAW
        case .hdr, .geotagged:
            return nil
        }
    }

    /// True when PhotoKit can filter this tag directly inside `PHFetchOptions.predicate`.
    var supportsNativeFetchPredicate: Bool {
        mediaSubtype != nil || self == .favorite
    }

    /// True when PhotoKit resolves membership via a smart album collection fetch.
    var requiresSmartAlbumLookup: Bool {
        switch self {
        case .selfie, .burst, .raw:
            return true
        case .screenshot, .favorite, .livePhoto, .portrait, .panorama, .hdr, .geotagged:
            return false
        }
    }
}

enum PhotoAlbumKind: String, Codable, Hashable, Sendable {
    case userAlbum
    case sharedAlbum

    var sectionTitle: String {
        switch self {
        case .userAlbum: return "My Albums"
        case .sharedAlbum: return "Shared Albums"
        }
    }

    var symbolName: String {
        switch self {
        case .userAlbum: return "rectangle.stack"
        case .sharedAlbum: return "person.2.crop.square.stack"
        }
    }
}

struct PhotoAlbumDescriptor: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let title: String
    let kind: PhotoAlbumKind
    let estimatedPhotoCount: Int
}

struct PhotoLibraryCatalog: Equatable, Sendable {
    var albums: [PhotoAlbumDescriptor] = []
    var tagCounts: [PhotoFilterTag: Int] = [:]

    var userAlbums: [PhotoAlbumDescriptor] {
        albums.filter { $0.kind == .userAlbum }
    }

    var sharedAlbums: [PhotoAlbumDescriptor] {
        albums.filter { $0.kind == .sharedAlbum }
    }

    var albumsByID: [String: PhotoAlbumDescriptor] {
        Dictionary(uniqueKeysWithValues: albums.map { ($0.id, $0) })
    }
}

enum FilterCriterionState: Int, CaseIterable, Codable, Hashable, Sendable {
    case neutral = 0
    case include = 1
    case exclude = 2
}

enum FilterIncludeMatchMode: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case any
    case all

    var id: String { rawValue }

    var title: String {
        switch self {
        case .any: return "Match Any"
        case .all: return "Match All"
        }
    }

    var detail: String {
        switch self {
        case .any: return "Photos matching any included label or album"
        case .all: return "Photos matching every included label and album"
        }
    }
}

/// The three built-in default presets exposed in the quick filter menu and top of Configure.
enum PhotoFilterQuickPreset: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case allPhotos
    case screenshotsOnly
    case excludeScreenshots

    var id: String { rawValue }

    var title: String {
        switch self {
        case .allPhotos: return "All Photos"
        case .screenshotsOnly: return "Screenshots Only"
        case .excludeScreenshots: return "All Except Screenshots"
        }
    }

    var compactTitle: String {
        switch self {
        case .allPhotos: return "All"
        case .screenshotsOnly: return "Screenshots"
        case .excludeScreenshots: return "No Screenshots"
        }
    }

    var subtitle: String {
        switch self {
        case .allPhotos: return "Review every photo in your library"
        case .screenshotsOnly: return "Only review screenshots"
        case .excludeScreenshots: return "Hide screenshots from the review deck"
        }
    }

    var symbolName: String {
        switch self {
        case .allPhotos: return "photo.on.rectangle.angled"
        case .screenshotsOnly: return "camera.viewfinder"
        case .excludeScreenshots: return "nosign"
        }
    }

    var filter: PhotoLibraryFilter {
        switch self {
        case .allPhotos: return .allPhotos
        case .screenshotsOnly: return .screenshotsOnly
        case .excludeScreenshots: return .excludeScreenshots
        }
    }
}

/// Composable, invariant-preserving filter over Apple Photos labels/tags and albums.
/// Included and excluded sets are always kept disjoint so contradictory states are unrepresentable.
struct PhotoLibraryFilter: Codable, Hashable, Sendable {
    private(set) var includedTags: Set<PhotoFilterTag>
    private(set) var excludedTags: Set<PhotoFilterTag>
    private(set) var includedAlbumIDs: Set<String>
    private(set) var excludedAlbumIDs: Set<String>
    var includeMatchMode: FilterIncludeMatchMode

    static let allPhotos = PhotoLibraryFilter()
    static let screenshotsOnly = PhotoLibraryFilter(includedTags: [.screenshot])
    static let excludeScreenshots = PhotoLibraryFilter(excludedTags: [.screenshot])

    init(
        includedTags: Set<PhotoFilterTag> = [],
        excludedTags: Set<PhotoFilterTag> = [],
        includedAlbumIDs: Set<String> = [],
        excludedAlbumIDs: Set<String> = [],
        includeMatchMode: FilterIncludeMatchMode = .any
    ) {
        self.excludedTags = excludedTags
        self.includedTags = includedTags.subtracting(excludedTags)
        self.excludedAlbumIDs = excludedAlbumIDs
        self.includedAlbumIDs = includedAlbumIDs.subtracting(excludedAlbumIDs)
        self.includeMatchMode = includeMatchMode
    }

    enum CodingKeys: String, CodingKey {
        case includedTags
        case excludedTags
        case includedAlbumIDs
        case excludedAlbumIDs
        case includeMatchMode
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let incTags = try container.decodeIfPresent(Set<PhotoFilterTag>.self, forKey: .includedTags) ?? []
        let excTags = try container.decodeIfPresent(Set<PhotoFilterTag>.self, forKey: .excludedTags) ?? []
        let incAlbums = try container.decodeIfPresent(Set<String>.self, forKey: .includedAlbumIDs) ?? []
        let excAlbums = try container.decodeIfPresent(Set<String>.self, forKey: .excludedAlbumIDs) ?? []
        let mode = try container.decodeIfPresent(FilterIncludeMatchMode.self, forKey: .includeMatchMode) ?? .any
        self.init(
            includedTags: incTags,
            excludedTags: excTags,
            includedAlbumIDs: incAlbums,
            excludedAlbumIDs: excAlbums,
            includeMatchMode: mode
        )
    }

    var isUnfiltered: Bool {
        includedTags.isEmpty && excludedTags.isEmpty && includedAlbumIDs.isEmpty && excludedAlbumIDs.isEmpty
    }

    var includeRuleCount: Int {
        includedTags.count + includedAlbumIDs.count
    }

    var excludeRuleCount: Int {
        excludedTags.count + excludedAlbumIDs.count
    }

    var activeRuleCount: Int {
        includeRuleCount + excludeRuleCount
    }

    var matchedQuickPreset: PhotoFilterQuickPreset? {
        if isUnfiltered {
            return .allPhotos
        }
        if includedTags == [.screenshot] && excludedTags.isEmpty && includedAlbumIDs.isEmpty && excludedAlbumIDs.isEmpty {
            return .screenshotsOnly
        }
        if excludedTags == [.screenshot] && includedTags.isEmpty && includedAlbumIDs.isEmpty && excludedAlbumIDs.isEmpty {
            return .excludeScreenshots
        }
        return nil
    }

    var isCustom: Bool {
        matchedQuickPreset == nil
    }

    func state(for tag: PhotoFilterTag) -> FilterCriterionState {
        if includedTags.contains(tag) { return .include }
        if excludedTags.contains(tag) { return .exclude }
        return .neutral
    }

    mutating func setState(_ state: FilterCriterionState, for tag: PhotoFilterTag) {
        includedTags.remove(tag)
        excludedTags.remove(tag)
        switch state {
        case .neutral:
            break
        case .include:
            includedTags.insert(tag)
        case .exclude:
            excludedTags.insert(tag)
        }
    }

    func state(forAlbumID id: String) -> FilterCriterionState {
        if includedAlbumIDs.contains(id) { return .include }
        if excludedAlbumIDs.contains(id) { return .exclude }
        return .neutral
    }

    mutating func setState(_ state: FilterCriterionState, forAlbumID id: String) {
        includedAlbumIDs.remove(id)
        excludedAlbumIDs.remove(id)
        switch state {
        case .neutral:
            break
        case .include:
            includedAlbumIDs.insert(id)
        case .exclude:
            excludedAlbumIDs.insert(id)
        }
    }

    /// Evaluates whether a photo with the given tags and album memberships satisfies this filter.
    func matches(tags: Set<PhotoFilterTag>, albumIDs: Set<String>) -> Bool {
        if !excludedTags.isDisjoint(with: tags) {
            return false
        }
        if !excludedAlbumIDs.isDisjoint(with: albumIDs) {
            return false
        }
        if includedTags.isEmpty && includedAlbumIDs.isEmpty {
            return true
        }
        switch includeMatchMode {
        case .any:
            return !includedTags.isDisjoint(with: tags) || !includedAlbumIDs.isDisjoint(with: albumIDs)
        case .all:
            return includedTags.isSubset(of: tags) && includedAlbumIDs.isSubset(of: albumIDs)
        }
    }

    func compactToolbarLabel(
        savedFilters: [SavedPhotoFilter] = [],
        albumsByID: [String: PhotoAlbumDescriptor] = [:]
    ) -> String {
        if let preset = matchedQuickPreset {
            return preset.compactTitle
        }
        if let saved = savedFilters.first(where: { $0.filter == self }) {
            return saved.name
        }
        if activeRuleCount == 1 {
            if let tag = includedTags.first {
                return tag.shortTitle
            }
            if let tag = excludedTags.first {
                return "No \(tag.shortTitle)"
            }
            if let albumID = includedAlbumIDs.first {
                return albumsByID[albumID]?.title ?? "1 Album"
            }
            if let albumID = excludedAlbumIDs.first {
                if let title = albumsByID[albumID]?.title {
                    return "No \(title)"
                }
                return "Excl. Album"
            }
        }
        return "Custom (\(activeRuleCount))"
    }

    func humanSummary(albumsByID: [String: PhotoAlbumDescriptor] = [:]) -> String {
        if let preset = matchedQuickPreset {
            return preset.title
        }

        let orderedTags = PhotoFilterTag.allCases
        var includeNames: [String] = orderedTags.filter { includedTags.contains($0) }.map(\.title)
        let sortedIncAlbums = includedAlbumIDs.sorted().map { albumsByID[$0]?.title ?? "Album" }
        includeNames.append(contentsOf: sortedIncAlbums)

        var excludeNames: [String] = orderedTags.filter { excludedTags.contains($0) }.map(\.title)
        let sortedExcAlbums = excludedAlbumIDs.sorted().map { albumsByID[$0]?.title ?? "Album" }
        excludeNames.append(contentsOf: sortedExcAlbums)

        var parts: [String] = []
        if !includeNames.isEmpty {
            let joiner = (includeMatchMode == .all) ? " + " : ", "
            parts.append("Only \(includeNames.joined(separator: joiner))")
        }
        if !excludeNames.isEmpty {
            parts.append("Except \(excludeNames.joined(separator: ", "))")
        }
        return parts.isEmpty ? "All Photos" : parts.joined(separator: " · ")
    }
}

struct SavedPhotoFilter: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    var name: String
    var filter: PhotoLibraryFilter

    init(id: UUID = UUID(), name: String, filter: PhotoLibraryFilter) {
        self.id = id
        self.name = name
        self.filter = filter
    }
}

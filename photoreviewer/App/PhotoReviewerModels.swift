import CoreLocation
import Foundation

enum ReviewMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case swipe
    case gallery
    case configure

    var id: String { rawValue }

    var title: String {
        switch self {
        case .swipe: return "Swipe"
        case .gallery: return "Gallery"
        case .configure: return "Configure"
        }
    }

    var symbolName: String {
        switch self {
        case .swipe: return "rectangle.portrait.on.rectangle.portrait.angled"
        case .gallery: return "square.grid.3x3.fill"
        case .configure: return "slider.horizontal.3"
        }
    }
}

enum PhotoAuthorizationState: Equatable, Sendable {
    case notDetermined
    case authorized
    case limited
    case denied

    var canReadPhotos: Bool {
        self == .authorized || self == .limited
    }
}

struct PhotoMediaBadges: OptionSet, Codable, Hashable, Sendable {
    let rawValue: Int

    static let livePhoto   = PhotoMediaBadges(rawValue: 1 << 0)
    static let hdr         = PhotoMediaBadges(rawValue: 1 << 1)
    static let screenshot  = PhotoMediaBadges(rawValue: 1 << 2)
    static let panorama    = PhotoMediaBadges(rawValue: 1 << 3)
    static let depthEffect = PhotoMediaBadges(rawValue: 1 << 4)
    static let favorite    = PhotoMediaBadges(rawValue: 1 << 5)
}

struct PhotoCoordinate: Codable, Hashable, Sendable {
    let latitude: Double
    let longitude: Double

    var clCoordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    /// Quantized ~330m cell key so photos taken on the same street share cached reverse-geocoding results instantly.
    var gridKey: String {
        let step = 0.003
        let qLat = (latitude / step).rounded() * step
        let qLon = (longitude / step).rounded() * step
        return String(format: "%.3f,%.3f", qLat, qLon)
    }

    var formattedCoordinates: String {
        let latHemisphere = latitude >= 0 ? "N" : "S"
        let lonHemisphere = longitude >= 0 ? "E" : "W"
        return String(format: "%.4f° %@, %.4f° %@", abs(latitude), latHemisphere, abs(longitude), lonHemisphere)
    }
}

struct PhotoExifSummary: Codable, Equatable, Sendable {
    var cameraModel: String?
    var lensModel: String?
    var focalLengthMM: Double?
    var aperture: Double?
    var shutterSpeed: String?
    var iso: Int?
    var filename: String?
    var fileSizeBytes: Int64?
    var formatLabel: String?

    var cameraHeadline: String? {
        let parts = [cameraModel, lensModel].compactMap { value -> String? in
            guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
                return nil
            }
            return trimmed
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var exposureHeadline: String? {
        var parts: [String] = []
        if let focal = focalLengthMM, focal > 0 {
            parts.append("\(Int(focal.rounded())) mm")
        }
        if let fNumber = aperture, fNumber > 0 {
            parts.append(String(format: "ƒ/%.1f", fNumber))
        }
        if let shutter = shutterSpeed, !shutter.isEmpty {
            parts.append(shutter)
        }
        if let isoValue = iso, isoValue > 0 {
            parts.append("ISO \(isoValue)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: "  ·  ")
    }

    var fileHeadline: String? {
        var parts: [String] = []
        if let format = formatLabel, !format.isEmpty {
            parts.append(format)
        }
        if let bytes = fileSizeBytes, bytes > 0 {
            parts.append(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
        }
        if let name = filename, !name.isEmpty {
            parts.append(name)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

struct PhotoItem: Identifiable, Codable, Equatable, Hashable, Sendable {
    let id: String
    let creationDate: Date?
    let pixelWidth: Int
    let pixelHeight: Int
    let coordinate: PhotoCoordinate?
    var badges: PhotoMediaBadges
    var chronologicalIndex: Int?

    var isLivePhoto: Bool { badges.contains(.livePhoto) }
    var isHDR: Bool { badges.contains(.hdr) }
    var isScreenshot: Bool { badges.contains(.screenshot) }
    var isPanorama: Bool { badges.contains(.panorama) }
    var isDepthEffect: Bool { badges.contains(.depthEffect) }
    var isFavorite: Bool { badges.contains(.favorite) }

    var aspectRatio: Double {
        guard pixelHeight > 0, pixelWidth > 0 else { return 1.0 }
        return Double(pixelWidth) / Double(pixelHeight)
    }

    var dimensionsText: String {
        guard pixelWidth > 0, pixelHeight > 0 else { return "Photo" }
        return "\(pixelWidth) × \(pixelHeight)"
    }

    var megapixelsText: String? {
        let mp = Double(pixelWidth * pixelHeight) / 1_000_000.0
        guard mp >= 0.1 else { return nil }
        if mp >= 9.95 {
            return "\(Int(mp.rounded())) MP"
        }
        return String(format: "%.1f MP", mp)
    }

    var formattedDateLine: String {
        guard let date = creationDate else { return "Unknown Date" }
        return PhotoDateFormatters.headerString(for: date)
    }

    var formattedDayTitle: String {
        guard let date = creationDate else { return "Undated" }
        return PhotoDateFormatters.dayString(for: date)
    }

    var formattedTimeOnly: String {
        guard let date = creationDate else { return "" }
        return PhotoDateFormatters.timeString(for: date)
    }

    var activeBadgeLabels: [(label: String, symbol: String)] {
        var list: [(String, String)] = []
        if isLivePhoto { list.append(("LIVE", "livephoto")) }
        if isHDR { list.append(("HDR", "sparkles")) }
        if isDepthEffect { list.append(("Portrait", "f.cursive.circle")) }
        if isPanorama { list.append(("Pano", "pano")) }
        if isScreenshot { list.append(("Screenshot", "camera.viewfinder")) }
        return list
    }
}

enum PhotoDateFormatters {
    private static let lock = NSLock()

    private static let headerFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("EEEEMMMMdYYYY")
        return formatter
    }()

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter
    }()

    static func headerString(for date: Date) -> String {
        lock.lock()
        defer { lock.unlock() }
        return headerFormatter.string(from: date)
    }

    static func dayString(for date: Date) -> String {
        lock.lock()
        defer { lock.unlock() }
        return dayFormatter.string(from: date)
    }

    static func timeString(for date: Date) -> String {
        lock.lock()
        defer { lock.unlock() }
        return timeFormatter.string(from: date)
    }
}

enum RandomDeckSampler {
    /// Samples up to `batchSize` distinct random indices in `0..<totalCount` excluding `excludedIndices`.
    /// Uses O(batchSize) rejection sampling on large libraries so 100k+ photo libraries never allocate an O(N) index buffer.
    static func sampleIndices<R: RandomNumberGenerator>(
        totalCount: Int,
        batchSize: Int,
        excludedIndices: Set<Int> = [],
        using rng: inout R
    ) -> [Int] {
        guard totalCount > 0, batchSize > 0 else { return [] }

        let validExcludedCount = excludedIndices.reduce(into: 0) { count, idx in
            if idx >= 0 && idx < totalCount { count += 1 }
        }
        let availableCount = totalCount - validExcludedCount
        guard availableCount > 0 else { return [] }

        let target = min(batchSize, availableCount)

        // Fast sparse rejection path when plenty of unreviewed photos remain
        if target * 3 <= availableCount && validExcludedCount * 2 < totalCount {
            var pickedSet = Set<Int>(minimumCapacity: target * 2)
            var result: [Int] = []
            result.reserveCapacity(target)
            while result.count < target {
                let candidate = Int.random(in: 0..<totalCount, using: &rng)
                if !excludedIndices.contains(candidate) && pickedSet.insert(candidate).inserted {
                    result.append(candidate)
                }
            }
            return result
        }

        // Exact partial Fisher-Yates shuffle when library is small or nearly exhausted
        var pool: [Int] = []
        pool.reserveCapacity(availableCount)
        for index in 0..<totalCount where !excludedIndices.contains(index) {
            pool.append(index)
        }
        for i in 0..<target {
            let j = Int.random(in: i..<pool.count, using: &rng)
            if i != j {
                pool.swapAt(i, j)
            }
        }
        return Array(pool.prefix(target))
    }

    static func sampleIndices(
        totalCount: Int,
        batchSize: Int,
        excludedIndices: Set<Int> = []
    ) -> [Int] {
        var rng = SystemRandomNumberGenerator()
        return sampleIndices(
            totalCount: totalCount,
            batchSize: batchSize,
            excludedIndices: excludedIndices,
            using: &rng
        )
    }
}

struct TimelineDayGroup: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let items: [PhotoItem]
}

enum TimelineNeighborhood {
    static func windowRange(around index: Int, totalCount: Int, radius: Int) -> Range<Int> {
        guard totalCount > 0, radius >= 0 else { return 0..<0 }
        let clamped = min(max(0, index), totalCount - 1)
        let lower = max(0, clamped - radius)
        let upper = min(totalCount, clamped + radius + 1)
        return lower..<upper
    }

    static func sameMomentSummary(
        anchor: PhotoItem,
        neighbors: [PhotoItem],
        windowSeconds: TimeInterval = 120
    ) -> String? {
        guard let anchorDate = anchor.creationDate else { return nil }
        let clusterCount = neighbors.filter { item in
            guard let date = item.creationDate else { return false }
            return abs(date.timeIntervalSince(anchorDate)) <= windowSeconds
        }.count
        guard clusterCount >= 2 else { return nil }
        let minutes = max(1, Int((windowSeconds / 60.0).rounded()))
        return "\(clusterCount) shots within \(minutes) min"
    }

    static func sameDayCount(anchor: PhotoItem, neighbors: [PhotoItem], calendar: Calendar = .current) -> Int {
        guard let anchorDate = anchor.creationDate else { return 1 }
        return max(1, neighbors.filter { item in
            guard let date = item.creationDate else { return false }
            return calendar.isDate(date, inSameDayAs: anchorDate)
        }.count)
    }

    static func relativeDeltaText(from anchorDate: Date?, to itemDate: Date?) -> String {
        guard let anchorDate, let itemDate else { return "" }
        let delta = itemDate.timeIntervalSince(anchorDate)
        let absSeconds = abs(delta)
        if absSeconds < 0.5 {
            return "Selected"
        }
        let sign = delta < 0 ? "−" : "+"
        if absSeconds < 60 {
            return "\(sign)\(Int(absSeconds.rounded()))s"
        } else if absSeconds < 3600 {
            return "\(sign)\(Int((absSeconds / 60.0).rounded()))m"
        } else if absSeconds < 86_400 {
            return "\(sign)\(Int((absSeconds / 3600.0).rounded()))h"
        } else {
            return "\(sign)\(Int((absSeconds / 86_400.0).rounded()))d"
        }
    }

    static func groupByDay(_ items: [PhotoItem], calendar: Calendar = .current) -> [TimelineDayGroup] {
        var groups: [TimelineDayGroup] = []
        var currentKey: String?
        var currentTitle = ""
        var bucket: [PhotoItem] = []

        for item in items {
            let key: String
            let title: String
            if let date = item.creationDate {
                let comps = calendar.dateComponents([.year, .month, .day], from: date)
                key = "\(comps.year ?? 0)-\(comps.month ?? 0)-\(comps.day ?? 0)"
                title = item.formattedDayTitle
            } else {
                key = "undated"
                title = "Undated"
            }

            if key != currentKey {
                if let existingKey = currentKey, !bucket.isEmpty {
                    groups.append(TimelineDayGroup(id: existingKey, title: currentTitle, items: bucket))
                }
                currentKey = key
                currentTitle = title
                bucket = [item]
            } else {
                bucket.append(item)
            }
        }

        if let existingKey = currentKey, !bucket.isEmpty {
            groups.append(TimelineDayGroup(id: existingKey, title: currentTitle, items: bucket))
        }

        return groups
    }
}

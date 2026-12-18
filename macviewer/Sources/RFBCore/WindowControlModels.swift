import CoreGraphics
import Foundation

// MARK: - Semantic Window Control Wire Models (MacViewer 1.5.0 Focus Controls)

public enum WindowControlCategory: String, Codable, Equatable, Hashable, Sendable {
    case windowChrome
    case dialog
    case toggle
    case toolbar
    case action
}

public struct WindowControlInfo: Codable, Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let role: String
    public let category: WindowControlCategory
    public let bounds: CGRect
    public let isPrimary: Bool
    public let isDestructive: Bool
    public let isEnabled: Bool
    public let boolValue: Bool?

    public init(
        id: String,
        title: String,
        role: String,
        category: WindowControlCategory,
        bounds: CGRect,
        isPrimary: Bool = false,
        isDestructive: Bool = false,
        isEnabled: Bool = true,
        boolValue: Bool? = nil
    ) {
        self.id = id
        self.title = title
        self.role = role
        self.category = category
        self.bounds = bounds
        self.isPrimary = isPrimary
        self.isDestructive = isDestructive
        self.isEnabled = isEnabled
        self.boolValue = boolValue
    }

    public var isSyntheticFallback: Bool {
        id.hasPrefix("synthetic:")
    }

    public var compactLabel: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count <= 20 { return trimmed }
        return String(trimmed.prefix(19)) + "…"
    }
}

public struct WindowControlsResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let windowID: UInt32
    public let appName: String
    public let title: String
    public let windowBounds: CGRect
    public let hasBlockingDialog: Bool
    public let controls: [WindowControlInfo]
    public let message: String?

    public init(
        ok: Bool,
        windowID: UInt32,
        appName: String,
        title: String,
        windowBounds: CGRect = .zero,
        hasBlockingDialog: Bool = false,
        controls: [WindowControlInfo] = [],
        message: String? = nil
    ) {
        self.ok = ok
        self.windowID = windowID
        self.appName = appName
        self.title = title
        self.windowBounds = windowBounds
        self.hasBlockingDialog = hasBlockingDialog
        self.controls = controls
        self.message = message
    }
}

public struct WindowControlActionRequest: Codable, Equatable, Sendable {
    public let controlID: String

    public init(controlID: String) {
        self.controlID = controlID
    }
}

public struct WindowControlActionResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let windowID: UInt32
    public let controlID: String
    public let usedFallbackClick: Bool
    public let message: String?

    public init(
        ok: Bool,
        windowID: UInt32,
        controlID: String,
        usedFallbackClick: Bool = false,
        message: String? = nil
    ) {
        self.ok = ok
        self.windowID = windowID
        self.controlID = controlID
        self.usedFallbackClick = usedFallbackClick
        self.message = message
    }
}

// MARK: - Control Ranking & Overlay Layout Engine

public struct FloatingControlPlacement: Equatable, Sendable {
    public let control: WindowControlInfo
    public let center: CGPoint
    public let pillSize: CGSize

    public init(control: WindowControlInfo, center: CGPoint, pillSize: CGSize) {
        self.control = control
        self.center = center
        self.pillSize = pillSize
    }
}

public enum WindowControlRanker {
    private static let destructiveKeywords: [String] = [
        "close", "delete", "remove", "quit", "don't save", "dont save", "discard", "force quit", "erase", "trash"
    ]

    public static func isDestructiveLabel(_ label: String) -> Bool {
        let lower = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return destructiveKeywords.contains { lower == $0 || lower.hasPrefix($0 + " ") }
    }

    /// Cleans, deduplicates, and sorts raw extracted controls by mobile usefulness:
    /// 1. Blocking dialog buttons (primary CTA first)
    /// 2. Window chrome (Close -> Min -> Fit)
    /// 3. Interactive toggles / switches
    /// 4. Top toolbar & primary actions
    public static func rank(_ rawControls: [WindowControlInfo], maxTotal: Int = 40) -> [WindowControlInfo] {
        var seen = Set<String>()
        var cleaned: [WindowControlInfo] = []

        for item in rawControls {
            let trimmedTitle = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedTitle.isEmpty, item.isEnabled else { continue }
            // Deduplicate identical label+category pairs that sit near each other (common in Electron/WebKit)
            let bucketX = Int((item.bounds.midX / 24.0).rounded())
            let bucketY = Int((item.bounds.midY / 24.0).rounded())
            let dedupKey = "\(item.category.rawValue)|\(trimmedTitle.lowercased())|\(bucketX)|\(bucketY)"
            guard seen.insert(dedupKey).inserted else { continue }
            cleaned.append(item)
        }

        let sorted = cleaned.sorted { a, b in
            let pa = priorityScore(a)
            let pb = priorityScore(b)
            if pa != pb { return pa > pb }
            if abs(a.bounds.minY - b.bounds.minY) > 10 {
                return a.bounds.minY < b.bounds.minY
            }
            return a.bounds.minX < b.bounds.minX
        }
        return Array(sorted.prefix(maxTotal))
    }

    /// Compact thumb-zone rail ordering: always leads with Window Chrome (Close, Min, Fit)
    /// followed by blocking dialog actions or top contextual controls (capped so it never floods).
    public static func railControls(from controls: [WindowControlInfo], maxDynamic: Int = 5) -> [WindowControlInfo] {
        let chromeOrder = ["chrome:close", "synthetic:close", "chrome:minimize", "synthetic:minimize", "chrome:zoom"]
        let chrome = chromeOrder.compactMap { id in controls.first(where: { $0.id == id }) }
        let chromeIDs = Set(chrome.map(\.id))

        let dynamic = controls
            .filter { !chromeIDs.contains($0.id) && $0.category != .windowChrome }
            .sorted { priorityScore($0) > priorityScore($1) }
            .prefix(maxDynamic)

        return chrome + dynamic
    }

    /// Picks the top controls for on-window floating pills (always keeping Close + active dialog CTAs).
    public static func overlayControls(from controls: [WindowControlInfo], maxCount: Int = 7) -> [WindowControlInfo] {
        let withBounds = controls.filter { $0.bounds.width > 1 && $0.bounds.height > 1 }
        var picked: [WindowControlInfo] = []
        var pickedIDs = Set<String>()

        func take(_ item: WindowControlInfo) {
            guard picked.count < maxCount, pickedIDs.insert(item.id).inserted else { return }
            picked.append(item)
        }

        // 1. Always surface Close + Minimize + Zoom if visible
        for id in ["chrome:close", "chrome:minimize", "chrome:zoom"] {
            if let match = withBounds.first(where: { $0.id == id }) {
                take(match)
            }
        }
        // 2. Surface all blocking dialog buttons next
        for item in withBounds where item.category == .dialog {
            take(item)
        }
        // 3. Fill remaining slots with top-ranked toggles, toolbar, and primary actions
        for item in withBounds.sorted(by: { priorityScore($0) > priorityScore($1) }) {
            take(item)
        }
        return picked
    }

    /// Projects floating pills into safe viewport coordinates and nudges colliding pills apart
    /// so every pill stays >= 36pt tall and never overlaps another pill on a 6-inch iPhone.
    public static func layoutOverlayPills(
        items: [(control: WindowControlInfo, anchor: CGPoint)],
        safeRect: CGRect
    ) -> [FloatingControlPlacement] {
        guard !items.isEmpty, safeRect.width > 80, safeRect.height > 80 else { return [] }

        var placedRects: [CGRect] = []
        var placements: [FloatingControlPlacement] = []

        for (control, rawAnchor) in items {
            let labelLen = min(18, max(3, control.compactLabel.count))
            let width = CGFloat(max(54, min(168, labelLen * 8 + 34)))
            let height: CGFloat = 36

            let minX = safeRect.minX + width * 0.5 + 4
            let maxX = max(minX, safeRect.maxX - width * 0.5 - 4)
            let minY = safeRect.minY + height * 0.5 + 4
            let maxY = max(minY, safeRect.maxY - height * 0.5 - 4)

            var center = CGPoint(
                x: min(maxX, max(minX, rawAnchor.x)),
                y: min(maxY, max(minY, rawAnchor.y))
            )

            // Resolve collisions with previously placed pills by nudging horizontally then vertically
            let pad: CGFloat = 6
            for _ in 0..<12 {
                let candidate = CGRect(
                    x: center.x - width * 0.5 - pad * 0.5,
                    y: center.y - height * 0.5 - pad * 0.5,
                    width: width + pad,
                    height: height + pad
                )
                guard let hit = placedRects.first(where: { $0.intersects(candidate) }) else {
                    break
                }
                // Try pushing to the right of the overlapping pill first if it fits; otherwise push down
                let rightCandidateX = hit.maxX + width * 0.5 + pad
                if rightCandidateX <= maxX {
                    center.x = rightCandidateX
                } else {
                    let downCandidateY = hit.maxY + height * 0.5 + pad
                    if downCandidateY <= maxY {
                        center.y = downCandidateY
                    } else {
                        center.y = max(minY, hit.minY - height * 0.5 - pad)
                    }
                }
            }

            let finalRect = CGRect(
                x: center.x - width * 0.5,
                y: center.y - height * 0.5,
                width: width,
                height: height
            )
            placedRects.append(finalRect)
            placements.append(FloatingControlPlacement(control: control, center: center, pillSize: CGSize(width: width, height: height)))
        }

        return placements
    }

    private static func priorityScore(_ c: WindowControlInfo) -> Int {
        var score = 0
        switch c.category {
        case .dialog:
            score += 400
            if c.isPrimary { score += 60 }
        case .windowChrome:
            score += 300
            if c.id == "chrome:close" || c.id == "synthetic:close" { score += 40 }
            else if c.id == "chrome:minimize" || c.id == "synthetic:minimize" { score += 20 }
        case .toggle:
            score += 220
        case .toolbar:
            score += 180
        case .action:
            score += 140
        }
        if c.isPrimary { score += 35 }
        if c.isDestructive && c.category != .windowChrome { score += 10 }
        // Prefer concise, clear button labels over long sentences
        if c.title.count <= 18 { score += 15 }
        return score
    }
}

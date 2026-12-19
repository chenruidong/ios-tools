import Foundation
import SwiftUI

@MainActor
final class EndpointStore: ObservableObject {
    @Published private(set) var endpoints: [DashboardEndpoint] = []
    @Published var linkOpenBehavior: LinkOpenBehavior = .inAppSafari {
        didSet { persistPreferences() }
    }
    @Published var connectionMode: ConnectionMode = .auto {
        didSet { persistPreferences() }
    }

    private let defaults: UserDefaults?
    private let endpointsKey = "dashboard.endpoints.v1"
    private let linkBehaviorKey = "dashboard.linkOpenBehavior.v1"
    private let connectionModeKey = "dashboard.connectionMode.v1"
    private var isLoading = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        load()
    }

    /// Ephemeral store for previews, tests, or launch-argument demo states (never touches `UserDefaults`).
    init(ephemeralEndpoints: [DashboardEndpoint], linkOpenBehavior: LinkOpenBehavior = .inAppSafari, connectionMode: ConnectionMode = .auto) {
        self.defaults = nil
        self.endpoints = ephemeralEndpoints
        self.linkOpenBehavior = linkOpenBehavior
        self.connectionMode = connectionMode
    }

    var defaultEndpoint: DashboardEndpoint? {
        endpoints.first
    }

    func endpoint(withID id: UUID) -> DashboardEndpoint? {
        endpoints.first { $0.id == id }
    }

    func isDefault(_ endpoint: DashboardEndpoint) -> Bool {
        endpoints.first?.id == endpoint.id
    }

    @discardableResult
    func add(name: String, rawURL: String) throws -> DashboardEndpoint {
        let normalized = try EndpointURLNormalizer.normalize(rawURL)
        if let existing = endpoints.first(where: { $0.urlString.caseInsensitiveCompare(normalized) == .orderedSame }) {
            let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedName.isEmpty && trimmedName != existing.name {
                try update(id: existing.id, name: trimmedName, rawURL: normalized)
                return endpoint(withID: existing.id) ?? existing
            }
            return existing
        }
        let item = DashboardEndpoint(name: name, urlString: normalized)
        endpoints.append(item)
        persistEndpoints()
        return item
    }

    @discardableResult
    func addBulk(_ rawText: String) -> (added: [DashboardEndpoint], duplicatesSkipped: Int, invalidLines: [String]) {
        let parsed = EndpointURLNormalizer.parseBulkInput(rawText)
        var added: [DashboardEndpoint] = []
        var skipped = 0

        for entry in parsed.valid {
            if endpoints.contains(where: { $0.urlString.caseInsensitiveCompare(entry.normalizedURL) == .orderedSame }) {
                skipped += 1
                continue
            }
            let item = DashboardEndpoint(name: entry.name, urlString: entry.normalizedURL)
            endpoints.append(item)
            added.append(item)
        }
        if !added.isEmpty {
            persistEndpoints()
        }
        return (added, skipped, parsed.invalidLines)
    }

    func update(id: UUID, name: String, rawURL: String) throws {
        guard let index = endpoints.firstIndex(where: { $0.id == id }) else { return }
        let normalized = try EndpointURLNormalizer.normalize(rawURL)
        endpoints[index].name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        endpoints[index].urlString = normalized
        persistEndpoints()
    }

    func delete(at offsets: IndexSet) {
        let removedIDs = Set(offsets.map { endpoints[$0].id })
        endpoints.remove(atOffsets: offsets)
        reconcileManualMode(removedIDs: removedIDs)
        persistEndpoints()
    }

    func delete(id: UUID) {
        guard let index = endpoints.firstIndex(where: { $0.id == id }) else { return }
        endpoints.remove(at: index)
        reconcileManualMode(removedIDs: [id])
        persistEndpoints()
    }

    func move(from source: IndexSet, to destination: Int) {
        endpoints.move(fromOffsets: source, toOffset: destination)
        persistEndpoints()
    }

    func makeDefault(id: UUID) {
        guard let index = endpoints.firstIndex(where: { $0.id == id }), index > 0 else { return }
        let item = endpoints.remove(at: index)
        endpoints.insert(item, at: 0)
        persistEndpoints()
    }

    private func reconcileManualMode(removedIDs: Set<UUID>) {
        if case .manual(let id) = connectionMode, removedIDs.contains(id) {
            connectionMode = .auto
        }
    }

    private func load() {
        guard let defaults else { return }
        isLoading = true
        defer { isLoading = false }

        if let data = defaults.data(forKey: endpointsKey),
           let decoded = try? JSONDecoder().decode([DashboardEndpoint].self, from: data) {
            endpoints = decoded
        }

        if let rawBehavior = defaults.string(forKey: linkBehaviorKey),
           let behavior = LinkOpenBehavior(rawValue: rawBehavior) {
            linkOpenBehavior = behavior
        }

        if let modeData = defaults.data(forKey: connectionModeKey),
           let decodedMode = try? JSONDecoder().decode(ConnectionMode.self, from: modeData) {
            if case .manual(let id) = decodedMode, !endpoints.contains(where: { $0.id == id }) {
                connectionMode = .auto
            } else {
                connectionMode = decodedMode
            }
        }
    }

    private func persistEndpoints() {
        guard !isLoading, let defaults else { return }
        if let data = try? JSONEncoder().encode(endpoints) {
            defaults.set(data, forKey: endpointsKey)
        }
    }

    private func persistPreferences() {
        guard !isLoading, let defaults else { return }
        defaults.set(linkOpenBehavior.rawValue, forKey: linkBehaviorKey)
        if let modeData = try? JSONEncoder().encode(connectionMode) {
            defaults.set(modeData, forKey: connectionModeKey)
        }
    }
}

import Combine
import Foundation
import SwiftUI

enum DashboardPhase: Equatable {
    case empty
    case probing(attempting: DashboardEndpoint?)
    case connected(endpoint: DashboardEndpoint, isFallback: Bool, failedAttempts: [ProbeAttempt])
    case allOffline(attempts: [ProbeAttempt])
}

struct WebLoadError: Equatable {
    let endpoint: DashboardEndpoint
    let message: String
}

enum WebCommand: Equatable {
    case loadURL(URL, token: UUID)
    case loadHTML(String, baseURL: URL?, token: UUID)
    case reload(token: UUID)
    case goBack(token: UUID)
}

@MainActor
final class DashboardController: ObservableObject {
    let store: EndpointStore
    private let prober: DashboardProbing

    @Published private(set) var phase: DashboardPhase = .empty
    @Published private(set) var activeEndpoint: DashboardEndpoint?
    @Published private(set) var endpointStatuses: [UUID: ProbeOutcome] = [:]
    @Published private(set) var isCheckingStatuses = false
    @Published var bannerMessage: String?
    @Published var webError: WebLoadError?
    @Published var presentedSafariURL: URL?
    @Published var isShowingSettings = false

    // WebView observed state
    @Published var isLoadingPage = false
    @Published var estimatedProgress: Double = 0
    @Published var canGoBack = false
    @Published var pageTitle: String = ""
    @Published private(set) var pendingCommand: WebCommand?

    private var connectTask: Task<Void, Never>?
    private var statusTask: Task<Void, Never>?
    private var autoFailoverAttemptedIDs = Set<UUID>()
    private var storeCancellable: AnyCancellable?
    private let isDemoMode: Bool

    init(store: EndpointStore, prober: DashboardProbing = URLSessionDashboardProber(), isDemoMode: Bool = false) {
        self.store = store
        self.prober = prober
        self.isDemoMode = isDemoMode
        self.phase = store.endpoints.isEmpty ? .empty : .probing(attempting: store.defaultEndpoint)
        self.storeCancellable = store.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }

    var endpoints: [DashboardEndpoint] {
        store.endpoints
    }

    var connectionMode: ConnectionMode {
        store.connectionMode
    }

    var isUsingFallback: Bool {
        if case .connected(_, let isFallback, _) = phase {
            return isFallback
        }
        return false
    }

    var hasOtherEndpoints: Bool {
        endpoints.count > 1
    }

    /// Starts initial connection respecting saved mode (Auto or Manual).
    func start() {
        guard !isDemoMode else { return }
        guard !endpoints.isEmpty else {
            cancelConnect()
            activeEndpoint = nil
            bannerMessage = nil
            webError = nil
            phase = .empty
            return
        }

        if case .manual(let id) = store.connectionMode, let target = store.endpoint(withID: id) {
            connectManual(endpoint: target)
        } else {
            connectAuto()
        }
    }

    /// Probes configured Macs in priority order (index 0 first) and loads the first healthy one.
    func connectAuto(excluding excludedIDs: Set<UUID> = []) {
        cancelConnect()
        webError = nil
        bannerMessage = nil
        store.connectionMode = .auto

        let ordered = endpoints
        guard !ordered.isEmpty else {
            activeEndpoint = nil
            phase = .empty
            return
        }

        let candidates = ordered.filter { !excludedIDs.contains($0.id) }
        guard !candidates.isEmpty else {
            let attempts = ordered.map { ep in
                ProbeAttempt(endpoint: ep, outcome: endpointStatuses[ep.id] ?? .unreachable(reason: "Offline"))
            }
            activeEndpoint = nil
            phase = .allOffline(attempts: attempts)
            return
        }

        autoFailoverAttemptedIDs = excludedIDs
        phase = .probing(attempting: candidates.first)

        connectTask = Task { [weak self] in
            guard let self else { return }
            var failures: [ProbeAttempt] = []

            for endpoint in candidates {
                if Task.isCancelled { return }
                self.phase = .probing(attempting: endpoint)
                let outcome = await self.prober.probe(endpoint: endpoint)
                if Task.isCancelled { return }
                self.endpointStatuses[endpoint.id] = outcome

                if outcome.isHealthy {
                    let isFallback = endpoint.id != ordered.first?.id
                    self.activeEndpoint = endpoint
                    self.webError = nil
                    self.phase = .connected(endpoint: endpoint, isFallback: isFallback, failedAttempts: failures)
                    if isFallback, let defaultName = ordered.first?.displayName {
                        self.bannerMessage = "\(defaultName) offline · Connected to \(endpoint.displayName)"
                    } else {
                        self.bannerMessage = nil
                    }
                    if let url = endpoint.url {
                        self.pendingCommand = .loadURL(url, token: UUID())
                    }
                    return
                } else {
                    failures.append(ProbeAttempt(endpoint: endpoint, outcome: outcome))
                }
            }

            if Task.isCancelled { return }
            // Include any excluded endpoints in the offline summary so the user sees every Mac's state.
            let allAttempts: [ProbeAttempt] = ordered.map { ep in
                if let failed = failures.first(where: { $0.endpoint.id == ep.id }) {
                    return failed
                }
                return ProbeAttempt(endpoint: ep, outcome: self.endpointStatuses[ep.id] ?? .unreachable(reason: "Offline"))
            }
            self.activeEndpoint = nil
            self.bannerMessage = nil
            self.phase = .allOffline(attempts: allAttempts)
        }
    }

    /// Immediately loads the chosen Mac, remembering manual selection.
    func connectManual(endpoint: DashboardEndpoint) {
        cancelConnect()
        webError = nil
        bannerMessage = nil
        autoFailoverAttemptedIDs.removeAll()
        store.connectionMode = .manual(endpoint.id)
        activeEndpoint = endpoint
        phase = .connected(endpoint: endpoint, isFallback: false, failedAttempts: [])

        if let url = endpoint.url {
            pendingCommand = .loadURL(url, token: UUID())
        }

        // Update this endpoint's status dot asynchronously without blocking load.
        connectTask = Task { [weak self] in
            guard let self else { return }
            let outcome = await self.prober.probe(endpoint: endpoint)
            if Task.isCancelled { return }
            self.endpointStatuses[endpoint.id] = outcome
        }
    }

    func reload() {
        if case .allOffline = phase {
            connectAuto()
            return
        }
        if webError != nil, let activeEndpoint, let url = activeEndpoint.url {
            webError = nil
            pendingCommand = .loadURL(url, token: UUID())
            return
        }
        pendingCommand = .reload(token: UUID())
    }

    func goBack() {
        pendingCommand = .goBack(token: UUID())
    }

    func dismissBanner() {
        bannerMessage = nil
    }

    /// Handles a main-frame network or 5xx error reported by `WKWebView`.
    func handleWebNavigationError(_ message: String) {
        guard !isDemoMode, let current = activeEndpoint else { return }
        endpointStatuses[current.id] = .unreachable(reason: message)

        if store.connectionMode.isAuto && endpoints.count > 1 && !autoFailoverAttemptedIDs.contains(current.id) {
            var excluded = autoFailoverAttemptedIDs
            excluded.insert(current.id)
            connectAuto(excluding: excluded)
        } else {
            webError = WebLoadError(endpoint: current, message: message)
        }
    }

    /// Manually triggered failover from the current endpoint to the next responsive Mac.
    func failoverFromCurrent() {
        guard let current = activeEndpoint else {
            connectAuto()
            return
        }
        connectAuto(excluding: [current.id])
    }

    /// Called when the user finishes editing endpoints in Onboarding or Settings.
    func handleEndpointsChanged() {
        guard !isDemoMode else { return }
        let validIDs = Set(endpoints.map(\.id))
        endpointStatuses = endpointStatuses.filter { validIDs.contains($0.key) }

        if endpoints.isEmpty {
            cancelConnect()
            activeEndpoint = nil
            bannerMessage = nil
            webError = nil
            phase = .empty
            return
        }

        // If the currently active endpoint was removed or we were empty/offline, reconnect cleanly.
        if let active = activeEndpoint, !validIDs.contains(active.id) {
            start()
            return
        }
        if case .empty = phase {
            start()
            return
        }
        if case .allOffline = phase {
            start()
            return
        }
        // If user edited the URL of the active endpoint, reload it.
        if let active = activeEndpoint,
           let updated = store.endpoint(withID: active.id),
           updated.urlString != active.urlString {
            activeEndpoint = updated
            if let url = updated.url {
                pendingCommand = .loadURL(url, token: UUID())
            }
        }
        // Update fallback banner if default changed while in auto mode.
        if store.connectionMode.isAuto,
           let active = activeEndpoint,
           let first = endpoints.first {
            if active.id == first.id {
                bannerMessage = nil
                if case .connected(_, true, let failures) = phase {
                    phase = .connected(endpoint: active, isFallback: false, failedAttempts: failures)
                }
            }
        }
    }

    func handleSceneDidBecomeActive() {
        guard !isDemoMode else { return }
        if case .allOffline = phase, !endpoints.isEmpty {
            connectAuto()
        }
    }

    /// Probes every configured endpoint concurrently so the user can see live status in the menu or Settings.
    func refreshAllStatuses() {
        statusTask?.cancel()
        let snapshot = endpoints
        guard !snapshot.isEmpty else { return }
        isCheckingStatuses = true

        statusTask = Task { [weak self] in
            guard let self else { return }
            let prober = self.prober
            let results: [(UUID, ProbeOutcome)] = await withTaskGroup(of: (UUID, ProbeOutcome).self) { group in
                for ep in snapshot {
                    group.addTask {
                        let outcome = await prober.probe(endpoint: ep)
                        return (ep.id, outcome)
                    }
                }
                var collected: [(UUID, ProbeOutcome)] = []
                for await pair in group {
                    collected.append(pair)
                }
                return collected
            }
            if Task.isCancelled { return }
            for (id, outcome) in results {
                self.endpointStatuses[id] = outcome
            }
            self.isCheckingStatuses = false
        }
    }

    func openExternalURL(_ url: URL) {
        let scheme = url.scheme?.lowercased()
        let isWebURL = scheme == "http" || scheme == "https"
        if isWebURL && store.linkOpenBehavior == .inAppSafari {
            presentedSafariURL = url
        } else {
            UIApplication.shared.open(url)
        }
    }

    private func cancelConnect() {
        connectTask?.cancel()
        connectTask = nil
    }

    // MARK: - Synthetic demo states for visual verification (no real tailnet URLs)

    static func makeForCurrentProcess() -> DashboardController {
        let args = Set(ProcessInfo.processInfo.arguments)
        if args.contains("-DemoEmpty") {
            let store = EndpointStore(ephemeralEndpoints: [])
            return DashboardController(store: store, isDemoMode: true)
        }
        if args.contains("-DemoConnected") || args.contains("-DemoFallback") || args.contains("-DemoOffline") || args.contains("-DemoSettings") {
            let primary = DashboardEndpoint(name: "Mac Mini", urlString: "https://mac-a.example.test")
            let secondary = DashboardEndpoint(name: "iMac", urlString: "https://mac-b.example.test")
            let store = EndpointStore(ephemeralEndpoints: [primary, secondary])
            let controller = DashboardController(store: store, isDemoMode: true)

            if args.contains("-DemoOffline") {
                let attempts = [
                    ProbeAttempt(endpoint: primary, outcome: .unreachable(reason: "Timed out")),
                    ProbeAttempt(endpoint: secondary, outcome: .unreachable(reason: "Host unreachable")),
                ]
                controller.endpointStatuses = [
                    primary.id: attempts[0].outcome,
                    secondary.id: attempts[1].outcome,
                ]
                controller.phase = .allOffline(attempts: attempts)
            } else if args.contains("-DemoFallback") {
                let fail = ProbeAttempt(endpoint: primary, outcome: .unreachable(reason: "Timed out"))
                controller.endpointStatuses = [
                    primary.id: fail.outcome,
                    secondary.id: .healthy(latencyMs: 38),
                ]
                controller.activeEndpoint = secondary
                controller.phase = .connected(endpoint: secondary, isFallback: true, failedAttempts: [fail])
                controller.bannerMessage = "Mac Mini offline · Connected to iMac"
                controller.pendingCommand = .loadHTML(Self.demoHTML(hostLabel: "iMac"), baseURL: secondary.url, token: UUID())
            } else {
                controller.endpointStatuses = [
                    primary.id: .healthy(latencyMs: 24),
                    secondary.id: .healthy(latencyMs: 41),
                ]
                controller.activeEndpoint = primary
                controller.phase = .connected(endpoint: primary, isFallback: false, failedAttempts: [])
                controller.pendingCommand = .loadHTML(Self.demoHTML(hostLabel: "Mac Mini"), baseURL: primary.url, token: UUID())
                if args.contains("-DemoSettings") {
                    controller.isShowingSettings = true
                }
            }
            return controller
        }

        return DashboardController(store: EndpointStore())
    }

    private static func demoHTML(hostLabel: String) -> String {
        """
        <!doctype html>
        <html>
        <head>
        <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
        <style>
          :root { --bg: #f6f7f9; --card: #fff; --text: #1b1f24; --muted: #5b6470; --line: #e2e5ea; --up: #2f9e44; --idle: #8a929c; --link: #1f5fbf; }
          @media (prefers-color-scheme: dark) {
            :root { --bg: #121418; --card: #1a1d23; --text: #e6e8eb; --muted: #a0a8b3; --line: #2a2f37; --up: #51cf66; --idle: #737b86; --link: #7fb0ff; }
          }
          body { margin: 0; padding: 16px; background: var(--bg); color: var(--text); font: 15px/1.45 -apple-system, system-ui, sans-serif; }
          header { display: flex; justify-content: space-between; align-items: baseline; margin-bottom: 14px; }
          h1 { margin: 0; font-size: 20px; }
          .sub { color: var(--muted); font-size: 13px; }
          .grid { display: grid; gap: 12px; }
          .card { background: var(--card); border: 1px solid var(--line); border-radius: 12px; padding: 14px; }
          .row { display: flex; justify-content: space-between; align-items: center; gap: 8px; }
          .title { font-weight: 600; font-size: 16px; color: var(--link); }
          .pill { font-size: 12px; font-weight: 600; padding: 2px 8px; border-radius: 99px; color: #fff; background: var(--up); }
          .pill.idle { background: var(--idle); }
          .desc { color: var(--muted); font-size: 13.5px; margin-top: 6px; }
          .meta { color: var(--muted); font-size: 12px; margin-top: 8px; font-family: ui-monospace, Menlo, monospace; }
        </style>
        </head>
        <body>
          <header>
            <h1>Apps Dashboard</h1>
            <span class="sub">Served by \(hostLabel)</span>
          </header>
          <div class="grid">
            <div class="card">
              <div class="row"><span class="title">Result Viewer</span><span class="pill">up</span></div>
              <div class="desc">Interactive browser for experiment outputs and figures.</div>
              <div class="meta">\(hostLabel) · :8766</div>
            </div>
            <div class="card">
              <div class="row"><span class="title">Track Atlas</span><span class="pill">up</span></div>
              <div class="desc">Spatial map and timeline archive viewer.</div>
              <div class="meta">\(hostLabel) · :8765</div>
            </div>
            <div class="card">
              <div class="row"><span class="title">Work in Focus</span><span class="pill idle">idle</span></div>
              <div class="desc">On-demand daily focus and session tracker.</div>
              <div class="meta">Peer Mac · :9876</div>
            </div>
          </div>
        </body>
        </html>
        """
    }
}

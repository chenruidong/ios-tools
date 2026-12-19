import XCTest
@testable import Dashboard

private final class MockURLProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
    nonisolated(unsafe) static var recordedRequests: [URLRequest] = []
    private static let lock = NSLock()

    static func reset() {
        lock.lock()
        recordedRequests = []
        handler = nil
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        Self.recordedRequests.append(request)
        let currentHandler = Self.handler
        Self.lock.unlock()

        guard let currentHandler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }

        do {
            let (response, data) = try currentHandler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private final class StubProber: DashboardProbing, @unchecked Sendable {
    let outcomes: [String: ProbeOutcome]
    private let lock = NSLock()
    private(set) var probedURLs: [String] = []

    init(outcomes: [String: ProbeOutcome]) {
        self.outcomes = outcomes
    }

    func probe(endpoint: DashboardEndpoint) async -> ProbeOutcome {
        lock.lock()
        probedURLs.append(endpoint.urlString)
        lock.unlock()
        return outcomes[endpoint.urlString] ?? .unreachable(reason: "Timed out")
    }
}

final class DashboardTests: XCTestCase {
    override func tearDown() {
        MockURLProtocol.reset()
        super.tearDown()
    }

    // MARK: - URL Normalization & Health URL

    func testURLNormalizationHandlesBareHostsSchemesAndSlashes() throws {
        XCTAssertEqual(
            try EndpointURLNormalizer.normalize("  mac-a.example.ts.net/  "),
            "https://mac-a.example.ts.net"
        )
        XCTAssertEqual(
            try EndpointURLNormalizer.normalize("HTTPS://MAC-B.Example.TS.NET:443///"),
            "https://mac-b.example.ts.net"
        )
        XCTAssertEqual(
            try EndpointURLNormalizer.normalize("https://mac-b.example.ts.net:8797/"),
            "https://mac-b.example.ts.net:8797"
        )
        XCTAssertEqual(
            try EndpointURLNormalizer.normalize("http://localhost:8790/"),
            "http://localhost:8790"
        )
        XCTAssertEqual(
            try EndpointURLNormalizer.normalize("<https://mac-c.example.test/dash/#section>"),
            "https://mac-c.example.test/dash"
        )
    }

    func testURLNormalizationRejectsInvalidAndUnsupportedSchemes() {
        XCTAssertThrowsError(try EndpointURLNormalizer.normalize("   "))
        XCTAssertThrowsError(try EndpointURLNormalizer.normalize("not a url"))
        XCTAssertThrowsError(try EndpointURLNormalizer.normalize("ftp://mac-a.example.test"))
        XCTAssertThrowsError(try EndpointURLNormalizer.normalize("javascript:alert(1)"))
    }

    func testHealthURLAndSameOriginCheck() throws {
        XCTAssertEqual(
            EndpointURLNormalizer.healthURL(from: "https://mac-a.example.ts.net")?.absoluteString,
            "https://mac-a.example.ts.net/healthz"
        )
        XCTAssertEqual(
            EndpointURLNormalizer.healthURL(from: "https://mac-a.example.ts.net:8797/sub/")?.absoluteString,
            "https://mac-a.example.ts.net:8797/sub/healthz"
        )
        XCTAssertEqual(
            EndpointURLNormalizer.healthURL(from: "https://mac-a.example.ts.net/healthz")?.absoluteString,
            "https://mac-a.example.ts.net/healthz"
        )

        let base = try XCTUnwrap(URL(string: "https://mac-a.example.ts.net"))
        let usage = try XCTUnwrap(URL(string: "https://mac-a.example.ts.net/usage"))
        let otherPort = try XCTUnwrap(URL(string: "https://mac-a.example.ts.net:8766/"))
        let otherHost = try XCTUnwrap(URL(string: "https://mac-b.example.ts.net/"))

        XCTAssertTrue(EndpointURLNormalizer.isSameOrigin(base, usage))
        XCTAssertFalse(EndpointURLNormalizer.isSameOrigin(base, otherPort))
        XCTAssertFalse(EndpointURLNormalizer.isSameOrigin(base, otherHost))
    }

    func testBulkParseSupportsLabelsMarkdownAndDeduplication() {
        let input = """
        # Primary and backup Macs
        Mac Mini: https://mac-a.example.ts.net/
        [Office iMac](https://mac-b.example.ts.net:8797/)
        mac-a.example.ts.net
        Studio | mac-c.example.test
        bad url with spaces
        """
        let result = EndpointURLNormalizer.parseBulkInput(input)
        XCTAssertEqual(result.valid, [
            ParsedBulkLine(name: "Mac Mini", normalizedURL: "https://mac-a.example.ts.net"),
            ParsedBulkLine(name: "Office iMac", normalizedURL: "https://mac-b.example.ts.net:8797"),
            ParsedBulkLine(name: "Studio", normalizedURL: "https://mac-c.example.test"),
        ])
        XCTAssertEqual(result.invalidLines, ["bad url with spaces"])
    }

    func testDisplayNameUsesCustomLabelOrShortHost() {
        let named = DashboardEndpoint(name: "My Mini", urlString: "https://mac-a.tail1234.ts.net")
        XCTAssertEqual(named.displayName, "My Mini")

        let tailnet = DashboardEndpoint(name: "", urlString: "https://mac-a.tail1234.ts.net")
        XCTAssertEqual(tailnet.displayName, "mac-a")

        let tailnetPort = DashboardEndpoint(name: "", urlString: "https://mac-b.tail1234.ts.net:8797")
        XCTAssertEqual(tailnetPort.displayName, "mac-b:8797")

        let plain = DashboardEndpoint(name: "", urlString: "https://dash.example.test")
        XCTAssertEqual(plain.displayName, "dash.example.test")
    }

    // MARK: - Persistence & Ordering

    @MainActor
    func testEndpointStorePersistsOrderPreferencesAndMakeDefault() throws {
        let suiteName = "DashboardTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = EndpointStore(defaults: defaults)
        let first = try store.add(name: "Primary", rawURL: "mac-a.example.ts.net/")
        let second = try store.add(name: "Backup", rawURL: "https://mac-b.example.ts.net:8797/")
        store.linkOpenBehavior = .externalSafari
        store.connectionMode = .manual(second.id)

        store.makeDefault(id: second.id)
        XCTAssertEqual(store.endpoints.map(\.id), [second.id, first.id])

        // Reload from UserDefaults
        let reloaded = EndpointStore(defaults: defaults)
        XCTAssertEqual(reloaded.endpoints.map(\.id), [second.id, first.id])
        XCTAssertEqual(reloaded.linkOpenBehavior, .externalSafari)
        XCTAssertEqual(reloaded.connectionMode, .manual(second.id))

        // Deleting manually selected endpoint resets mode to Auto
        reloaded.delete(id: second.id)
        XCTAssertEqual(reloaded.connectionMode, .auto)
        XCTAssertEqual(reloaded.endpoints.map(\.id), [first.id])
    }

    // MARK: - Prober with Mocked URLProtocol

    private func makeMockProber() -> URLSessionDashboardProber {
        let config = URLSessionDashboardProber.makeEphemeralConfiguration(timeout: 2.0)
        config.protocolClasses = [MockURLProtocol.self]
        return URLSessionDashboardProber(configuration: config, timeout: 2.0)
    }

    func testProberSucceedsOnHealthz200() async {
        MockURLProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.absoluteString, "https://mac-a.example.test/healthz")
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data("ok\n".utf8))
        }

        let prober = makeMockProber()
        let ep = DashboardEndpoint(name: "Mac A", urlString: "https://mac-a.example.test")
        let outcome = await prober.probe(endpoint: ep)

        XCTAssertTrue(outcome.isHealthy)
        XCTAssertEqual(MockURLProtocol.recordedRequests.count, 1)
    }

    func testProberFallsBackToHeadOn404() async {
        MockURLProtocol.handler = { request in
            if request.url?.path == "/healthz" {
                let response = HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!
                return (response, Data())
            }
            XCTAssertEqual(request.httpMethod, "HEAD")
            XCTAssertEqual(request.url?.absoluteString, "https://mac-a.example.test")
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data())
        }

        let prober = makeMockProber()
        let ep = DashboardEndpoint(name: "Mac A", urlString: "https://mac-a.example.test")
        let outcome = await prober.probe(endpoint: ep)

        XCTAssertTrue(outcome.isHealthy)
        XCTAssertEqual(MockURLProtocol.recordedRequests.map(\.httpMethod), ["GET", "HEAD"])
    }

    func testProberReportsHTTP502AndTimeout() async {
        MockURLProtocol.handler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 502, httpVersion: nil, headerFields: nil)!
            return (response, Data())
        }

        let prober = makeMockProber()
        let ep = DashboardEndpoint(name: "Mac A", urlString: "https://mac-a.example.test")
        let statusOutcome = await prober.probe(endpoint: ep)
        XCTAssertEqual(statusOutcome, .unreachable(reason: "Server unavailable (HTTP 502)"))

        MockURLProtocol.handler = { _ in
            throw URLError(.timedOut)
        }
        let timeoutOutcome = await prober.probe(endpoint: ep)
        XCTAssertEqual(timeoutOutcome, .unreachable(reason: "Timed out"))
    }

    // MARK: - Failover Controller

    @MainActor
    func testConnectAutoSelectsDefaultWithoutProbingBackup() async {
        let ep1 = DashboardEndpoint(name: "Primary", urlString: "https://mac-a.example.test")
        let ep2 = DashboardEndpoint(name: "Backup", urlString: "https://mac-b.example.test")
        let store = EndpointStore(ephemeralEndpoints: [ep1, ep2])
        let prober = StubProber(outcomes: [
            ep1.urlString: .healthy(latencyMs: 18),
            ep2.urlString: .healthy(latencyMs: 32),
        ])
        let controller = DashboardController(store: store, prober: prober)

        controller.connectAuto()
        await waitUntil {
            if case .connected = controller.phase { return true }
            return false
        }

        XCTAssertEqual(controller.activeEndpoint?.id, ep1.id)
        XCTAssertFalse(controller.isUsingFallback)
        XCTAssertNil(controller.bannerMessage)
        XCTAssertEqual(prober.probedURLs, [ep1.urlString])
    }

    @MainActor
    func testConnectAutoFailsOverToNextResponsiveMac() async {
        let ep1 = DashboardEndpoint(name: "Primary", urlString: "https://mac-a.example.test")
        let ep2 = DashboardEndpoint(name: "Backup", urlString: "https://mac-b.example.test")
        let store = EndpointStore(ephemeralEndpoints: [ep1, ep2])
        let prober = StubProber(outcomes: [
            ep1.urlString: .unreachable(reason: "Timed out"),
            ep2.urlString: .healthy(latencyMs: 44),
        ])
        let controller = DashboardController(store: store, prober: prober)

        controller.connectAuto()
        await waitUntil {
            if case .connected = controller.phase { return true }
            return false
        }

        XCTAssertEqual(controller.activeEndpoint?.id, ep2.id)
        XCTAssertTrue(controller.isUsingFallback)
        XCTAssertEqual(controller.bannerMessage, "Primary offline · Connected to Backup")
        XCTAssertEqual(prober.probedURLs, [ep1.urlString, ep2.urlString])
    }

    @MainActor
    func testConnectAutoReportsAllOfflineWithPerMacReasons() async {
        let ep1 = DashboardEndpoint(name: "Primary", urlString: "https://mac-a.example.test")
        let ep2 = DashboardEndpoint(name: "Backup", urlString: "https://mac-b.example.test")
        let store = EndpointStore(ephemeralEndpoints: [ep1, ep2])
        let prober = StubProber(outcomes: [
            ep1.urlString: .unreachable(reason: "Timed out"),
            ep2.urlString: .unreachable(reason: "Host unreachable"),
        ])
        let controller = DashboardController(store: store, prober: prober)

        controller.connectAuto()
        await waitUntil {
            if case .allOffline = controller.phase { return true }
            return false
        }

        if case .allOffline(let attempts) = controller.phase {
            XCTAssertEqual(attempts.count, 2)
            XCTAssertEqual(attempts[0].outcome, .unreachable(reason: "Timed out"))
            XCTAssertEqual(attempts[1].outcome, .unreachable(reason: "Host unreachable"))
        } else {
            XCTFail("Expected allOffline phase")
        }
    }

    @MainActor
    func testRuntimeWebErrorAutoFailsOverInAutoMode() async {
        let ep1 = DashboardEndpoint(name: "Primary", urlString: "https://mac-a.example.test")
        let ep2 = DashboardEndpoint(name: "Backup", urlString: "https://mac-b.example.test")
        let store = EndpointStore(ephemeralEndpoints: [ep1, ep2])
        let prober = StubProber(outcomes: [
            ep1.urlString: .healthy(latencyMs: 20),
            ep2.urlString: .healthy(latencyMs: 35),
        ])
        let controller = DashboardController(store: store, prober: prober)

        controller.connectAuto()
        await waitUntil { controller.activeEndpoint?.id == ep1.id }

        // Simulate Primary going down mid-session while loading in WKWebView
        controller.handleWebNavigationError("Server unavailable (HTTP 502)")
        await waitUntil { controller.activeEndpoint?.id == ep2.id }

        XCTAssertEqual(controller.activeEndpoint?.id, ep2.id)
        XCTAssertTrue(controller.isUsingFallback)
        XCTAssertEqual(controller.bannerMessage, "Primary offline · Connected to Backup")
    }

    @MainActor
    func testManualModeRespectsSelectionAndShowsErrorWithoutOverriding() async {
        let ep1 = DashboardEndpoint(name: "Primary", urlString: "https://mac-a.example.test")
        let ep2 = DashboardEndpoint(name: "Backup", urlString: "https://mac-b.example.test")
        let store = EndpointStore(ephemeralEndpoints: [ep1, ep2])
        let prober = StubProber(outcomes: [
            ep1.urlString: .healthy(latencyMs: 20),
            ep2.urlString: .unreachable(reason: "Timed out"),
        ])
        let controller = DashboardController(store: store, prober: prober)

        controller.connectManual(endpoint: ep2)
        XCTAssertEqual(controller.connectionMode, .manual(ep2.id))
        XCTAssertEqual(controller.activeEndpoint?.id, ep2.id)

        controller.handleWebNavigationError("Timed out")
        XCTAssertEqual(controller.activeEndpoint?.id, ep2.id)
        XCTAssertEqual(controller.webError, WebLoadError(endpoint: ep2, message: "Timed out"))

        // Explicit user failover moves to Primary
        controller.failoverFromCurrent()
        await waitUntil { controller.activeEndpoint?.id == ep1.id }
        XCTAssertEqual(controller.connectionMode, .auto)
        XCTAssertEqual(controller.activeEndpoint?.id, ep1.id)
    }

    @MainActor
    private func waitUntil(timeoutSeconds: TimeInterval = 2.0, condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while !condition() && Date() < deadline {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }
}

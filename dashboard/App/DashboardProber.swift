import Foundation

protocol DashboardProbing: Sendable {
    func probe(endpoint: DashboardEndpoint) async -> ProbeOutcome
}

final class URLSessionDashboardProber: DashboardProbing, @unchecked Sendable {
    private let session: URLSession
    private let timeout: TimeInterval

    init(configuration: URLSessionConfiguration? = nil, timeout: TimeInterval = 3.0) {
        self.timeout = timeout
        let config = configuration ?? Self.makeEphemeralConfiguration(timeout: timeout)
        self.session = URLSession(configuration: config)
    }

    static func makeEphemeralConfiguration(timeout: TimeInterval = 3.0) -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout + 0.5
        config.waitsForConnectivity = false
        return config
    }

    func probe(endpoint: DashboardEndpoint) async -> ProbeOutcome {
        guard let healthURL = endpoint.healthURL, let baseURL = endpoint.url else {
            return .unreachable(reason: "Invalid URL")
        }

        let start = Date()
        switch await perform(method: "GET", url: healthURL) {
        case .status(let code):
            if (200...399).contains(code) {
                return .healthy(latencyMs: elapsedMs(since: start))
            }
            if code == 404 {
                // Fallback once to HEAD <base>/ for non-apps-dashboard URLs that don't expose /healthz.
                switch await perform(method: "HEAD", url: baseURL) {
                case .status(let fallbackCode) where (200...399).contains(fallbackCode):
                    return .healthy(latencyMs: elapsedMs(since: start))
                case .status(let fallbackCode):
                    return .unreachable(reason: Self.describeHTTPStatus(fallbackCode))
                case .failure(let error):
                    return .unreachable(reason: Self.describeError(error))
                }
            }
            return .unreachable(reason: Self.describeHTTPStatus(code))
        case .failure(let error):
            return .unreachable(reason: Self.describeError(error))
        }
    }

    private enum RawResult {
        case status(Int)
        case failure(Error)
    }

    private func perform(method: String, url: URL) async -> RawResult {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: timeout)
        request.httpMethod = method
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        do {
            let (_, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return .failure(URLError(.badServerResponse))
            }
            return .status(http.statusCode)
        } catch {
            return .failure(error)
        }
    }

    private func elapsedMs(since start: Date) -> Int {
        max(1, Int(Date().timeIntervalSince(start) * 1000))
    }

    static func describeHTTPStatus(_ statusCode: Int) -> String {
        switch statusCode {
        case 401, 403:
            return "Access denied (HTTP \(statusCode))"
        case 404:
            return "Not found (HTTP 404)"
        case 502, 503, 504:
            return "Server unavailable (HTTP \(statusCode))"
        default:
            return "HTTP \(statusCode)"
        }
    }

    static func describeError(_ error: Error) -> String {
        guard let urlError = error as? URLError else {
            return error.localizedDescription
        }
        switch urlError.code {
        case .timedOut:
            return "Timed out"
        case .cannotFindHost, .dnsLookupFailed:
            return "Host unreachable"
        case .cannotConnectToHost:
            return "Connection refused"
        case .notConnectedToInternet, .networkConnectionLost:
            return "No network connection"
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasUnknownRoot:
            return "TLS certificate error"
        case .cancelled:
            return "Cancelled"
        default:
            return urlError.localizedDescription
        }
    }
}

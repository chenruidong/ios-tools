import Darwin
import Foundation
import UIKit

enum CompanionProbeResult {
    case connected(CompanionStatus)
    case failed(String)
}

/// Zero-dependency HTTPS client for the optional MacViewerCompanion service over Tailscale Serve.
/// Includes automatic MagicDNS canonical/reverse lookup so short names (`macmini`) and Tailscale IPs
/// (`100.x.y.z`) automatically discover `https://<name>.tailxxxx.ts.net:8848`.
final class CompanionClient {
    private let session: URLSession
    private let pollSession: URLSession
    private let encoder: JSONEncoder = {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        return enc
    }()
    private let decoder: JSONDecoder = {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return dec
    }()
    private let iconCache = NSCache<NSString, UIImage>()

    init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 4.0
        cfg.timeoutIntervalForResource = 7.0
        cfg.waitsForConnectivity = false
        self.session = URLSession(configuration: cfg)

        let pollCfg = URLSessionConfiguration.default
        pollCfg.timeoutIntervalForRequest = 8.0
        pollCfg.timeoutIntervalForResource = 12.0
        pollCfg.waitsForConnectivity = false
        self.pollSession = URLSession(configuration: pollCfg)

        iconCache.countLimit = 128
    }

    /// Resolves a short MagicDNS name (`macmini`) or Tailscale IP (`100.x.y.z`) to its `.ts.net` FQDN
    /// using Tailscale's MagicDNS resolver (`getaddrinfo` canonical name + `getnameinfo` PTR lookup).
    static func discoverTailscaleFQDN(for host: String) async -> String? {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.lowercased().hasSuffix(".ts.net") {
            return trimmed
        }

        return await Task.detached(priority: .userInitiated) { () -> String? in
            var hints = addrinfo()
            hints.ai_family = AF_UNSPEC
            hints.ai_socktype = SOCK_STREAM
            hints.ai_flags = AI_CANONNAME

            var resultPtr: UnsafeMutablePointer<addrinfo>?
            let rc = getaddrinfo(trimmed, nil, &hints, &resultPtr)
            guard rc == 0, let first = resultPtr else { return nil }
            defer { freeaddrinfo(first) }

            // 1. Check canonical name from forward lookup (works for short MagicDNS names like "macmini")
            if let cnamePtr = first.pointee.ai_canonname {
                let cname = String(cString: cnamePtr).trimmingCharacters(in: CharacterSet(charactersIn: "."))
                if cname.lowercased().hasSuffix(".ts.net") {
                    return cname
                }
            }

            // 2. Perform reverse PTR lookup on the resolved socket address (works for raw 100.x.y.z IPs!)
            var curr: UnsafeMutablePointer<addrinfo>? = first
            while let node = curr {
                if let sa = node.pointee.ai_addr {
                    var hostBuf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    let ni = getnameinfo(
                        sa,
                        node.pointee.ai_addrlen,
                        &hostBuf,
                        socklen_t(hostBuf.count),
                        nil,
                        0,
                        NI_NAMEREQD
                    )
                    if ni == 0 {
                        let ptrName = String(cString: hostBuf).trimmingCharacters(in: CharacterSet(charactersIn: "."))
                        if ptrName.lowercased().hasSuffix(".ts.net") {
                            return ptrName
                        }
                    }
                }
                curr = node.pointee.ai_next
            }
            return nil
        }.value
    }

    func probeStatus(baseURL: URL) async -> CompanionProbeResult {
        let url = baseURL.appendingPathComponent("v1/status")
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 4.0
        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                return .failed("Invalid HTTP response from \(baseURL.absoluteString)")
            }
            guard (200..<300).contains(http.statusCode) else {
                return .failed("HTTP \(http.statusCode) from \(baseURL.absoluteString)")
            }
            let decoded = try decoder.decode(CompanionStatus.self, from: data)
            return .connected(decoded)
        } catch {
            return .failed("\(baseURL.absoluteString): \(error.localizedDescription)")
        }
    }

    func fetchWindows(baseURL: URL) async -> (DesktopSnapshot?, String?) {
        let url = baseURL.appendingPathComponent("v1/windows")
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 4.0
        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                return (nil, "Invalid HTTP response")
            }
            guard (200..<300).contains(http.statusCode) else {
                return (nil, "HTTP \(http.statusCode) from \(url.absoluteString)")
            }
            let snap = try decoder.decode(DesktopSnapshot.self, from: data)
            return (snap, nil)
        } catch {
            return (nil, "\(url.absoluteString): \(error.localizedDescription)")
        }
    }

    func focusWindow(baseURL: URL, id: UInt32) async -> FocusWindowResponse? {
        await post(url: baseURL.appendingPathComponent("v1/windows/\(id)/focus"), as: FocusWindowResponse.self)
    }

    func readWindow(baseURL: URL, id: UInt32) async -> ReadWindowResponse? {
        await post(url: baseURL.appendingPathComponent("v1/windows/\(id)/read"), as: ReadWindowResponse.self)
    }

    func fetchWindowControls(baseURL: URL, id: UInt32) async -> WindowControlsResponse? {
        let url = baseURL.appendingPathComponent("v1/windows/\(id)/controls")
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 3.5
        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return nil
            }
            return try decoder.decode(WindowControlsResponse.self, from: data)
        } catch {
            return nil
        }
    }

    func performWindowAction(baseURL: URL, id: UInt32, controlID: String) async -> WindowControlActionResponse? {
        if case .success(let resp) = await postJSON(
            url: baseURL.appendingPathComponent("v1/windows/\(id)/action"),
            body: WindowControlActionRequest(controlID: controlID),
            as: WindowControlActionResponse.self
        ) {
            return resp
        }
        return nil
    }

    func closeWindow(baseURL: URL, id: UInt32) async -> WindowControlActionResponse? {
        await post(url: baseURL.appendingPathComponent("v1/windows/\(id)/close"), as: WindowControlActionResponse.self)
    }

    func lockScreen(baseURL: URL) async -> Bool {
        let url = baseURL.appendingPathComponent("v1/screen/lock")
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 1.4
        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return false
            }
            let decoded = try decoder.decode(ScreenLockResponse.self, from: data)
            return decoded.ok
        } catch {
            return false
        }
    }

    func inspectInputFocus(baseURL: URL, desktopPoint: CGPoint?) async -> InputFocusResponse? {
        var comps = URLComponents(url: baseURL.appendingPathComponent("v1/input-focus"), resolvingAgainstBaseURL: false)
        if let pt = desktopPoint {
            comps?.queryItems = [
                URLQueryItem(name: "x", value: String(format: "%.1f", pt.x)),
                URLQueryItem(name: "y", value: String(format: "%.1f", pt.y))
            ]
        }
        guard let url = comps?.url else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 1.5
        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return nil
            }
            return try decoder.decode(InputFocusResponse.self, from: data)
        } catch {
            return nil
        }
    }

    // MARK: - Direct Companion PTY Shell Endpoints

    func openPTY(baseURL: URL, request: PTYOpenRequest) async -> Result<PTYOpenResponse, Error> {
        await postJSON(url: baseURL.appendingPathComponent("v1/pty/open"), body: request, as: PTYOpenResponse.self)
    }

    func pollPTY(baseURL: URL, sessionID: String, sinceSeq: Int, waitMs: Int = 2500) async -> Result<PTYPollResponse, Error> {
        var comps = URLComponents(url: baseURL.appendingPathComponent("v1/pty/\(sessionID)/poll"), resolvingAgainstBaseURL: false)
        comps?.queryItems = [
            URLQueryItem(name: "since", value: String(sinceSeq)),
            URLQueryItem(name: "waitMs", value: String(waitMs))
        ]
        guard let url = comps?.url else {
            return .failure(URLError(.badURL))
        }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 8.0
        do {
            let (data, resp) = try await pollSession.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                return .failure(URLError(.badServerResponse))
            }
            guard (200..<300).contains(http.statusCode) else {
                return .failure(NSError(domain: "CompanionPTY", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"]))
            }
            let decoded = try decoder.decode(PTYPollResponse.self, from: data)
            return .success(decoded)
        } catch {
            return .failure(error)
        }
    }

    func sendPTYInput(baseURL: URL, sessionID: String, request: PTYInputRequest) async -> PTYActionResponse? {
        if case .success(let resp) = await postJSON(
            url: baseURL.appendingPathComponent("v1/pty/\(sessionID)/input"),
            body: request,
            as: PTYActionResponse.self
        ) {
            return resp
        }
        return nil
    }

    func resizePTY(baseURL: URL, sessionID: String, cols: Int, rows: Int) async -> PTYActionResponse? {
        if case .success(let resp) = await postJSON(
            url: baseURL.appendingPathComponent("v1/pty/\(sessionID)/resize"),
            body: PTYResizeRequest(cols: cols, rows: rows),
            as: PTYActionResponse.self
        ) {
            return resp
        }
        return nil
    }

    func closePTY(baseURL: URL, sessionID: String) async -> PTYActionResponse? {
        await post(url: baseURL.appendingPathComponent("v1/pty/\(sessionID)/close"), as: PTYActionResponse.self)
    }

    func fetchIcon(baseURL: URL, bundleID: String) async -> UIImage? {
        let cacheKey = "\(baseURL.absoluteString)|\(bundleID)" as NSString
        if let cached = iconCache.object(forKey: cacheKey) {
            return cached
        }
        guard let encoded = bundleID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
            return nil
        }
        let url = baseURL.appendingPathComponent("v1/icons/\(encoded)")
        var req = URLRequest(url: url)
        req.timeoutInterval = 3.5
        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let image = UIImage(data: data) else {
                return nil
            }
            iconCache.setObject(image, forKey: cacheKey)
            return image
        } catch {
            return nil
        }
    }

    private func postJSON<Body: Encodable, T: Decodable>(url: URL, body: Body, as type: T.Type) async -> Result<T, Error> {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 4.5
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        do {
            req.httpBody = try encoder.encode(body)
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                return .failure(URLError(.badServerResponse))
            }
            guard (200..<300).contains(http.statusCode) else {
                let msg = String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)"
                return .failure(NSError(domain: "CompanionPTY", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode): \(msg)"]))
            }
            let decoded = try decoder.decode(T.self, from: data)
            return .success(decoded)
        } catch {
            return .failure(error)
        }
    }

    private func post<T: Decodable>(url: URL, as type: T.Type) async -> T? {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 4.5
        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return nil
            }
            return try decoder.decode(T.self, from: data)
        } catch {
            return nil
        }
    }
}

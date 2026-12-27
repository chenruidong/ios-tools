import Darwin
import Foundation
import RFBCore

/// Minimal zero-dependency loopback HTTP/1.1 server using POSIX TCP with SO_REUSEADDR.
/// Binds strictly to 127.0.0.1:<port> behind Tailscale Serve and restarts cleanly without EADDRINUSE.
final class CompanionHTTPServer {
    private let port: UInt16
    private let bridge: MacWindowBridge
    private let ptyManager: PTYManager
    private let acceptQueue = DispatchQueue(label: "macviewer.companion.accept", qos: .userInitiated)
    private let workerQueue = DispatchQueue(label: "macviewer.companion.worker", qos: .userInitiated, attributes: .concurrent)
    private var serverFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?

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

    init(port: UInt16, bridge: MacWindowBridge, ptyManager: PTYManager) {
        self.port = port
        self.bridge = bridge
        self.ptyManager = ptyManager
    }

    func start() throws {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }

        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bindResult = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            let err = errno
            Darwin.close(fd)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
        }

        guard Darwin.listen(fd, 64) == 0 else {
            let err = errno
            Darwin.close(fd)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
        }

        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        self.serverFD = fd

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: acceptQueue)
        source.setEventHandler { [weak self] in
            self?.acceptPending()
        }
        source.setCancelHandler {
            Darwin.close(fd)
        }
        self.acceptSource = source
        source.resume()
        fputs("MacViewerCompanion listening on http://127.0.0.1:\(port)\n", stderr)
    }

    func stop() {
        acceptSource?.cancel()
        acceptSource = nil
        serverFD = -1
    }

    private func acceptPending() {
        while true {
            var clientAddr = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.accept(serverFD, $0, &len)
                }
            }
            if clientFD < 0 {
                if errno == EWOULDBLOCK || errno == EAGAIN {
                    break
                }
                continue
            }

            // macOS accept() inherits O_NONBLOCK from serverFD; make clientFD blocking with explicit timeouts.
            let flags = fcntl(clientFD, F_GETFL, 0)
            if flags >= 0 {
                _ = fcntl(clientFD, F_SETFL, flags & ~O_NONBLOCK)
            }
            var yes: Int32 = 1
            setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
            var timeout = timeval(tv_sec: 10, tv_usec: 0)
            setsockopt(clientFD, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            setsockopt(clientFD, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

            workerQueue.async { [weak self] in
                self?.handleClient(fd: clientFD)
            }
        }
    }

    private func handleClient(fd: Int32) {
        defer { Darwin.close(fd) }

        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        let headerSep = Data("\r\n\r\n".utf8)

        while buffer.count < 32_768 {
            let n = Darwin.recv(fd, &chunk, chunk.count, 0)
            if n <= 0 { break }
            buffer.append(contentsOf: chunk[0..<n])
            if buffer.range(of: headerSep) != nil {
                break
            }
        }

        guard let headerEnd = buffer.range(of: headerSep) else {
            return
        }
        let headerData = Data(buffer[..<headerEnd.lowerBound])
        var bodyData = Data(buffer[headerEnd.upperBound...])

        // Read remaining HTTP request body if Content-Length is specified (capped at 256 KB)
        if let headerText = String(data: headerData, encoding: .utf8) {
            let contentLength = parseContentLength(headerText)
            if contentLength > 262_144 {
                sendJSON(status: "413 Payload Too Large", payload: ["ok": false, "error": "payload_too_large"], fd: fd)
                return
            }
            while bodyData.count < contentLength {
                let n = Darwin.recv(fd, &chunk, chunk.count, 0)
                if n <= 0 { break }
                bodyData.append(contentsOf: chunk[0..<n])
            }
            if contentLength > 0 && bodyData.count > contentLength {
                bodyData = Data(bodyData.prefix(contentLength))
            }
        }

        dispatchRequest(headerData: headerData, bodyData: bodyData, fd: fd)
    }

    private func parseContentLength(_ headerText: String) -> Int {
        for line in headerText.components(separatedBy: "\r\n").dropFirst() {
            if let idx = line.firstIndex(of: ":") {
                let key = line[..<idx].trimmingCharacters(in: .whitespaces).lowercased()
                if key == "content-length" {
                    let val = line[line.index(after: idx)...].trimmingCharacters(in: .whitespaces)
                    return max(0, Int(val) ?? 0)
                }
            }
        }
        return 0
    }

    private func dispatchRequest(headerData: Data, bodyData: Data, fd: Int32) {
        guard let headerText = String(data: headerData, encoding: .utf8) else {
            sendJSON(status: "400 Bad Request", payload: ["ok": false, "error": "invalid_headers"], fd: fd)
            return
        }
        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            sendJSON(status: "400 Bad Request", payload: ["ok": false, "error": "empty_request"], fd: fd)
            return
        }

        // Validate Host header to mitigate DNS rebinding and block cross-site browser POST CSRF
        var hostHeader = ""
        var originHeader: String?
        var fetchSiteHeader: String?
        for line in lines.dropFirst() {
            if let idx = line.firstIndex(of: ":") {
                let key = line[..<idx].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: idx)...].trimmingCharacters(in: .whitespaces)
                if key == "host" {
                    hostHeader = value.lowercased()
                } else if key == "origin" {
                    originHeader = value
                } else if key == "sec-fetch-site" {
                    fetchSiteHeader = value.lowercased()
                }
            }
        }
        if !isAllowedHost(hostHeader) {
            sendJSON(status: "403 Forbidden", payload: ["ok": false, "error": "disallowed_host"], fd: fd)
            return
        }

        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else {
            sendJSON(status: "400 Bad Request", payload: ["ok": false, "error": "malformed_request_line"], fd: fd)
            return
        }
        let method = String(parts[0])
        if method == "POST", (originHeader != nil || fetchSiteHeader == "cross-site") {
            sendJSON(status: "403 Forbidden", payload: ["ok": false, "error": "disallowed_origin"], fd: fd)
            return
        }

        let rawPath = String(parts[1])
        let pathAndQuery = rawPath.split(separator: "?", maxSplits: 1)
        let path = String(pathAndQuery.first ?? Substring(rawPath))
        let queryParams = parseQuery(pathAndQuery.count > 1 ? String(pathAndQuery[1]) : "")

        if (method == "GET" || method == "HEAD") && (path == "/" || path == "/healthz" || path == "/v1/status") {
            sendCodable(bridge.status(), headOnly: method == "HEAD", fd: fd)
            return
        }

        if method == "GET" && path == "/v1/windows" {
            sendCodable(bridge.snapshot(), fd: fd)
            return
        }

        if method == "GET" && path == "/v1/input-focus" {
            let point: CGPoint?
            if let xs = queryParams["x"], let ys = queryParams["y"],
               let x = Double(xs), let y = Double(ys) {
                point = CGPoint(x: x, y: y)
            } else {
                point = nil
            }
            sendCodable(bridge.inspectInputFocus(at: point), fd: fd)
            return
        }

        if method == "POST" && path == "/v1/screen/lock" {
            sendCodable(bridge.lockScreen(), fd: fd)
            return
        }

        if method == "GET" && path.hasPrefix("/v1/icons/") {
            let rawBundle = String(path.dropFirst("/v1/icons/".count))
            let bundleID = rawBundle.removingPercentEncoding ?? rawBundle
            if !bundleID.isEmpty, let png = bridge.iconPNG(forBundleID: bundleID) {
                sendResponse(
                    status: "200 OK",
                    contentType: "image/png",
                    extraHeaders: ["Cache-Control": "public, max-age=3600"],
                    body: png,
                    fd: fd
                )
            } else {
                sendJSON(status: "404 Not Found", payload: ["ok": false, "error": "icon_not_found"], fd: fd)
            }
            return
        }

        if (method == "GET" || method == "POST") && path.hasPrefix("/v1/windows/") {
            let rest = path.dropFirst("/v1/windows/".count).split(separator: "/")
            if rest.count == 2, let winID = UInt32(rest[0]) {
                let action = String(rest[1])
                if method == "GET" && action == "controls" {
                    sendCodable(bridge.windowControls(cgWindowID: winID), fd: fd)
                    return
                }
                if method == "POST" && action == "focus" {
                    sendCodable(bridge.focusWindow(cgWindowID: winID), fd: fd)
                    return
                }
                if method == "POST" && action == "read" {
                    sendCodable(bridge.readWindow(cgWindowID: winID), fd: fd)
                    return
                }
                if method == "POST" && action == "close" {
                    sendCodable(bridge.performWindowAction(cgWindowID: winID, controlID: "chrome:close"), fd: fd)
                    return
                }
                if method == "POST" && action == "action" {
                    guard let req = try? decoder.decode(WindowControlActionRequest.self, from: bodyData) else {
                        sendJSON(status: "400 Bad Request", payload: ["ok": false, "error": "invalid_action_body"], fd: fd)
                        return
                    }
                    sendCodable(bridge.performWindowAction(cgWindowID: winID, controlID: req.controlID), fd: fd)
                    return
                }
            }
        }

        if method == "POST" && path == "/v1/pty/open" {
            let req = (try? decoder.decode(PTYOpenRequest.self, from: bodyData)) ?? PTYOpenRequest()
            sendCodable(ptyManager.open(request: req), fd: fd)
            return
        }

        if path.hasPrefix("/v1/pty/") {
            let rest = path.dropFirst("/v1/pty/".count).split(separator: "/")
            if rest.count == 2 {
                let sessionID = String(rest[0])
                let action = String(rest[1])
                if method == "GET" && action == "poll" {
                    let since = Int(queryParams["since"] ?? "0") ?? 0
                    let waitMs = Int(queryParams["waitMs"] ?? "2500") ?? 2500
                    sendCodable(ptyManager.poll(id: sessionID, sinceSeq: since, waitMs: waitMs), fd: fd)
                    return
                }
                if method == "POST" && action == "input" {
                    guard let req = try? decoder.decode(PTYInputRequest.self, from: bodyData) else {
                        sendJSON(status: "400 Bad Request", payload: ["ok": false, "error": "invalid_input_body"], fd: fd)
                        return
                    }
                    sendCodable(ptyManager.writeInput(id: sessionID, data: req.decodedData), fd: fd)
                    return
                }
                if method == "POST" && action == "resize" {
                    guard let req = try? decoder.decode(PTYResizeRequest.self, from: bodyData) else {
                        sendJSON(status: "400 Bad Request", payload: ["ok": false, "error": "invalid_resize_body"], fd: fd)
                        return
                    }
                    sendCodable(ptyManager.resize(id: sessionID, cols: req.cols, rows: req.rows), fd: fd)
                    return
                }
                if method == "POST" && action == "close" {
                    sendCodable(ptyManager.close(id: sessionID), fd: fd)
                    return
                }
            }
        }

        sendJSON(status: "404 Not Found", payload: ["ok": false, "error": "not_found"], fd: fd)
    }

    private func parseQuery(_ query: String) -> [String: String] {
        guard !query.isEmpty else { return [:] }
        var out: [String: String] = [:]
        for pair in query.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1)
            if let k = kv.first {
                let key = String(k).removingPercentEncoding ?? String(k)
                let val = kv.count > 1 ? (String(kv[1]).removingPercentEncoding ?? String(kv[1])) : ""
                out[key] = val
            }
        }
        return out
    }

    private func isAllowedHost(_ hostHeader: String) -> Bool {
        if hostHeader.isEmpty { return true }
        let hostOnly = hostHeader.split(separator: ":").first.map(String.init) ?? hostHeader
        if hostOnly == "127.0.0.1" || hostOnly == "localhost" || hostOnly == "[::1]" {
            return true
        }
        return hostOnly.hasSuffix(".ts.net")
    }

    private func sendCodable<T: Encodable>(_ value: T, headOnly: Bool = false, fd: Int32) {
        do {
            let data = try encoder.encode(value)
            sendResponse(status: "200 OK", contentType: "application/json; charset=utf-8", body: data, headOnly: headOnly, fd: fd)
        } catch {
            sendJSON(status: "500 Internal Server Error", payload: ["ok": false, "error": "encode_failed"], fd: fd)
        }
    }

    private func sendJSON(status: String, payload: [String: Any], fd: Int32) {
        let data = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{}".utf8)
        sendResponse(status: status, contentType: "application/json; charset=utf-8", body: data, fd: fd)
    }

    private func sendResponse(
        status: String,
        contentType: String,
        extraHeaders: [String: String] = [:],
        body: Data,
        headOnly: Bool = false,
        fd: Int32
    ) {
        var header = "HTTP/1.1 \(status)\r\n"
        header += "Content-Type: \(contentType)\r\n"
        header += "Content-Length: \(body.count)\r\n"
        header += "Connection: close\r\n"
        for (k, v) in extraHeaders {
            header += "\(k): \(v)\r\n"
        }
        header += "\r\n"
        var response = Data(header.utf8)
        if !headOnly {
            response.append(body)
        }

        response.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var totalSent = 0
            while totalSent < response.count {
                let sent = Darwin.send(fd, base.advanced(by: totalSent), response.count - totalSent, 0)
                if sent <= 0 { break }
                totalSent += sent
            }
        }
    }
}

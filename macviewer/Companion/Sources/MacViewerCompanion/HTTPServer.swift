import Darwin
import Foundation
import RFBCore

/// Minimal zero-dependency loopback HTTP/1.1 server using POSIX TCP with SO_REUSEADDR.
/// Binds strictly to 127.0.0.1:<port> behind Tailscale Serve and restarts cleanly without EADDRINUSE.
final class CompanionHTTPServer {
    private let port: UInt16
    private let bridge: MacWindowBridge
    private let acceptQueue = DispatchQueue(label: "macviewer.companion.accept", qos: .userInitiated)
    private let workerQueue = DispatchQueue(label: "macviewer.companion.worker", qos: .userInitiated, attributes: .concurrent)
    private var serverFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?

    private let encoder: JSONEncoder = {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        return enc
    }()

    init(port: UInt16, bridge: MacWindowBridge) {
        self.port = port
        self.bridge = bridge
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
            var timeout = timeval(tv_sec: 3, tv_usec: 0)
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
        dispatchRequest(headerData: headerData, fd: fd)
    }

    private func dispatchRequest(headerData: Data, fd: Int32) {
        guard let headerText = String(data: headerData, encoding: .utf8) else {
            sendJSON(status: "400 Bad Request", payload: ["ok": false, "error": "invalid_headers"], fd: fd)
            return
        }
        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            sendJSON(status: "400 Bad Request", payload: ["ok": false, "error": "empty_request"], fd: fd)
            return
        }

        // Validate Host header to mitigate DNS rebinding (allow loopback and Tailscale Serve .ts.net hosts)
        var hostHeader = ""
        for line in lines.dropFirst() {
            if let idx = line.firstIndex(of: ":") {
                let key = line[..<idx].trimmingCharacters(in: .whitespaces).lowercased()
                if key == "host" {
                    hostHeader = line[line.index(after: idx)...].trimmingCharacters(in: .whitespaces).lowercased()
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
        let rawPath = String(parts[1])
        let path = rawPath.split(separator: "?", maxSplits: 1).first.map(String.init) ?? rawPath

        if (method == "GET" || method == "HEAD") && (path == "/" || path == "/healthz" || path == "/v1/status") {
            sendCodable(bridge.status(), headOnly: method == "HEAD", fd: fd)
            return
        }

        if method == "GET" && path == "/v1/windows" {
            sendCodable(bridge.snapshot(), fd: fd)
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

        if method == "POST" && path.hasPrefix("/v1/windows/") {
            let rest = path.dropFirst("/v1/windows/".count).split(separator: "/")
            if rest.count == 2, let winID = UInt32(rest[0]) {
                let action = String(rest[1])
                if action == "focus" {
                    sendCodable(bridge.focusWindow(cgWindowID: winID), fd: fd)
                    return
                }
                if action == "read" {
                    sendCodable(bridge.readWindow(cgWindowID: winID), fd: fd)
                    return
                }
            }
        }

        sendJSON(status: "404 Not Found", payload: ["ok": false, "error": "not_found"], fd: fd)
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

import Foundation
import Network
import RFBCore

/// Minimal zero-dependency loopback HTTP/1.1 server over Network.framework.
/// Designed to sit on 127.0.0.1:<port> behind Tailscale Serve.
final class CompanionHTTPServer {
    private let port: UInt16
    private let bridge: MacWindowBridge
    private let queue = DispatchQueue(label: "macviewer.companion.http", qos: .userInitiated)
    private var listener: NWListener?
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
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw NSError(domain: "MacViewerCompanion", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid port \(port)"])
        }
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: nwPort)
        params.allowLocalEndpointReuse = true

        let listener = try NWListener(using: params)
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                fputs("MacViewerCompanion listening on http://127.0.0.1:\(self.port)\n", stderr)
            case .failed(let err):
                fputs("MacViewerCompanion listener failed: \(err)\n", stderr)
                exit(1)
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] conn in
            self?.handleConnection(conn)
        }
        self.listener = listener
        listener.start(queue: queue)
    }

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveRequest(on: connection, buffer: Data())
    }

    private func receiveRequest(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            if error != nil {
                connection.cancel()
                return
            }
            var acc = buffer
            if let data {
                acc.append(data)
            }
            if acc.count > 32_768 {
                self.sendResponse(status: "413 Payload Too Large", contentType: "application/json", body: Data("{\"ok\":false,\"error\":\"too_large\"}".utf8), on: connection)
                return
            }

            if let headerEnd = acc.range(of: Data("\r\n\r\n".utf8)) {
                let headerData = acc[..<headerEnd.lowerBound]
                self.dispatchRequest(headerData: Data(headerData), on: connection)
                return
            }

            if isComplete {
                connection.cancel()
            } else {
                self.receiveRequest(on: connection, buffer: acc)
            }
        }
    }

    private func dispatchRequest(headerData: Data, on connection: NWConnection) {
        guard let headerText = String(data: headerData, encoding: .utf8) else {
            sendJSON(status: "400 Bad Request", payload: ["ok": false, "error": "invalid_headers"], on: connection)
            return
        }
        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            sendJSON(status: "400 Bad Request", payload: ["ok": false, "error": "empty_request"], on: connection)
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
            sendJSON(status: "403 Forbidden", payload: ["ok": false, "error": "disallowed_host"], on: connection)
            return
        }

        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else {
            sendJSON(status: "400 Bad Request", payload: ["ok": false, "error": "malformed_request_line"], on: connection)
            return
        }
        let method = String(parts[0])
        let rawPath = String(parts[1])
        let path = rawPath.split(separator: "?", maxSplits: 1).first.map(String.init) ?? rawPath

        // Route requests cleanly
        if method == "GET" && (path == "/" || path == "/healthz" || path == "/v1/status") {
            let status = bridge.status()
            sendCodable(status, on: connection)
            return
        }

        if method == "GET" && path == "/v1/windows" {
            let snap = bridge.snapshot()
            sendCodable(snap, on: connection)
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
                    on: connection
                )
            } else {
                sendJSON(status: "404 Not Found", payload: ["ok": false, "error": "icon_not_found"], on: connection)
            }
            return
        }

        if method == "POST" && path.hasPrefix("/v1/windows/") {
            let rest = path.dropFirst("/v1/windows/".count).split(separator: "/")
            if rest.count == 2, let winID = UInt32(rest[0]) {
                let action = String(rest[1])
                if action == "focus" {
                    let result = bridge.focusWindow(cgWindowID: winID)
                    sendCodable(result, on: connection)
                    return
                }
                if action == "read" {
                    let result = bridge.readWindow(cgWindowID: winID)
                    sendCodable(result, on: connection)
                    return
                }
            }
        }

        sendJSON(status: "404 Not Found", payload: ["ok": false, "error": "not_found"], on: connection)
    }

    private func isAllowedHost(_ hostHeader: String) -> Bool {
        if hostHeader.isEmpty { return true }
        let hostOnly = hostHeader.split(separator: ":").first.map(String.init) ?? hostHeader
        if hostOnly == "127.0.0.1" || hostOnly == "localhost" || hostOnly == "[::1]" {
            return true
        }
        if hostOnly.hasSuffix(".ts.net") {
            return true
        }
        return false
    }

    private func sendCodable<T: Encodable>(_ value: T, on connection: NWConnection) {
        do {
            let data = try encoder.encode(value)
            sendResponse(status: "200 OK", contentType: "application/json; charset=utf-8", body: data, on: connection)
        } catch {
            sendJSON(status: "500 Internal Server Error", payload: ["ok": false, "error": "encode_failed"], on: connection)
        }
    }

    private func sendJSON(status: String, payload: [String: Any], on connection: NWConnection) {
        let data = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{}".utf8)
        sendResponse(status: status, contentType: "application/json; charset=utf-8", body: data, on: connection)
    }

    private func sendResponse(
        status: String,
        contentType: String,
        extraHeaders: [String: String] = [:],
        body: Data,
        on connection: NWConnection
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
        response.append(body)
        connection.send(content: response, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}

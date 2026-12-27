import CoreGraphics
import Foundation
import Network

public enum RFBClientError: Error, LocalizedError {
    case invalidEndpoint(String)
    case connectionFailed(String)
    case connectionClosed
    case invalidProtocolVersion(String)
    case unsupportedSecurityTypes([UInt8])
    case authenticationFailed(String)
    case protocolError(String)

    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint(let host):
            return "Invalid host or port: \(host)."
        case .connectionFailed(let msg):
            return "Connection failed: \(msg)"
        case .connectionClosed:
            return "Connection closed by the remote Mac."
        case .invalidProtocolVersion(let ver):
            return "Unexpected RFB protocol header: \(ver)."
        case .unsupportedSecurityTypes(let types):
            return "Remote Mac requires unsupported Screen Sharing authentication (types: \(types))."
        case .authenticationFailed(let reason):
            return reason.isEmpty ? "Authentication failed. Check your Mac username and password." : reason
        case .protocolError(let msg):
            return "Protocol error: \(msg)"
        }
    }
}

public enum RFBConnectionState: Equatable, Sendable {
    case disconnected
    case connecting
    case authenticating
    case connected(desktopName: String, width: Int, height: Int)
    case failed(String)
}

public struct RFBConnectionConfig: Sendable {
    public let host: String
    public let port: UInt16
    public let username: String
    public let password: String
    public let sharedSession: Bool

    public init(
        host: String,
        port: UInt16 = 5900,
        username: String,
        password: String,
        sharedSession: Bool = true
    ) {
        self.host = host
        self.port = port
        self.username = username
        self.password = password
        self.sharedSession = sharedSession
    }
}

public enum RFBMouseButton: UInt8, Sendable {
    case left = 1
    case middle = 2
    case right = 4
    case scrollUp = 8
    case scrollDown = 16
    case scrollLeft = 32
    case scrollRight = 64
}

/// Thread-safe buffered async byte stream over `NWConnection`.
internal final class NWConnectionStream: @unchecked Sendable {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var buffer = Data()
    private var isClosed = false
    private var terminalError: Error?

    init(host: String, port: UInt16) throws {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw RFBClientError.invalidEndpoint("\(host):\(port)")
        }
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 15
        let params = NWParameters(tls: nil, tcp: tcp)
        self.queue = DispatchQueue(label: "local.macviewer.rfb.io", qos: .userInteractive)
        self.connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
    }

    func connect(timeoutSeconds: Double = 12.0) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            final class OnceGate: @unchecked Sendable {
                private let lock = NSLock()
                private var done = false
                private let continuation: CheckedContinuation<Void, Error>
                init(_ continuation: CheckedContinuation<Void, Error>) {
                    self.continuation = continuation
                }
                var isDone: Bool { lock.withLock { done } }
                func finish(_ result: Result<Void, Error>) {
                    let shouldResume = lock.withLock { () -> Bool in
                        guard !done else { return false }
                        done = true
                        return true
                    }
                    if shouldResume {
                        continuation.resume(with: result)
                    }
                }
            }

            let gate = OnceGate(continuation)

            connection.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    gate.finish(.success(()))
                case .waiting(let err):
                    _ = err
                case .failed(let err):
                    self?.markClosed(error: RFBClientError.connectionFailed(err.localizedDescription))
                    gate.finish(.failure(RFBClientError.connectionFailed(err.localizedDescription)))
                case .cancelled:
                    self?.markClosed(error: RFBClientError.connectionClosed)
                    gate.finish(.failure(RFBClientError.connectionClosed))
                default:
                    break
                }
            }

            connection.start(queue: queue)

            queue.asyncAfter(deadline: .now() + timeoutSeconds) { [weak self] in
                if !gate.isDone {
                    self?.close()
                    gate.finish(.failure(RFBClientError.connectionFailed(
                        "Timed out connecting to Mac. Make sure Tailscale is connected and Screen Sharing is enabled."
                    )))
                }
            }
        }
    }

    func readExactly(_ count: Int) async throws -> Data {
        guard count > 0 else { return Data() }
        while true {
            let ready: Result<Data?, Error> = lock.withLock {
                if buffer.count >= count {
                    let slice = Data(buffer.prefix(count))
                    buffer.removeFirst(count)
                    return .success(slice)
                }
                if let err = terminalError {
                    return .failure(err)
                }
                if isClosed {
                    return .failure(RFBClientError.connectionClosed)
                }
                return .success(nil)
            }
            if let slice = try ready.get() {
                return slice
            }

            let chunk = try await receiveChunk(minimum: 1, maximum: max(65536, count))
            lock.withLock {
                buffer.append(chunk)
            }
        }
    }

    func readUInt8() async throws -> UInt8 {
        let data = try await readExactly(1)
        return data[0]
    }

    func readUInt16BE() async throws -> UInt16 {
        let data = try await readExactly(2)
        return (UInt16(data[0]) << 8) | UInt16(data[1])
    }

    func readUInt32BE() async throws -> UInt32 {
        let data = try await readExactly(4)
        return (UInt32(data[0]) << 24)
            | (UInt32(data[1]) << 16)
            | (UInt32(data[2]) << 8)
            | UInt32(data[3])
    }

    func readInt32BE() async throws -> Int32 {
        Int32(bitPattern: try await readUInt32BE())
    }

    func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: RFBClientError.connectionFailed(error.localizedDescription))
                } else {
                    continuation.resume()
                }
            })
        }
    }

    func sendFireAndForget(_ data: Data) {
        lock.lock()
        let closed = isClosed
        lock.unlock()
        guard !closed else { return }
        connection.send(content: data, completion: .contentProcessed { _ in })
    }

    func close() {
        markClosed(error: nil)
        connection.stateUpdateHandler = nil
        connection.cancel()
    }

    private func markClosed(error: Error?) {
        lock.lock()
        isClosed = true
        if terminalError == nil {
            terminalError = error
        }
        lock.unlock()
    }

    private func receiveChunk(minimum: Int, maximum: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            connection.receive(minimumIncompleteLength: minimum, maximumLength: maximum) { content, _, isComplete, error in
                if let error {
                    continuation.resume(throwing: RFBClientError.connectionFailed(error.localizedDescription))
                } else if let content, !content.isEmpty {
                    continuation.resume(returning: content)
                } else if isComplete {
                    continuation.resume(throwing: RFBClientError.connectionClosed)
                } else {
                    continuation.resume(throwing: RFBClientError.connectionClosed)
                }
            }
        }
    }
}

/// Pure-Swift RFB 3.8 / macOS Screen Sharing (RFB 3.889 + Apple DH Type 30) client.
public final class RFBClient: @unchecked Sendable {
    public var onStateChange: (@Sendable (RFBConnectionState) -> Void)?
    public var onFramebufferUpdate: (@Sendable (CGImage, Int, Int) -> Void)?
    public var onServerClipboard: (@Sendable (String) -> Void)?

    private let lock = NSLock()
    private var stream: NWConnectionStream?
    private var receiveTask: Task<Void, Never>?
    private var framebuffer: RFBFramebuffer?
    private var desktopWidth: Int = 0
    private var desktopHeight: Int = 0
    private var isConnected = false
    private var isStopping = false

    public init() {}

    deinit {
        disconnect()
    }

    public func connect(config: RFBConnectionConfig) {
        disconnect()
        lock.lock()
        isStopping = false
        lock.unlock()

        emitState(.connecting)

        receiveTask = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            await self.runSession(config: config)
        }
    }

    public func disconnect() {
        lock.lock()
        isStopping = true
        isConnected = false
        let currentStream = stream
        stream = nil
        let task = receiveTask
        receiveTask = nil
        lock.unlock()

        task?.cancel()
        currentStream?.close()
        emitState(.disconnected)
    }

    // MARK: - Input Events

    public static func encodePointerEvent(x: UInt16, y: UInt16, buttonMask: UInt8) -> Data {
        var msg = Data(capacity: 6)
        msg.append(5) // PointerEvent
        msg.append(buttonMask)
        msg.appendBigEndian(x)
        msg.appendBigEndian(y)
        return msg
    }

    public static func encodeScrollEvents(
        x: Int,
        y: Int,
        desktopWidth: Int,
        desktopHeight: Int,
        verticalSteps: Int = 0,
        horizontalSteps: Int = 0,
        maxStepsPerAxis: Int = 48
    ) -> Data {
        let clampedX = UInt16(max(0, min(desktopWidth > 0 ? desktopWidth - 1 : 65535, x)))
        let clampedY = UInt16(max(0, min(desktopHeight > 0 ? desktopHeight - 1 : 65535, y)))
        let vCount = min(abs(verticalSteps), max(1, maxStepsPerAxis))
        let hCount = min(abs(horizontalSteps), max(1, maxStepsPerAxis))
        guard vCount > 0 || hCount > 0 else { return Data() }

        var batch = Data(capacity: (vCount + hCount) * 12)
        if vCount > 0 {
            let button: RFBMouseButton = verticalSteps > 0 ? .scrollUp : .scrollDown
            let down = encodePointerEvent(x: clampedX, y: clampedY, buttonMask: button.rawValue)
            let up = encodePointerEvent(x: clampedX, y: clampedY, buttonMask: 0)
            for _ in 0..<vCount {
                batch.append(down)
                batch.append(up)
            }
        }
        if hCount > 0 {
            let button: RFBMouseButton = horizontalSteps > 0 ? .scrollLeft : .scrollRight
            let down = encodePointerEvent(x: clampedX, y: clampedY, buttonMask: button.rawValue)
            let up = encodePointerEvent(x: clampedX, y: clampedY, buttonMask: 0)
            for _ in 0..<hCount {
                batch.append(down)
                batch.append(up)
            }
        }
        return batch
    }

    public func sendPointerEvent(x: Int, y: Int, buttonMask: UInt8) {
        guard let stream = activeStream() else { return }
        let clampedX = UInt16(max(0, min(desktopWidth > 0 ? desktopWidth - 1 : 65535, x)))
        let clampedY = UInt16(max(0, min(desktopHeight > 0 ? desktopHeight - 1 : 65535, y)))
        stream.sendFireAndForget(Self.encodePointerEvent(x: clampedX, y: clampedY, buttonMask: buttonMask))
    }

    public func sendClick(x: Int, y: Int, button: RFBMouseButton = .left, count: Int = 1) {
        let clicks = max(1, count)
        for _ in 0..<clicks {
            sendPointerEvent(x: x, y: y, buttonMask: button.rawValue)
            sendPointerEvent(x: x, y: y, buttonMask: 0)
        }
    }

    public func sendScroll(x: Int, y: Int, verticalSteps: Int = 0, horizontalSteps: Int = 0) {
        guard let stream = activeStream() else { return }
        let (w, h) = currentDimensions()
        let batch = Self.encodeScrollEvents(
            x: x,
            y: y,
            desktopWidth: w,
            desktopHeight: h,
            verticalSteps: verticalSteps,
            horizontalSteps: horizontalSteps
        )
        guard !batch.isEmpty else { return }
        stream.sendFireAndForget(batch)
    }

    public static let lockScreenShortcut: (modifiers: [UInt32], keysym: UInt32) = (
        modifiers: [RFBKeysym.controlLeft, RFBKeysym.commandLeft],
        keysym: 0x0071 // 'q' -> macOS ⌃⌘Q Lock Screen
    )

    public static func encodeKeyEvent(keysym: UInt32, down: Bool) -> Data {
        var msg = Data(capacity: 8)
        msg.append(4) // KeyEvent
        msg.append(down ? 1 : 0)
        msg.append(0)
        msg.append(0)
        msg.appendBigEndian(keysym)
        return msg
    }

    public func sendKeyEvent(keysym: UInt32, down: Bool) {
        guard let stream = activeStream() else { return }
        stream.sendFireAndForget(Self.encodeKeyEvent(keysym: keysym, down: down))
    }

    public func sendKeyTap(keysym: UInt32) {
        sendKeyEvent(keysym: keysym, down: true)
        sendKeyEvent(keysym: keysym, down: false)
    }

    public func sendKeyCombo(modifiers: [UInt32], keysym: UInt32) {
        for mod in modifiers {
            sendKeyEvent(keysym: mod, down: true)
        }
        sendKeyEvent(keysym: keysym, down: true)
        sendKeyEvent(keysym: keysym, down: false)
        for mod in modifiers.reversed() {
            sendKeyEvent(keysym: mod, down: false)
        }
    }

    /// Sends a modifier+key shortcut and awaits socket flush + clean modifier release
    /// so subsequent `disconnect()` never drops unsent lock packets or leaves modifiers stuck.
    public func sendKeyComboAndFlush(modifiers: [UInt32], keysym: UInt32) async {
        guard let stream = activeStream() else { return }

        var modsDown = Data(capacity: modifiers.count * 8)
        for mod in modifiers {
            modsDown.append(Self.encodeKeyEvent(keysym: mod, down: true))
        }
        if !modsDown.isEmpty {
            try? await stream.send(modsDown)
            try? await Task.sleep(nanoseconds: 35_000_000)
        }

        var keyTap = Data(capacity: 16)
        keyTap.append(Self.encodeKeyEvent(keysym: keysym, down: true))
        keyTap.append(Self.encodeKeyEvent(keysym: keysym, down: false))
        try? await stream.send(keyTap)
        try? await Task.sleep(nanoseconds: 35_000_000)

        var modsUp = Data(capacity: modifiers.count * 8)
        for mod in modifiers.reversed() {
            modsUp.append(Self.encodeKeyEvent(keysym: mod, down: false))
        }
        if !modsUp.isEmpty {
            try? await stream.send(modsUp)
        }
        try? await Task.sleep(nanoseconds: 160_000_000)
    }

    /// Sends macOS's built-in ⌃⌘Q Lock Screen shortcut and awaits flush before disconnect.
    public func sendLockScreenShortcutAndFlush() async {
        await sendKeyComboAndFlush(
            modifiers: Self.lockScreenShortcut.modifiers,
            keysym: Self.lockScreenShortcut.keysym
        )
    }

    public func sendText(_ text: String, modifiers: [UInt32] = []) {
        let syms = RFBKeysym.keysyms(for: text)
        for sym in syms {
            if modifiers.isEmpty {
                sendKeyTap(keysym: sym)
            } else {
                sendKeyCombo(modifiers: modifiers, keysym: sym)
            }
        }
    }

    public func sendClientCutText(_ text: String) {
        guard let stream = activeStream() else { return }
        let latin1 = text.data(using: .isoLatin1) ?? Data(text.utf8)
        var msg = Data(capacity: 8 + latin1.count)
        msg.append(6) // ClientCutText
        msg.append(contentsOf: [0, 0, 0])
        msg.appendBigEndian(UInt32(latin1.count))
        msg.append(latin1)
        stream.sendFireAndForget(msg)
    }

    public func requestFullRefresh() {
        guard let stream = activeStream() else { return }
        let (w, h) = currentDimensions()
        guard w > 0, h > 0 else { return }
        stream.sendFireAndForget(makeFramebufferUpdateRequest(incremental: false, x: 0, y: 0, width: w, height: h))
    }

    // MARK: - Protocol Session Loop

    private func runSession(config: RFBConnectionConfig) async {
        do {
            let trimmedHost = config.host.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedHost.isEmpty else {
                throw RFBClientError.invalidEndpoint(config.host)
            }
            let conn = try NWConnectionStream(host: trimmedHost, port: config.port)
            lock.withLock {
                stream = conn
            }

            try await conn.connect()

            // 1. ProtocolVersion handshake
            let versionData = try await conn.readExactly(12)
            guard let serverVersion = String(data: versionData, encoding: .ascii),
                  serverVersion.hasPrefix("RFB "),
                  serverVersion.count == 12 else {
                throw RFBClientError.invalidProtocolVersion(String(decoding: versionData, as: UTF8.self))
            }

            let negotiatedMinor = negotiateProtocolMinor(serverVersion: serverVersion)
            let clientVersion = negotiatedMinor >= 8 ? "RFB 003.008\n" : (negotiatedMinor == 7 ? "RFB 003.007\n" : "RFB 003.003\n")
            try await conn.send(Data(clientVersion.utf8))

            // 2. Security negotiation
            emitState(.authenticating)
            try await performSecurityHandshake(conn: conn, minorVersion: negotiatedMinor, config: config)

            // 3. ClientInit & ServerInit
            try await conn.send(Data([config.sharedSession ? 1 : 0]))

            let fbWidth = Int(try await conn.readUInt16BE())
            let fbHeight = Int(try await conn.readUInt16BE())
            _ = try await conn.readExactly(16) // Server default PixelFormat
            let nameLen = Int(try await conn.readUInt32BE())
            let nameData = nameLen > 0 ? try await conn.readExactly(min(nameLen, 4096)) : Data()
            if nameLen > 4096 {
                _ = try await conn.readExactly(nameLen - 4096)
            }
            let desktopName = String(data: nameData, encoding: .utf8) ?? config.host

            let fb = RFBFramebuffer(width: fbWidth, height: fbHeight)
            lock.withLock {
                self.framebuffer = fb
                self.desktopWidth = fbWidth
                self.desktopHeight = fbHeight
                self.isConnected = true
            }

            // 4. Configure PixelFormat (32-bit little-endian BGRX) & Encodings
            try await conn.send(makeSetPixelFormatBGRA32())
            try await conn.send(makeSetEncodings([
                16,    // ZRLE
                1,     // CopyRect
                6,     // Zlib
                0,     // Raw
                -223   // DesktopSize pseudo-encoding
            ]))

            emitState(.connected(desktopName: desktopName, width: fbWidth, height: fbHeight))

            // 5. Request initial full framebuffer
            try await conn.send(makeFramebufferUpdateRequest(incremental: false, x: 0, y: 0, width: fbWidth, height: fbHeight))

            // 6. Server-to-client message loop
            while !Task.isCancelled {
                let messageType = try await conn.readUInt8()
                switch messageType {
                case 0: // FramebufferUpdate
                    _ = try await conn.readUInt8() // padding
                    let rectCount = Int(try await conn.readUInt16BE())
                    var resizedTo: (Int, Int)?

                    for _ in 0..<rectCount {
                        let rx = Int(try await conn.readUInt16BE())
                        let ry = Int(try await conn.readUInt16BE())
                        let rw = Int(try await conn.readUInt16BE())
                        let rh = Int(try await conn.readUInt16BE())
                        let encoding = try await conn.readInt32BE()
                        let rect = RFBRect(x: rx, y: ry, width: rw, height: rh)

                        switch encoding {
                        case 0: // Raw
                            let byteCount = rw * rh * 4
                            let rawPixels = try await conn.readExactly(byteCount)
                            try fb.applyRaw(rect: rect, data: rawPixels)

                        case 1: // CopyRect
                            let srcX = Int(try await conn.readUInt16BE())
                            let srcY = Int(try await conn.readUInt16BE())
                            try fb.applyCopyRect(rect: rect, srcX: srcX, srcY: srcY)

                        case 6: // Zlib
                            let len = Int(try await conn.readUInt32BE())
                            let compressed = try await conn.readExactly(len)
                            try fb.applyZlib(rect: rect, compressedData: compressed)

                        case 16: // ZRLE
                            let len = Int(try await conn.readUInt32BE())
                            let compressed = try await conn.readExactly(len)
                            try fb.applyZRLE(rect: rect, compressedData: compressed)

                        case -223: // DesktopSize pseudo-encoding
                            fb.resize(width: rw, height: rh)
                            lock.withLock {
                                self.desktopWidth = rw
                                self.desktopHeight = rh
                            }
                            resizedTo = (rw, rh)

                        default:
                            throw RFBClientError.protocolError("Unsupported RFB encoding \(encoding).")
                        }
                    }

                    if let (newW, newH) = resizedTo {
                        emitState(.connected(desktopName: desktopName, width: newW, height: newH))
                        try await conn.send(makeFramebufferUpdateRequest(incremental: false, x: 0, y: 0, width: newW, height: newH))
                    } else {
                        if let image = fb.makeCGImage() {
                            onFramebufferUpdate?(image, fb.width, fb.height)
                        }
                        try await conn.send(makeFramebufferUpdateRequest(incremental: true, x: 0, y: 0, width: fb.width, height: fb.height))
                    }

                case 1: // SetColourMapEntries
                    _ = try await conn.readUInt8() // padding
                    _ = try await conn.readUInt16BE() // firstColor
                    let count = Int(try await conn.readUInt16BE())
                    if count > 0 {
                        _ = try await conn.readExactly(count * 6)
                    }

                case 2: // Bell
                    break

                case 3: // ServerCutText
                    _ = try await conn.readExactly(3) // padding
                    let len = Int(try await conn.readUInt32BE())
                    if len > 0 {
                        let textData = try await conn.readExactly(len)
                        if let text = String(data: textData, encoding: .utf8) ?? String(data: textData, encoding: .isoLatin1) {
                            onServerClipboard?(text)
                        }
                    }

                default:
                    throw RFBClientError.protocolError("Unexpected server message type \(messageType).")
                }
            }
        } catch {
            let (stopping, currentStream) = lock.withLock { () -> (Bool, NWConnectionStream?) in
                let s = isStopping
                isConnected = false
                let cs = stream
                stream = nil
                return (s, cs)
            }

            currentStream?.close()
            if !stopping && !Task.isCancelled {
                emitState(.failed(error.localizedDescription))
            }
        }
    }

    private func performSecurityHandshake(
        conn: NWConnectionStream,
        minorVersion: Int,
        config: RFBConnectionConfig
    ) async throws {
        let selectedType: UInt8

        if minorVersion >= 7 {
            let count = Int(try await conn.readUInt8())
            if count == 0 {
                let reason = try await readRFBString(conn: conn)
                throw RFBClientError.authenticationFailed(reason)
            }
            let offered = Array(try await conn.readExactly(count))
            selectedType = try selectSecurityType(offered: offered, config: config)
            try await conn.send(Data([selectedType]))
        } else {
            let serverType = try await conn.readUInt32BE()
            if serverType == 0 {
                let reason = try await readRFBString(conn: conn)
                throw RFBClientError.authenticationFailed(reason)
            }
            selectedType = UInt8(truncatingIfNeeded: serverType)
        }

        switch selectedType {
        case 1: // None
            break

        case 2: // VNC DES Auth
            guard !config.password.isEmpty else {
                throw RFBAuthError.missingPassword
            }
            let challenge = try await conn.readExactly(16)
            let response = try RFBAuth.makeVNCResponse(challenge: challenge, password: config.password)
            try await conn.send(response)

        case 30: // Apple Diffie-Hellman (macOS Screen Sharing)
            let generator = try await conn.readUInt16BE()
            let keyLength = Int(try await conn.readUInt16BE())
            guard keyLength > 0 && keyLength <= 1024 else {
                throw RFBAuthError.invalidChallengeLength
            }
            let prime = try await conn.readExactly(keyLength)
            let serverPub = try await conn.readExactly(keyLength)
            let challenge = RFBAuth.ARDChallenge(
                generator: generator,
                keyLength: keyLength,
                prime: prime,
                serverPublicKey: serverPub
            )
            let response = try RFBAuth.makeARDResponse(
                challenge: challenge,
                username: config.username,
                password: config.password
            )
            try await conn.send(response)

        default:
            throw RFBClientError.unsupportedSecurityTypes([selectedType])
        }

        // SecurityResult is sent in RFB 3.8 for all types, and in 3.3/3.7 for auth types != None
        if minorVersion >= 8 || selectedType != 1 {
            let status = try await conn.readUInt32BE()
            if status != 0 {
                let reason: String
                if minorVersion >= 8 {
                    reason = (try? await readRFBString(conn: conn)) ?? ""
                } else {
                    reason = ""
                }
                throw RFBClientError.authenticationFailed(reason)
            }
        }
    }

    internal func selectSecurityType(offered: [UInt8], config: RFBConnectionConfig) throws -> UInt8 {
        if offered.contains(30) && !config.username.isEmpty {
            return 30
        }
        if offered.contains(2) && !config.password.isEmpty {
            return 2
        }
        if offered.contains(1) {
            return 1
        }
        if offered.contains(30) {
            throw RFBAuthError.missingUsername
        }
        if offered.contains(2) {
            throw RFBAuthError.missingPassword
        }
        throw RFBClientError.unsupportedSecurityTypes(offered)
    }

    private func negotiateProtocolMinor(serverVersion: String) -> Int {
        // Format: "RFB XXX.YYY\n" (Apple Screen Sharing advertises "RFB 003.889\n")
        let parts = serverVersion.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "RFB ", with: "")
            .split(separator: ".")
        guard parts.count == 2, let major = Int(parts[0]), let minor = Int(parts[1]) else {
            return 8
        }
        if major > 3 { return 8 }
        if minor >= 8 { return 8 }
        if minor == 7 { return 7 }
        return 3
    }

    private func readRFBString(conn: NWConnectionStream) async throws -> String {
        let len = Int(try await conn.readUInt32BE())
        guard len > 0 else { return "" }
        let data = try await conn.readExactly(min(len, 4096))
        return String(data: data, encoding: .utf8) ?? ""
    }

    private func makeSetPixelFormatBGRA32() -> Data {
        var msg = Data(capacity: 20)
        msg.append(0) // SetPixelFormat
        msg.append(contentsOf: [0, 0, 0]) // padding
        msg.append(32) // bitsPerPixel
        msg.append(24) // depth
        msg.append(0)  // bigEndian = false (little-endian)
        msg.append(1)  // trueColor = true
        msg.appendBigEndian(UInt16(255)) // redMax
        msg.appendBigEndian(UInt16(255)) // greenMax
        msg.appendBigEndian(UInt16(255)) // blueMax
        msg.append(16) // redShift
        msg.append(8)  // greenShift
        msg.append(0)  // blueShift
        msg.append(contentsOf: [0, 0, 0]) // padding
        return msg
    }

    private func makeSetEncodings(_ encodings: [Int32]) -> Data {
        var msg = Data(capacity: 4 + encodings.count * 4)
        msg.append(2) // SetEncodings
        msg.append(0) // padding
        msg.appendBigEndian(UInt16(encodings.count))
        for enc in encodings {
            msg.appendBigEndian(UInt32(bitPattern: enc))
        }
        return msg
    }

    private func makeFramebufferUpdateRequest(
        incremental: Bool,
        x: Int,
        y: Int,
        width: Int,
        height: Int
    ) -> Data {
        var msg = Data(capacity: 10)
        msg.append(3) // FramebufferUpdateRequest
        msg.append(incremental ? 1 : 0)
        msg.appendBigEndian(UInt16(max(0, min(65535, x))))
        msg.appendBigEndian(UInt16(max(0, min(65535, y))))
        msg.appendBigEndian(UInt16(max(0, min(65535, width))))
        msg.appendBigEndian(UInt16(max(0, min(65535, height))))
        return msg
    }

    private func activeStream() -> NWConnectionStream? {
        lock.lock()
        defer { lock.unlock() }
        return isConnected ? stream : nil
    }

    private func currentDimensions() -> (Int, Int) {
        lock.lock()
        defer { lock.unlock() }
        return (desktopWidth, desktopHeight)
    }

    private func emitState(_ state: RFBConnectionState) {
        onStateChange?(state)
    }
}

private extension Data {
    mutating func appendBigEndian(_ value: UInt16) {
        append(UInt8((value >> 8) & 0xFF))
        append(UInt8(value & 0xFF))
    }

    mutating func appendBigEndian(_ value: UInt32) {
        append(UInt8((value >> 24) & 0xFF))
        append(UInt8((value >> 16) & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
        append(UInt8(value & 0xFF))
    }
}

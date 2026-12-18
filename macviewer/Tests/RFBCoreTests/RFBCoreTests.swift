import CommonCrypto
import CryptoKit
import Foundation
import Network
import XCTest
import zlib
@testable import RFBCore

final class RFBCoreTests: XCTestCase {

    // MARK: - BigUInt Tests

    func testBigUIntArithmeticAndModPow() {
        // Known small values: 2^100 mod 1_000_000_007 = 976371285
        let base = BigUInt(2)
        let exp = BigUInt(100)
        let mod = BigUInt(1_000_000_007)
        XCTAssertEqual(base.modPow(exp, modulus: mod), BigUInt(976_371_285))

        // Multi-limb multiplication and division round-trip
        let a = BigUInt(bigEndianData: Data([
            0xDE, 0xAD, 0xBE, 0xEF, 0x12, 0x34, 0x56, 0x78,
            0x9A, 0xBC, 0xDE, 0xF0, 0xFE, 0xDC, 0xBA, 0x98
        ]))
        let b = BigUInt(bigEndianData: Data([
            0x01, 0x23, 0x45, 0x67, 0x89, 0xAB, 0xCD, 0xEF, 0x11, 0x22
        ]))
        let (q, r) = a.quotientAndRemainder(dividingBy: b)
        XCTAssertTrue(r < b)
        XCTAssertEqual(q * b + r, a)
    }

    func testBigUIntDiffieHellman1024BitAgreement() {
        // RFC 2409 / Oakley Group 2 1024-bit MODP prime
        let primeHex =
            "FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD1" +
            "29024E088A67CC74020BBEA63B139B22514A08798E3404DD" +
            "EF9519B3CD3A431B302B0A6DF25F14374FE1356D6D51C245" +
            "E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7ED" +
            "EE386BFB5A899FA5AE9F24117C4B1FE649286651ECE65381" +
            "FFFFFFFFFFFFFFFF"
        let primeData = Data(hexString: primeHex)!
        XCTAssertEqual(primeData.count, 128)

        let p = BigUInt(bigEndianData: primeData)
        let g = BigUInt(2)
        let privA = BigUInt(bigEndianData: Data((1...128).map { UInt8(($0 * 37) & 0xFF) }))
        let privB = BigUInt(bigEndianData: Data((1...128).map { UInt8(($0 * 53 + 7) & 0xFF) }))

        let pubA = g.modPow(privA, modulus: p)
        let pubB = g.modPow(privB, modulus: p)
        let secretA = pubB.modPow(privA, modulus: p)
        let secretB = pubA.modPow(privB, modulus: p)

        XCTAssertEqual(secretA, secretB)
        XCTAssertEqual(secretA.bigEndianData(paddedTo: 128), secretB.bigEndianData(paddedTo: 128))
    }

    // MARK: - Apple Diffie-Hellman (Type 30) & VNC DES (Type 2) Auth Tests

    func testARDType30RoundTripDecryption() throws {
        let primeHex =
            "FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD1" +
            "29024E088A67CC74020BBEA63B139B22514A08798E3404DD" +
            "EF9519B3CD3A431B302B0A6DF25F14374FE1356D6D51C245" +
            "E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7ED" +
            "EE386BFB5A899FA5AE9F24117C4B1FE649286651ECE65381" +
            "FFFFFFFFFFFFFFFF"
        let primeData = Data(hexString: primeHex)!
        let p = BigUInt(bigEndianData: primeData)
        let g = BigUInt(2)

        // Simulated macOS Screen Sharing server keypair
        let serverPriv = BigUInt(bigEndianData: Data(repeating: 0x2B, count: 64))
        let serverPubData = g.modPow(serverPriv, modulus: p).bigEndianData(paddedTo: 128)

        let challenge = RFBAuth.ARDChallenge(
            generator: 2,
            keyLength: 128,
            prime: primeData,
            serverPublicKey: serverPubData
        )

        let response = try RFBAuth.makeARDResponse(
            challenge: challenge,
            username: "macuser",
            password: "s3cret-password!"
        )
        XCTAssertEqual(response.count, 128 + 128)

        let ciphertext = Data(response.prefix(128))
        let clientPubData = Data(response.suffix(128))

        // Server derives shared secret S = clientPub ^ serverPriv mod p
        let clientPub = BigUInt(bigEndianData: clientPubData)
        let serverShared = clientPub.modPow(serverPriv, modulus: p).bigEndianData(paddedTo: 128)
        let serverAESKey = Data(Insecure.MD5.hash(data: serverShared))

        let decrypted = try RFBAuth.aes128ECB(operation: CCOperation(kCCDecrypt), key: serverAESKey, input: ciphertext)
        XCTAssertEqual(decrypted.count, 128)

        let userField = decrypted.prefix(64)
        let passField = decrypted.suffix(64)
        let parsedUser = String(decoding: userField.prefix { $0 != 0 }, as: UTF8.self)
        let parsedPass = String(decoding: passField.prefix { $0 != 0 }, as: UTF8.self)

        XCTAssertEqual(parsedUser, "macuser")
        XCTAssertEqual(parsedPass, "s3cret-password!")
    }

    func testVNCAuthDESBitReversalAndEncryption() throws {
        XCTAssertEqual(RFBAuth.reverseBits(0b1000_0000), 0b0000_0001)
        XCTAssertEqual(RFBAuth.reverseBits(0b1011_0100), 0b0010_1101)

        let challenge = Data((0..<16).map { UInt8($0) })
        let response1 = try RFBAuth.makeVNCResponse(challenge: challenge, password: "testpass")
        let response2 = try RFBAuth.makeVNCResponse(challenge: challenge, password: "testpass_extra_ignored")
        XCTAssertEqual(response1.count, 16)
        // VNC DES auth truncates passwords to 8 bytes per RFC 6143
        XCTAssertEqual(response1, response2)
        XCTAssertNotEqual(response1, challenge)
    }

    // MARK: - Keysym Mapping Tests

    func testKeysymMapping() {
        XCTAssertEqual(RFBKeysym.keysyms(for: "Ab1!"), [0x41, 0x62, 0x31, 0x21])
        XCTAssertEqual(RFBKeysym.keysyms(for: "a\r\nb\tc"), [0x61, RFBKeysym.returnKey, 0x62, RFBKeysym.tab, 0x63])
        // Non-ASCII Unicode scalar uses 0x01000000 | codepoint
        XCTAssertEqual(RFBKeysym.keysyms(for: "中"), [0x0100_4E2D])
    }

    // MARK: - Framebuffer Decoder Tests (Raw, CopyRect, Zlib, ZRLE, DesktopSize)

    func testFramebufferRawCopyRectAndResize() throws {
        let fb = RFBFramebuffer(width: 4, height: 4)
        // Paint top-left 2x2 with BGRX = (10, 20, 30, 255)
        let rawPixels = Data([
            10, 20, 30, 255,  11, 21, 31, 255,
            12, 22, 32, 255,  13, 23, 33, 255
        ])
        try fb.applyRaw(rect: RFBRect(x: 0, y: 0, width: 2, height: 2), data: rawPixels)
        XCTAssertEqual(Array(fb.pixels[0..<4]), [10, 20, 30, 255])

        // Overlapping CopyRect shift down-right by (1, 1)
        try fb.applyCopyRect(rect: RFBRect(x: 1, y: 1, width: 2, height: 2), srcX: 0, srcY: 0)
        // Pixel at (1, 1) should equal old (0, 0) = [10, 20, 30, 255]
        let off11 = (1 * 4 + 1) * 4
        XCTAssertEqual(Array(fb.pixels[off11..<(off11 + 4)]), [10, 20, 30, 255])
        // Pixel at (2, 2) should equal old (1, 1) = [13, 23, 33, 255]
        let off22 = (2 * 4 + 2) * 4
        XCTAssertEqual(Array(fb.pixels[off22..<(off22 + 4)]), [13, 23, 33, 255])

        let img = fb.makeCGImage()
        XCTAssertNotNil(img)
        XCTAssertEqual(img?.width, 4)
        XCTAssertEqual(img?.height, 4)

        fb.resize(width: 8, height: 6)
        XCTAssertEqual(fb.width, 8)
        XCTAssertEqual(fb.height, 6)
        XCTAssertEqual(fb.pixels.count, 8 * 6 * 4)
    }

    func testFramebufferZRLESubencodings() throws {
        let fb = RFBFramebuffer(width: 4, height: 4)

        // 1) Solid tile (subencoding = 1), BGR = (5, 10, 200)
        let solidPayload = Data([1, 5, 10, 200])
        try fb.applyZRLE(rect: RFBRect(x: 0, y: 0, width: 4, height: 4), compressedData: try zlibCompress(solidPayload))
        XCTAssertEqual(Array(fb.pixels[0..<4]), [5, 10, 200, 255])
        XCTAssertEqual(Array(fb.pixels[(15 * 4)..<(16 * 4)]), [5, 10, 200, 255])

        // 2) Packed 2-color palette (subencoding = 2, 1bpp) on 2x2 rect at (0,0)
        // Palette[0] = (1,2,3), Palette[1] = (4,5,6)
        // Row 0: bits 0,1 -> 0b0100_0000 = 0x40
        // Row 1: bits 1,0 -> 0b1000_0000 = 0x80
        let palettePayload = Data([2, 1, 2, 3, 4, 5, 6, 0x40, 0x80])
        // Use a fresh framebuffer because zlib stream is stateful across rectangles
        let fb2 = RFBFramebuffer(width: 4, height: 4)
        try fb2.applyZRLE(rect: RFBRect(x: 0, y: 0, width: 2, height: 2), compressedData: try zlibCompress(palettePayload))
        XCTAssertEqual(Array(fb2.pixels[0..<4]), [1, 2, 3, 255])       // (0,0)
        XCTAssertEqual(Array(fb2.pixels[4..<8]), [4, 5, 6, 255])       // (1,0)
        XCTAssertEqual(Array(fb2.pixels[16..<20]), [4, 5, 6, 255])     // (0,1)
        XCTAssertEqual(Array(fb2.pixels[20..<24]), [1, 2, 3, 255])     // (1,1)

        // 3) Plain RLE (subencoding = 128) on 4x1 rect: 3 pixels of (9,8,7), 1 pixel of (6,5,4)
        let rlePayload = Data([128, 9, 8, 7, 2, 6, 5, 4, 0])
        let fb3 = RFBFramebuffer(width: 4, height: 1)
        try fb3.applyZRLE(rect: RFBRect(x: 0, y: 0, width: 4, height: 1), compressedData: try zlibCompress(rlePayload))
        XCTAssertEqual(Array(fb3.pixels[0..<4]), [9, 8, 7, 255])
        XCTAssertEqual(Array(fb3.pixels[8..<12]), [9, 8, 7, 255])
        XCTAssertEqual(Array(fb3.pixels[12..<16]), [6, 5, 4, 255])
    }

    // MARK: - Display Viewport Optimization Tests

    func testDisplayViewportReadableAndLargeScaling() {
        let ipadLandscape = CGSize(width: 1194, height: 834)
        let iphonePortrait = CGSize(width: 393, height: 852)

        // Mac mini sending 2048x1152 logical pixels
        let macLogical = CGSize(width: 2048, height: 1152)
        let fitIPad = DisplayViewportMath.targetScale(mode: .fit, remoteSize: macLogical, viewportSize: ipadLandscape, isCompactPhone: false)
        let fillIPad = DisplayViewportMath.targetScale(mode: .fill, remoteSize: macLogical, viewportSize: ipadLandscape, isCompactPhone: false)
        let readableIPad = DisplayViewportMath.targetScale(mode: .readable, remoteSize: macLogical, viewportSize: ipadLandscape, isCompactPhone: false)
        let largeIPad = DisplayViewportMath.targetScale(mode: .largeText, remoteSize: macLogical, viewportSize: ipadLandscape, isCompactPhone: false)

        XCTAssertEqual(fitIPad, 1194.0 / 2048.0, accuracy: 0.001)
        XCTAssertEqual(fillIPad, 834.0 / 1152.0, accuracy: 0.001)
        XCTAssertEqual(readableIPad, 1.0, accuracy: 0.001)
        XCTAssertEqual(largeIPad, 1.35, accuracy: 0.001)
        XCTAssertGreaterThan(readableIPad, fitIPad * 1.5)

        // On iPhone portrait, Readable makes fonts ~5.5x larger than Fit
        let fitIPhone = DisplayViewportMath.targetScale(mode: .fit, remoteSize: macLogical, viewportSize: iphonePortrait, isCompactPhone: true)
        let readableIPhone = DisplayViewportMath.targetScale(mode: .readable, remoteSize: macLogical, viewportSize: iphonePortrait, isCompactPhone: true)
        XCTAssertEqual(readableIPhone, 1.10, accuracy: 0.001)
        XCTAssertGreaterThan(readableIPhone, fitIPhone * 5.0)

        // 4K HiDPI 2x framebuffer (4096x2304) adjusts for 2x backing scale -> 0.50 on iPad (native 2x Retina sharpness)
        let mac4K = CGSize(width: 4096, height: 2304)
        let readable4K = DisplayViewportMath.targetScale(mode: .readable, remoteSize: mac4K, viewportSize: ipadLandscape, isCompactPhone: false)
        XCTAssertEqual(readable4K, 0.50, accuracy: 0.001)

        // Initial offset centers horizontally and biases top-center vertically
        let offset = DisplayViewportMath.initialContentOffset(remoteSize: macLogical, zoomScale: readableIPad, viewportSize: ipadLandscape)
        XCTAssertEqual(offset.x, (2048.0 - 1194.0) * 0.5, accuracy: 0.5)
        XCTAssertEqual(offset.y, (1152.0 - 834.0) * 0.20, accuracy: 0.5)
    }

    // MARK: - End-to-End Loopback RFB 3.889 + ARD Type 30 Integration Test

    func testLoopbackARD30ClientServerSession() async throws {
        let server = try MockARDServer(expectedUser: "alex", expectedPass: "macviewer-pass")
        let port = try await server.start()
        defer { server.stop() }

        let client = RFBClient()
        let connectedExp = expectation(description: "Client connects via ARD Type 30")
        let frameExp = expectation(description: "Client receives initial framebuffer")
        let pointerExp = expectation(description: "Server receives pointer click")
        let keyExp = expectation(description: "Server receives keyboard keysym")

        final class CaptureBox: @unchecked Sendable {
            let lock = NSLock()
            var capturedImage: CGImage?
            var didFulfillConnect = false
            var didFulfillFrame = false
        }
        let box = CaptureBox()

        server.onPointerEvent = { x, y, mask in
            if x == 12 && y == 7 && mask == 1 {
                pointerExp.fulfill()
            }
        }
        server.onKeyEvent = { keysym, down in
            if keysym == UInt32(Character("x").asciiValue!) && down {
                keyExp.fulfill()
            }
        }

        client.onStateChange = { state in
            if case .connected(let name, let w, let h) = state {
                XCTAssertEqual(name, "MockMac")
                XCTAssertEqual(w, 16)
                XCTAssertEqual(h, 12)
                box.lock.withLock {
                    if !box.didFulfillConnect {
                        box.didFulfillConnect = true
                        connectedExp.fulfill()
                    }
                }
            }
        }

        client.onFramebufferUpdate = { img, w, h in
            XCTAssertEqual(w, 16)
            XCTAssertEqual(h, 12)
            box.lock.withLock {
                if !box.didFulfillFrame {
                    box.didFulfillFrame = true
                    box.capturedImage = img
                    frameExp.fulfill()
                }
            }
        }

        client.connect(config: RFBConnectionConfig(
            host: "127.0.0.1",
            port: port,
            username: "alex",
            password: "macviewer-pass"
        ))

        await fulfillment(of: [connectedExp, frameExp], timeout: 6.0)
        XCTAssertNotNil(box.lock.withLock { box.capturedImage })

        // Send a tap-click and a keyboard character to verify bidirectional control
        client.sendClick(x: 12, y: 7, button: .left, count: 1)
        client.sendText("x")

        await fulfillment(of: [pointerExp, keyExp], timeout: 4.0)
        client.disconnect()
    }

    // MARK: - Helpers

    private func zlibCompress(_ data: Data) throws -> Data {
        var stream = z_stream()
        XCTAssertEqual(deflateInit_(&stream, Z_DEFAULT_COMPRESSION, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)), Z_OK)
        defer { deflateEnd(&stream) }

        var out = [UInt8](repeating: 0, count: max(128, data.count * 2))
        let outCap = out.count
        var written = 0
        data.withUnsafeBytes { inPtr in
            out.withUnsafeMutableBytes { outPtr in
                stream.next_in = UnsafeMutablePointer(mutating: inPtr.bindMemory(to: Bytef.self).baseAddress!)
                stream.avail_in = uInt(data.count)
                stream.next_out = outPtr.bindMemory(to: Bytef.self).baseAddress!
                stream.avail_out = uInt(outCap)
                let rc = deflate(&stream, Z_SYNC_FLUSH)
                XCTAssertEqual(rc, Z_OK)
                written = outCap - Int(stream.avail_out)
            }
        }
        return Data(out[0..<written])
    }
}

// MARK: - In-Process Mock macOS Screen Sharing Server (RFB 3.889 + Type 30)

private final class MockARDServer: @unchecked Sendable {
    let expectedUser: String
    let expectedPass: String
    var onPointerEvent: ((Int, Int, UInt8) -> Void)?
    var onKeyEvent: ((UInt32, Bool) -> Void)?

    private let listener: NWListener
    private let queue = DispatchQueue(label: "mock.ard.server")
    private var activeConnection: NWConnection?

    init(expectedUser: String, expectedPass: String) throws {
        self.expectedUser = expectedUser
        self.expectedPass = expectedPass
        self.listener = try NWListener(using: .tcp, on: .any)
    }

    func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { cont in
            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    if let port = self?.listener.port?.rawValue {
                        cont.resume(returning: port)
                    }
                case .failed(let err):
                    cont.resume(throwing: err)
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] conn in
                self?.activeConnection = conn
                conn.start(queue: self?.queue ?? .global())
                Task { await self?.handleClient(conn) }
            }
            listener.start(queue: queue)
        }
    }

    func stop() {
        activeConnection?.cancel()
        listener.cancel()
    }

    private func handleClient(_ conn: NWConnection) async {
        let reader = ConnReader(conn: conn)
        do {
            // 1. Send macOS Screen Sharing version banner
            try await send(conn, Data("RFB 003.889\n".utf8))
            _ = try await reader.read(12)

            // 2. Offer ARD Type 30
            try await send(conn, Data([1, 30]))
            let chosen = try await reader.read(1)[0]
            guard chosen == 30 else { return }

            // 3. Send 1024-bit DH challenge
            let primeHex =
                "FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD1" +
                "29024E088A67CC74020BBEA63B139B22514A08798E3404DD" +
                "EF9519B3CD3A431B302B0A6DF25F14374FE1356D6D51C245" +
                "E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7ED" +
                "EE386BFB5A899FA5AE9F24117C4B1FE649286651ECE65381" +
                "FFFFFFFFFFFFFFFF"
            let primeData = Data(hexString: primeHex)!
            let p = BigUInt(bigEndianData: primeData)
            let serverPriv = BigUInt(bigEndianData: Data(repeating: 0x3A, count: 48))
            let serverPub = BigUInt(2).modPow(serverPriv, modulus: p).bigEndianData(paddedTo: 128)

            var challenge = Data([0x00, 0x02, 0x00, 0x80])
            challenge.append(primeData)
            challenge.append(serverPub)
            try await send(conn, challenge)

            // 4. Read & verify client ARD response
            let resp = try await reader.read(256)
            let cipher = Data(resp.prefix(128))
            let clientPub = BigUInt(bigEndianData: Data(resp.suffix(128)))
            let shared = clientPub.modPow(serverPriv, modulus: p).bigEndianData(paddedTo: 128)
            let key = Data(Insecure.MD5.hash(data: shared))
            let plain = try RFBAuth.aes128ECB(operation: CCOperation(kCCDecrypt), key: key, input: cipher)
            let user = String(decoding: plain.prefix(64).prefix { $0 != 0 }, as: UTF8.self)
            let pass = String(decoding: plain.suffix(64).prefix { $0 != 0 }, as: UTF8.self)

            if user == expectedUser && pass == expectedPass {
                try await send(conn, Data([0, 0, 0, 0]))
            } else {
                try await send(conn, Data([0, 0, 0, 1, 0, 0, 0, 4]) + Data("fail".utf8))
                return
            }

            // 5. ClientInit + ServerInit (16x12 "MockMac")
            _ = try await reader.read(1)
            var serverInit = Data([0, 16, 0, 12])
            serverInit.append(Data(repeating: 0, count: 16)) // default pixel format
            let name = Data("MockMac".utf8)
            serverInit.append(contentsOf: [0, 0, 0, UInt8(name.count)])
            serverInit.append(name)
            try await send(conn, serverInit)

            // 6. Client message loop
            var sentInitialFrame = false
            while true {
                let msgType = try await reader.read(1)[0]
                switch msgType {
                case 0: // SetPixelFormat
                    _ = try await reader.read(19)
                case 2: // SetEncodings
                    let hdr = try await reader.read(3)
                    let count = (Int(hdr[1]) << 8) | Int(hdr[2])
                    _ = try await reader.read(count * 4)
                case 3: // FramebufferUpdateRequest
                    _ = try await reader.read(9)
                    if !sentInitialFrame {
                        sentInitialFrame = true
                        var update = Data([0, 0, 0, 1]) // FramebufferUpdate, 1 rect
                        update.append(contentsOf: [0, 0, 0, 0, 0, 16, 0, 12]) // x=0,y=0,w=16,h=12
                        update.append(contentsOf: [0, 0, 0, 0]) // Raw encoding
                        // 16*12 solid teal BGRX pixels
                        for _ in 0..<(16 * 12) {
                            update.append(contentsOf: [0xE0, 0xB0, 0x20, 0xFF])
                        }
                        try await send(conn, update)
                    }
                case 4: // KeyEvent
                    let payload = try await reader.read(7)
                    let down = payload[0] != 0
                    let keysym = (UInt32(payload[3]) << 24) | (UInt32(payload[4]) << 16) | (UInt32(payload[5]) << 8) | UInt32(payload[6])
                    onKeyEvent?(keysym, down)
                case 5: // PointerEvent
                    let payload = try await reader.read(5)
                    let mask = payload[0]
                    let x = (Int(payload[1]) << 8) | Int(payload[2])
                    let y = (Int(payload[3]) << 8) | Int(payload[4])
                    onPointerEvent?(x, y, mask)
                default:
                    return
                }
            }
        } catch {
            // Connection ended
        }
    }

    private func send(_ conn: NWConnection, _ data: Data) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            conn.send(content: data, completion: .contentProcessed { err in
                if let err { cont.resume(throwing: err) } else { cont.resume() }
            })
        }
    }
}

private final class ConnReader: @unchecked Sendable {
    let conn: NWConnection
    var buf = Data()
    init(conn: NWConnection) { self.conn = conn }

    func read(_ count: Int) async throws -> Data {
        while buf.count < count {
            let chunk: Data = try await withCheckedThrowingContinuation { cont in
                conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, err in
                    if let err { cont.resume(throwing: err) }
                    else if let data, !data.isEmpty { cont.resume(returning: data) }
                    else if isComplete { cont.resume(throwing: RFBClientError.connectionClosed) }
                    else { cont.resume(throwing: RFBClientError.connectionClosed) }
                }
            }
            buf.append(chunk)
        }
        let slice = Data(buf.prefix(count))
        buf.removeFirst(count)
        return slice
    }
}

private extension Data {
    init?(hexString: String) {
        let chars = Array(hexString)
        guard chars.count % 2 == 0 else { return nil }
        var bytes = [UInt8]()
        bytes.reserveCapacity(chars.count / 2)
        for i in stride(from: 0, to: chars.count, by: 2) {
            guard let byte = UInt8(String(chars[i...(i + 1)]), radix: 16) else { return nil }
            bytes.append(byte)
        }
        self = Data(bytes)
    }
}

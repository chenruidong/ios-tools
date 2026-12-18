import CoreGraphics
import Foundation
import zlib

public enum RFBDecoderError: Error, LocalizedError {
    case zlibInitFailed(Int32)
    case zlibInflateFailed(Int32)
    case truncatedData
    case unsupportedSubencoding(UInt8)
    case invalidPaletteIndex(Int, Int)
    case invalidRect

    public var errorDescription: String? {
        switch self {
        case .zlibInitFailed(let code):
            return "Failed to initialize zlib decoder (code \(code))."
        case .zlibInflateFailed(let code):
            return "Failed to decompress framebuffer data (code \(code))."
        case .truncatedData:
            return "Truncated framebuffer rectangle data."
        case .unsupportedSubencoding(let sub):
            return "Unsupported ZRLE subencoding \(sub)."
        case .invalidPaletteIndex(let idx, let size):
            return "Invalid ZRLE palette index \(idx) for palette size \(size)."
        case .invalidRect:
            return "Framebuffer rectangle out of bounds."
        }
    }
}

public struct RFBRect: Equatable, Sendable {
    public let x: Int
    public let y: Int
    public let width: Int
    public let height: Int

    public init(x: Int, y: Int, width: Int, height: Int) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// Persistent zlib inflater (RFB Zlib and ZRLE encodings maintain one zlib stream across rectangles).
public final class ZlibStreamInflater {
    private var stream = z_stream()
    private var initialized = false

    public init() throws {
        let rc = inflateInit_(&stream, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard rc == Z_OK else {
            throw RFBDecoderError.zlibInitFailed(rc)
        }
        initialized = true
    }

    deinit {
        if initialized {
            inflateEnd(&stream)
        }
    }

    public func decompress(_ input: Data) throws -> Data {
        guard !input.isEmpty else { return Data() }
        var output = Data()
        output.reserveCapacity(max(4096, input.count * 4))
        var chunk = [UInt8](repeating: 0, count: 65536)
        let chunkSize = chunk.count

        try input.withUnsafeBytes { rawIn in
            guard let inBase = rawIn.bindMemory(to: Bytef.self).baseAddress else { return }
            stream.next_in = UnsafeMutablePointer(mutating: inBase)
            stream.avail_in = uInt(input.count)

            while true {
                let produced: Int = try chunk.withUnsafeMutableBytes { rawOut in
                    guard let outBase = rawOut.bindMemory(to: Bytef.self).baseAddress else { return 0 }
                    stream.next_out = outBase
                    stream.avail_out = uInt(chunkSize)
                    let status = inflate(&stream, Z_SYNC_FLUSH)
                    if status != Z_OK && status != Z_STREAM_END && status != Z_BUF_ERROR {
                        throw RFBDecoderError.zlibInflateFailed(status)
                    }
                    return chunkSize - Int(stream.avail_out)
                }
                if produced > 0 {
                    output.append(contentsOf: chunk[0..<produced])
                }
                if stream.avail_in == 0 && stream.avail_out > 0 {
                    break
                }
                if produced == 0 && stream.avail_in == 0 {
                    break
                }
            }
        }
        return output
    }
}

/// 32-bit BGRA (little-endian BGRX) framebuffer backing a remote Mac display.
public final class RFBFramebuffer {
    public private(set) var width: Int
    public private(set) var height: Int

    /// Contiguous `[B, G, R, A]` pixel storage (`width * height * 4` bytes).
    public private(set) var pixels: [UInt8]

    private let colorSpace = CGColorSpaceCreateDeviceRGB()
    private var zrleInflater: ZlibStreamInflater?
    private var zlibInflater: ZlibStreamInflater?

    public init(width: Int, height: Int) {
        self.width = max(0, width)
        self.height = max(0, height)
        self.pixels = [UInt8](repeating: 0, count: self.width * self.height * 4)
        self.zrleInflater = try? ZlibStreamInflater()
        self.zlibInflater = try? ZlibStreamInflater()
    }

    public func resize(width: Int, height: Int) {
        let newW = max(0, width)
        let newH = max(0, height)
        guard newW != self.width || newH != self.height else { return }
        self.width = newW
        self.height = newH
        self.pixels = [UInt8](repeating: 0, count: newW * newH * 4)
    }

    /// Applies an RFB Raw (`0`) rectangle in 32-bit little-endian BGRX pixel format.
    public func applyRaw(rect: RFBRect, data: Data) throws {
        guard rect.width >= 0, rect.height >= 0 else { throw RFBDecoderError.invalidRect }
        guard rect.x >= 0, rect.y >= 0, rect.x + rect.width <= width, rect.y + rect.height <= height else {
            throw RFBDecoderError.invalidRect
        }
        let expected = rect.width * rect.height * 4
        guard data.count >= expected else { throw RFBDecoderError.truncatedData }
        if rect.width == 0 || rect.height == 0 { return }

        let rowBytes = rect.width * 4
        let strideBytes = width * 4
        data.withUnsafeBytes { srcRaw in
            let src = srcRaw.bindMemory(to: UInt8.self).baseAddress!
            pixels.withUnsafeMutableBufferPointer { dstBuf in
                let dst = dstBuf.baseAddress!
                for row in 0..<rect.height {
                    let srcOff = row * rowBytes
                    let dstOff = (rect.y + row) * strideBytes + rect.x * 4
                    memcpy(dst + dstOff, src + srcOff, rowBytes)
                }
            }
        }
    }

    /// Applies an RFB CopyRect (`1`) rectangle, safely handling overlapping source/destination regions.
    public func applyCopyRect(rect: RFBRect, srcX: Int, srcY: Int) throws {
        guard rect.width >= 0, rect.height >= 0 else { throw RFBDecoderError.invalidRect }
        guard rect.x >= 0, rect.y >= 0, rect.x + rect.width <= width, rect.y + rect.height <= height,
              srcX >= 0, srcY >= 0, srcX + rect.width <= width, srcY + rect.height <= height else {
            throw RFBDecoderError.invalidRect
        }
        if rect.width == 0 || rect.height == 0 { return }

        let rowBytes = rect.width * 4
        let strideBytes = width * 4
        let reverseRows = rect.y > srcY

        pixels.withUnsafeMutableBufferPointer { buf in
            let base = buf.baseAddress!
            if reverseRows {
                for row in stride(from: rect.height - 1, through: 0, by: -1) {
                    let srcOff = (srcY + row) * strideBytes + srcX * 4
                    let dstOff = (rect.y + row) * strideBytes + rect.x * 4
                    memmove(base + dstOff, base + srcOff, rowBytes)
                }
            } else {
                for row in 0..<rect.height {
                    let srcOff = (srcY + row) * strideBytes + srcX * 4
                    let dstOff = (rect.y + row) * strideBytes + rect.x * 4
                    memmove(base + dstOff, base + srcOff, rowBytes)
                }
            }
        }
    }

    /// Applies an RFB Zlib (`6`) compressed raw rectangle.
    public func applyZlib(rect: RFBRect, compressedData: Data) throws {
        if zlibInflater == nil {
            zlibInflater = try ZlibStreamInflater()
        }
        let inflated = try zlibInflater!.decompress(compressedData)
        try applyRaw(rect: rect, data: inflated)
    }

    /// Applies an RFB ZRLE (`16`) compressed rectangle using 3-byte CPIXELs (little-endian BGR).
    public func applyZRLE(rect: RFBRect, compressedData: Data) throws {
        guard rect.x >= 0, rect.y >= 0, rect.x + rect.width <= width, rect.y + rect.height <= height else {
            throw RFBDecoderError.invalidRect
        }
        if rect.width == 0 || rect.height == 0 { return }
        if zrleInflater == nil {
            zrleInflater = try ZlibStreamInflater()
        }
        let raw = try zrleInflater!.decompress(compressedData)
        try decodeZRLETiles(rect: rect, data: raw)
    }

    /// Decodes already-inflated ZRLE tile stream into the framebuffer.
    internal func decodeZRLETiles(rect: RFBRect, data: Data) throws {
        let bytes = Array(data)
        var cursor = 0

        @inline(__always)
        func readByte() throws -> UInt8 {
            guard cursor < bytes.count else { throw RFBDecoderError.truncatedData }
            let b = bytes[cursor]
            cursor += 1
            return b
        }

        @inline(__always)
        func readCPixel() throws -> (UInt8, UInt8, UInt8) {
            guard cursor + 3 <= bytes.count else { throw RFBDecoderError.truncatedData }
            let b = bytes[cursor]
            let g = bytes[cursor + 1]
            let r = bytes[cursor + 2]
            cursor += 3
            return (b, g, r)
        }

        @inline(__always)
        func writePixel(x: Int, y: Int, pixel: (UInt8, UInt8, UInt8)) {
            let off = (y * width + x) * 4
            pixels[off] = pixel.0
            pixels[off + 1] = pixel.1
            pixels[off + 2] = pixel.2
            pixels[off + 3] = 0xFF
        }

        var ty = rect.y
        while ty < rect.y + rect.height {
            let tileH = min(64, rect.y + rect.height - ty)
            var tx = rect.x
            while tx < rect.x + rect.width {
                let tileW = min(64, rect.x + rect.width - tx)
                let sub = try readByte()

                switch sub {
                case 0:
                    // Raw CPIXELs
                    for dy in 0..<tileH {
                        for dx in 0..<tileW {
                            let px = try readCPixel()
                            writePixel(x: tx + dx, y: ty + dy, pixel: px)
                        }
                    }

                case 1:
                    // Solid color tile
                    let px = try readCPixel()
                    for dy in 0..<tileH {
                        for dx in 0..<tileW {
                            writePixel(x: tx + dx, y: ty + dy, pixel: px)
                        }
                    }

                case 2...16:
                    // Packed palette
                    let paletteSize = Int(sub)
                    var palette = [(UInt8, UInt8, UInt8)]()
                    palette.reserveCapacity(paletteSize)
                    for _ in 0..<paletteSize {
                        palette.append(try readCPixel())
                    }
                    let bitsPerPixel = paletteSize == 2 ? 1 : (paletteSize <= 4 ? 2 : 4)
                    let mask: UInt8 = (1 << bitsPerPixel) - 1
                    let pixelsPerByte = 8 / bitsPerPixel

                    for dy in 0..<tileH {
                        var currentByte: UInt8 = 0
                        for dx in 0..<tileW {
                            let posInByte = dx % pixelsPerByte
                            if posInByte == 0 {
                                currentByte = try readByte()
                            }
                            let shift = 8 - bitsPerPixel * (posInByte + 1)
                            let idx = Int((currentByte >> shift) & mask)
                            guard idx < paletteSize else {
                                throw RFBDecoderError.invalidPaletteIndex(idx, paletteSize)
                            }
                            writePixel(x: tx + dx, y: ty + dy, pixel: palette[idx])
                        }
                    }

                case 128:
                    // Plain RLE
                    let total = tileW * tileH
                    var written = 0
                    while written < total {
                        let px = try readCPixel()
                        var runLen = 1
                        while true {
                            let b = try readByte()
                            runLen += Int(b)
                            if b != 255 { break }
                        }
                        let end = min(total, written + runLen)
                        while written < end {
                            let dy = written / tileW
                            let dx = written % tileW
                            writePixel(x: tx + dx, y: ty + dy, pixel: px)
                            written += 1
                        }
                    }

                case 130...255:
                    // Palette RLE
                    let paletteSize = Int(sub) - 128
                    var palette = [(UInt8, UInt8, UInt8)]()
                    palette.reserveCapacity(paletteSize)
                    for _ in 0..<paletteSize {
                        palette.append(try readCPixel())
                    }
                    let total = tileW * tileH
                    var written = 0
                    while written < total {
                        let first = try readByte()
                        let isRun = (first & 0x80) != 0
                        let idx = Int(first & 0x7F)
                        guard idx < paletteSize else {
                            throw RFBDecoderError.invalidPaletteIndex(idx, paletteSize)
                        }
                        var runLen = 1
                        if isRun {
                            while true {
                                let b = try readByte()
                                runLen += Int(b)
                                if b != 255 { break }
                            }
                        }
                        let px = palette[idx]
                        let end = min(total, written + runLen)
                        while written < end {
                            let dy = written / tileW
                            let dx = written % tileW
                            writePixel(x: tx + dx, y: ty + dy, pixel: px)
                            written += 1
                        }
                    }

                default:
                    throw RFBDecoderError.unsupportedSubencoding(sub)
                }

                tx += 64
            }
            ty += 64
        }
    }

    /// Creates a `CGImage` snapshot of the current framebuffer contents.
    public func makeCGImage() -> CGImage? {
        guard width > 0, height > 0 else { return nil }
        let data = Data(pixels)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        let bitmapInfo = CGBitmapInfo(
            rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        )
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }
}

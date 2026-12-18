import CommonCrypto
import CryptoKit
import Foundation
import Security

public enum RFBAuthError: Error, LocalizedError, Equatable {
    case invalidChallengeLength
    case cryptoFailure(Int32)
    case randomGenerationFailed(OSStatus)
    case missingUsername
    case missingPassword

    public var errorDescription: String? {
        switch self {
        case .invalidChallengeLength:
            return "Invalid authentication challenge received from Mac."
        case .cryptoFailure(let status):
            return "Cryptographic operation failed (code \(status))."
        case .randomGenerationFailed(let status):
            return "Unable to generate secure random key (code \(status))."
        case .missingUsername:
            return "macOS Screen Sharing requires your Mac username and password."
        case .missingPassword:
            return "A password is required to connect to this Mac."
        }
    }
}

/// Implements Apple Diffie-Hellman (RFB Security Type 30) and standard VNC DES (RFB Security Type 2).
public enum RFBAuth {
    /// Parsed challenge from macOS Screen Sharing for Security Type 30 (Apple Diffie-Hellman).
    public struct ARDChallenge: Sendable, Equatable {
        public let generator: UInt16
        public let keyLength: Int
        public let prime: Data
        public let serverPublicKey: Data

        public init(generator: UInt16, keyLength: Int, prime: Data, serverPublicKey: Data) {
            self.generator = generator
            self.keyLength = keyLength
            self.prime = prime
            self.serverPublicKey = serverPublicKey
        }
    }

    /// Computes the Security Type 30 (Apple Remote Desktop / macOS Screen Sharing) response payload:
    /// 128-byte AES-128-ECB encrypted credentials followed by `keyLength`-byte client DH public key.
    public static func makeARDResponse(
        challenge: ARDChallenge,
        username: String,
        password: String,
        privateKeyOverride: Data? = nil,
        paddingOverride: Data? = nil
    ) throws -> Data {
        guard challenge.keyLength > 0,
              challenge.prime.count == challenge.keyLength,
              challenge.serverPublicKey.count == challenge.keyLength else {
            throw RFBAuthError.invalidChallengeLength
        }
        guard !username.isEmpty else {
            throw RFBAuthError.missingUsername
        }

        let primeInt = BigUInt(bigEndianData: challenge.prime)
        let serverPubInt = BigUInt(bigEndianData: challenge.serverPublicKey)
        let generatorInt = BigUInt(UInt64(challenge.generator))

        let privateKeyData: Data
        if let override = privateKeyOverride {
            privateKeyData = override
        } else {
            var buf = try secureRandomBytes(count: challenge.keyLength)
            // Keep private key strictly smaller than prime and non-zero.
            buf[0] = 0x00
            if buf.allSatisfy({ $0 == 0 }) {
                buf[buf.count - 1] = 0x05
            }
            privateKeyData = buf
        }
        let privateKeyInt = BigUInt(bigEndianData: privateKeyData)

        let clientPubData = generatorInt
            .modPow(privateKeyInt, modulus: primeInt)
            .bigEndianData(paddedTo: challenge.keyLength)

        let sharedSecretData = serverPubInt
            .modPow(privateKeyInt, modulus: primeInt)
            .bigEndianData(paddedTo: challenge.keyLength)

        // ARD derives the 16-byte AES-128 key as MD5(sharedSecret).
        let aesKey = Data(Insecure.MD5.hash(data: sharedSecretData))

        // Build 128-byte credential block: [username (64 bytes)] [password (64 bytes)], null-terminated + random padding.
        var plaintext: Data
        if let pad = paddingOverride, pad.count == 128 {
            plaintext = pad
        } else {
            plaintext = try secureRandomBytes(count: 128)
        }
        writeNullTerminated(username, into: &plaintext, offset: 0, maxFieldLength: 64)
        writeNullTerminated(password, into: &plaintext, offset: 64, maxFieldLength: 64)

        let ciphertext = try aes128ECB(operation: CCOperation(kCCEncrypt), key: aesKey, input: plaintext)
        var payload = Data(capacity: 128 + challenge.keyLength)
        payload.append(ciphertext)
        payload.append(clientPubData)
        return payload
    }

    /// Computes the 16-byte response for standard RFB Security Type 2 (VNC DES Authentication).
    public static func makeVNCResponse(challenge: Data, password: String) throws -> Data {
        guard challenge.count == 16 else {
            throw RFBAuthError.invalidChallengeLength
        }
        var keyBytes = [UInt8](repeating: 0, count: 8)
        let pwBytes = Array(password.utf8)
        for i in 0..<min(8, pwBytes.count) {
            keyBytes[i] = reverseBits(pwBytes[i])
        }
        return try desECB(operation: CCOperation(kCCEncrypt), key: Data(keyBytes), input: challenge)
    }

    /// Reverses the bit order of a single byte (RFC 6143 §7.2.2 VNC DES key quirk).
    public static func reverseBits(_ byte: UInt8) -> UInt8 {
        var b = byte
        b = ((b & 0xF0) >> 4) | ((b & 0x0F) << 4)
        b = ((b & 0xCC) >> 2) | ((b & 0x33) << 2)
        b = ((b & 0xAA) >> 1) | ((b & 0x55) << 1)
        return b
    }

    internal static func aes128ECB(operation: CCOperation, key: Data, input: Data) throws -> Data {
        var out = Data(count: input.count)
        var outLength: size_t = 0
        let status = out.withUnsafeMutableBytes { outPtr in
            input.withUnsafeBytes { inPtr in
                key.withUnsafeBytes { keyPtr in
                    CCCrypt(
                        operation,
                        CCAlgorithm(kCCAlgorithmAES),
                        CCOptions(kCCOptionECBMode),
                        keyPtr.baseAddress, kCCKeySizeAES128,
                        nil,
                        inPtr.baseAddress, input.count,
                        outPtr.baseAddress, input.count,
                        &outLength
                    )
                }
            }
        }
        guard status == kCCSuccess else {
            throw RFBAuthError.cryptoFailure(status)
        }
        out.count = outLength
        return out
    }

    internal static func desECB(operation: CCOperation, key: Data, input: Data) throws -> Data {
        var out = Data(count: input.count)
        var outLength: size_t = 0
        let status = out.withUnsafeMutableBytes { outPtr in
            input.withUnsafeBytes { inPtr in
                key.withUnsafeBytes { keyPtr in
                    CCCrypt(
                        operation,
                        CCAlgorithm(kCCAlgorithmDES),
                        CCOptions(kCCOptionECBMode),
                        keyPtr.baseAddress, kCCKeySizeDES,
                        nil,
                        inPtr.baseAddress, input.count,
                        outPtr.baseAddress, input.count,
                        &outLength
                    )
                }
            }
        }
        guard status == kCCSuccess else {
            throw RFBAuthError.cryptoFailure(status)
        }
        out.count = outLength
        return out
    }

    private static func writeNullTerminated(_ value: String, into buffer: inout Data, offset: Int, maxFieldLength: Int) {
        let utf8 = Array(value.utf8.prefix(maxFieldLength - 1))
        for (idx, byte) in utf8.enumerated() {
            buffer[offset + idx] = byte
        }
        buffer[offset + utf8.count] = 0x00
    }

    private static func secureRandomBytes(count: Int) throws -> Data {
        var data = Data(count: count)
        let status = data.withUnsafeMutableBytes { ptr in
            SecRandomCopyBytes(kSecRandomDefault, count, ptr.baseAddress!)
        }
        guard status == errSecSuccess else {
            throw RFBAuthError.randomGenerationFailed(status)
        }
        return data
    }
}

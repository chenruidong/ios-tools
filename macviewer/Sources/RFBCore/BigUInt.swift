import Foundation

/// Arbitrary-precision unsigned integer supporting modular exponentiation for Apple Diffie-Hellman (RFB Security Type 30).
public struct BigUInt: Equatable, Comparable, Sendable {
    /// Little-endian base-2^32 limbs with no trailing zero limbs.
    internal private(set) var limbs: [UInt32]

    public static let zero = BigUInt(limbs: [])
    public static let one = BigUInt(limbs: [1])

    internal init(limbs: [UInt32]) {
        var normalized = limbs
        while normalized.last == 0 {
            normalized.removeLast()
        }
        self.limbs = normalized
    }

    public init(_ value: UInt64) {
        if value == 0 {
            self.limbs = []
        } else if value <= UInt64(UInt32.max) {
            self.limbs = [UInt32(value)]
        } else {
            self.limbs = [UInt32(truncatingIfNeeded: value), UInt32(value >> 32)]
        }
    }

    public init(bigEndianData data: Data) {
        let bytes = Array(data)
        var start = 0
        while start < bytes.count && bytes[start] == 0 {
            start += 1
        }
        guard start < bytes.count else {
            self.init(limbs: [])
            return
        }
        let significant = bytes[start...]
        var result: [UInt32] = []
        result.reserveCapacity((significant.count + 3) / 4)
        var idx = significant.endIndex
        while idx > significant.startIndex {
            let chunkStart = max(significant.startIndex, idx - 4)
            var word: UInt32 = 0
            for b in significant[chunkStart..<idx] {
                word = (word << 8) | UInt32(b)
            }
            result.append(word)
            idx = chunkStart
        }
        self.init(limbs: result)
    }

    public var isZero: Bool { limbs.isEmpty }

    public var bitWidth: Int {
        guard let top = limbs.last else { return 0 }
        return (limbs.count - 1) * 32 + (32 - top.leadingZeroBitCount)
    }

    public func bit(at index: Int) -> Bool {
        guard index >= 0 else { return false }
        let limbIndex = index / 32
        guard limbIndex < limbs.count else { return false }
        return (limbs[limbIndex] >> (index % 32)) & 1 == 1
    }

    public func bigEndianData(paddedTo byteCount: Int) -> Data {
        var raw: [UInt8] = []
        raw.reserveCapacity(limbs.count * 4)
        for limb in limbs.reversed() {
            raw.append(UInt8((limb >> 24) & 0xFF))
            raw.append(UInt8((limb >> 16) & 0xFF))
            raw.append(UInt8((limb >> 8) & 0xFF))
            raw.append(UInt8(limb & 0xFF))
        }
        // Trim leading zeros
        var firstNonZero = 0
        while firstNonZero < raw.count && raw[firstNonZero] == 0 {
            firstNonZero += 1
        }
        let trimmed = raw[firstNonZero...]
        if trimmed.count >= byteCount {
            return Data(trimmed.suffix(byteCount))
        }
        var padded = Data(repeating: 0, count: byteCount - trimmed.count)
        padded.append(contentsOf: trimmed)
        return padded
    }

    public static func < (lhs: BigUInt, rhs: BigUInt) -> Bool {
        if lhs.limbs.count != rhs.limbs.count {
            return lhs.limbs.count < rhs.limbs.count
        }
        for i in stride(from: lhs.limbs.count - 1, through: 0, by: -1) {
            if lhs.limbs[i] != rhs.limbs[i] {
                return lhs.limbs[i] < rhs.limbs[i]
            }
        }
        return false
    }

    public static func + (lhs: BigUInt, rhs: BigUInt) -> BigUInt {
        let count = max(lhs.limbs.count, rhs.limbs.count)
        var out: [UInt32] = []
        out.reserveCapacity(count + 1)
        var carry: UInt64 = 0
        for i in 0..<count {
            let a = i < lhs.limbs.count ? UInt64(lhs.limbs[i]) : 0
            let b = i < rhs.limbs.count ? UInt64(rhs.limbs[i]) : 0
            let sum = a + b + carry
            out.append(UInt32(truncatingIfNeeded: sum))
            carry = sum >> 32
        }
        if carry > 0 {
            out.append(UInt32(carry))
        }
        return BigUInt(limbs: out)
    }

    public static func - (lhs: BigUInt, rhs: BigUInt) -> BigUInt {
        precondition(lhs >= rhs, "BigUInt underflow")
        var out = lhs.limbs
        var borrow: Int64 = 0
        for i in 0..<out.count {
            let a = Int64(out[i])
            let b = i < rhs.limbs.count ? Int64(rhs.limbs[i]) : 0
            var diff = a - b - borrow
            if diff < 0 {
                diff += Int64(1) << 32
                borrow = 1
            } else {
                borrow = 0
            }
            out[i] = UInt32(diff)
        }
        return BigUInt(limbs: out)
    }

    public static func * (lhs: BigUInt, rhs: BigUInt) -> BigUInt {
        if lhs.isZero || rhs.isZero { return .zero }
        var out = [UInt32](repeating: 0, count: lhs.limbs.count + rhs.limbs.count)
        for i in 0..<lhs.limbs.count {
            let a = UInt64(lhs.limbs[i])
            var carry: UInt64 = 0
            for j in 0..<rhs.limbs.count {
                let prod = a * UInt64(rhs.limbs[j]) + UInt64(out[i + j]) + carry
                out[i + j] = UInt32(truncatingIfNeeded: prod)
                carry = prod >> 32
            }
            var k = i + rhs.limbs.count
            while carry > 0 {
                let sum = UInt64(out[k]) + carry
                out[k] = UInt32(truncatingIfNeeded: sum)
                carry = sum >> 32
                k += 1
            }
        }
        return BigUInt(limbs: out)
    }

    /// Shift left by `bits` (non-negative).
    internal func shiftedLeft(by bits: Int) -> BigUInt {
        guard !isZero, bits > 0 else { return self }
        let wordShift = bits / 32
        let bitShift = bits % 32
        var out = [UInt32](repeating: 0, count: wordShift)
        out.reserveCapacity(wordShift + limbs.count + 1)
        if bitShift == 0 {
            out.append(contentsOf: limbs)
        } else {
            var carry: UInt32 = 0
            for limb in limbs {
                out.append((limb << bitShift) | carry)
                carry = limb >> (32 - bitShift)
            }
            if carry != 0 {
                out.append(carry)
            }
        }
        return BigUInt(limbs: out)
    }

    /// Shift right by `bits` (non-negative).
    internal func shiftedRight(by bits: Int) -> BigUInt {
        guard !isZero, bits > 0 else { return self }
        let wordShift = bits / 32
        guard wordShift < limbs.count else { return .zero }
        let bitShift = bits % 32
        if bitShift == 0 {
            return BigUInt(limbs: Array(limbs[wordShift...]))
        }
        var out = [UInt32](repeating: 0, count: limbs.count - wordShift)
        for i in 0..<out.count {
            let lo = limbs[i + wordShift] >> bitShift
            let hi = (i + wordShift + 1 < limbs.count) ? (limbs[i + wordShift + 1] << (32 - bitShift)) : 0
            out[i] = lo | hi
        }
        return BigUInt(limbs: out)
    }

    /// Divides `self` by `divisor`, returning `(quotient, remainder)` using Knuth's Algorithm D in base 2^32.
    public func quotientAndRemainder(dividingBy divisor: BigUInt) -> (quotient: BigUInt, remainder: BigUInt) {
        precondition(!divisor.isZero, "Division by zero")
        if self < divisor {
            return (.zero, self)
        }
        if divisor.limbs.count == 1 {
            let d = UInt64(divisor.limbs[0])
            var q = [UInt32](repeating: 0, count: limbs.count)
            var rem: UInt64 = 0
            for i in stride(from: limbs.count - 1, through: 0, by: -1) {
                let cur = (rem << 32) | UInt64(limbs[i])
                q[i] = UInt32(cur / d)
                rem = cur % d
            }
            return (BigUInt(limbs: q), BigUInt(rem))
        }

        let n = divisor.limbs.count
        let m = limbs.count - n
        let shift = divisor.limbs[n - 1].leadingZeroBitCount

        let vn = divisor.shiftedLeft(by: shift).limbs
        var un = self.shiftedLeft(by: shift).limbs
        while un.count <= m + n {
            un.append(0)
        }

        var q = [UInt32](repeating: 0, count: m + 1)
        let base: UInt64 = 1 << 32
        let vnTop = UInt64(vn[n - 1])
        let vnSecond = UInt64(vn[n - 2])

        for j in stride(from: m, through: 0, by: -1) {
            let numerator = (UInt64(un[j + n]) << 32) | UInt64(un[j + n - 1])
            var qhat = numerator / vnTop
            var rhat = numerator % vnTop

            while qhat >= base || qhat * vnSecond > (rhat << 32) + UInt64(un[j + n - 2]) {
                qhat -= 1
                rhat += vnTop
                if rhat >= base { break }
            }

            // Multiply and subtract: un[j...j+n] -= qhat * vn[0..<n]
            var borrow: Int64 = 0
            var mulCarry: UInt64 = 0
            for i in 0..<n {
                let prod = qhat * UInt64(vn[i]) + mulCarry
                mulCarry = prod >> 32
                let prodLow = Int64(prod & 0xFFFF_FFFF)
                let diff = Int64(un[j + i]) - prodLow - borrow
                if diff < 0 {
                    un[j + i] = UInt32(truncatingIfNeeded: diff &+ Int64(base))
                    borrow = 1
                } else {
                    un[j + i] = UInt32(diff)
                    borrow = 0
                }
            }
            let finalDiff = Int64(un[j + n]) - Int64(mulCarry) - borrow
            if finalDiff < 0 {
                // qhat was 1 too large; add back vn
                qhat -= 1
                var addCarry: UInt64 = 0
                for i in 0..<n {
                    let sum = UInt64(un[j + i]) + UInt64(vn[i]) + addCarry
                    un[j + i] = UInt32(truncatingIfNeeded: sum)
                    addCarry = sum >> 32
                }
                un[j + n] = UInt32(truncatingIfNeeded: Int64(un[j + n]) + Int64(addCarry) + finalDiff + Int64(base))
            } else {
                un[j + n] = UInt32(finalDiff)
            }

            q[j] = UInt32(qhat)
        }

        let remNormalized = BigUInt(limbs: Array(un[0..<n])).shiftedRight(by: shift)
        return (BigUInt(limbs: q), remNormalized)
    }

    public static func % (lhs: BigUInt, rhs: BigUInt) -> BigUInt {
        lhs.quotientAndRemainder(dividingBy: rhs).remainder
    }

    /// Computes `(self ^ exponent) mod modulus` via binary square-and-multiply.
    public func modPow(_ exponent: BigUInt, modulus: BigUInt) -> BigUInt {
        precondition(!modulus.isZero, "Modulus must be non-zero")
        if modulus == .one { return .zero }
        var result = BigUInt.one
        var base = self % modulus
        let totalBits = exponent.bitWidth
        for i in 0..<totalBits {
            if exponent.bit(at: i) {
                result = (result * base) % modulus
            }
            base = (base * base) % modulus
        }
        return result
    }
}

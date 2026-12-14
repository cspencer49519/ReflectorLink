// DMR forward error correction, ported from MMDVMHost (G4KLX, GPL-2.0): BPTC19696.cpp, Hamming.cpp, RS129.cpp,
// Golay2087.cpp, QR1676.cpp, CRC.cpp. Verified byte-for-byte against the C++ (Tests/Oracle).

import Foundation

extension Bool {
    @inline(__always) static func ^ (l: Bool, r: Bool) -> Bool { l != r }
}

enum Bits {
    static func fromBytes(_ bytes: [UInt8]) -> [Bool] {
        var out = [Bool]()
        out.reserveCapacity(bytes.count * 8)
        for b in bytes { for i in 0..<8 { out.append((b & (0x80 >> i)) != 0) } }
        return out
    }

    static func byte(_ bits: [Bool], _ offset: Int) -> UInt8 {
        var v: UInt8 = 0
        for i in 0..<8 where bits[offset + i] { v |= 0x80 >> i }
        return v
    }

    static func toBytes(_ bits: [Bool]) -> [UInt8] {
        stride(from: 0, to: bits.count, by: 8).map { byte(bits, $0) }
    }
}

enum Hamming {
    static func decode15113_2(_ d: inout [Bool], _ o: Int) -> Bool {
        let c0 = d[o+0] ^ d[o+1] ^ d[o+2] ^ d[o+3] ^ d[o+5] ^ d[o+7] ^ d[o+8]
        let c1 = d[o+1] ^ d[o+2] ^ d[o+3] ^ d[o+4] ^ d[o+6] ^ d[o+8] ^ d[o+9]
        let c2 = d[o+2] ^ d[o+3] ^ d[o+4] ^ d[o+5] ^ d[o+7] ^ d[o+9] ^ d[o+10]
        let c3 = d[o+0] ^ d[o+1] ^ d[o+2] ^ d[o+4] ^ d[o+6] ^ d[o+7] ^ d[o+10]
        var n = 0
        if c0 != d[o+11] { n |= 1 }
        if c1 != d[o+12] { n |= 2 }
        if c2 != d[o+13] { n |= 4 }
        if c3 != d[o+14] { n |= 8 }
        let fix: [Int: Int] = [0x01: 11, 0x02: 12, 0x04: 13, 0x08: 14, 0x09: 0, 0x0B: 1, 0x0F: 2, 0x07: 3,
                               0x0E: 4, 0x05: 5, 0x0A: 6, 0x0D: 7, 0x03: 8, 0x06: 9, 0x0C: 10]
        guard let i = fix[n] else { return false }
        d[o + i].toggle()
        return true
    }

    static func encode15113_2(_ d: inout [Bool], _ o: Int) {
        d[o+11] = d[o+0] ^ d[o+1] ^ d[o+2] ^ d[o+3] ^ d[o+5] ^ d[o+7] ^ d[o+8]
        d[o+12] = d[o+1] ^ d[o+2] ^ d[o+3] ^ d[o+4] ^ d[o+6] ^ d[o+8] ^ d[o+9]
        d[o+13] = d[o+2] ^ d[o+3] ^ d[o+4] ^ d[o+5] ^ d[o+7] ^ d[o+9] ^ d[o+10]
        d[o+14] = d[o+0] ^ d[o+1] ^ d[o+2] ^ d[o+4] ^ d[o+6] ^ d[o+7] ^ d[o+10]
    }

    static func decode1393(_ d: inout [Bool]) -> Bool {
        let c0 = d[0] ^ d[1] ^ d[3] ^ d[5] ^ d[6]
        let c1 = d[0] ^ d[1] ^ d[2] ^ d[4] ^ d[6] ^ d[7]
        let c2 = d[0] ^ d[1] ^ d[2] ^ d[3] ^ d[5] ^ d[7] ^ d[8]
        let c3 = d[0] ^ d[2] ^ d[4] ^ d[5] ^ d[8]
        var n = 0
        if c0 != d[9] { n |= 1 }
        if c1 != d[10] { n |= 2 }
        if c2 != d[11] { n |= 4 }
        if c3 != d[12] { n |= 8 }
        let fix: [Int: Int] = [0x01: 9, 0x02: 10, 0x04: 11, 0x08: 12, 0x0F: 0, 0x07: 1, 0x0E: 2, 0x05: 3,
                               0x0A: 4, 0x0D: 5, 0x03: 6, 0x06: 7, 0x0C: 8]
        guard let i = fix[n] else { return false }
        d[i].toggle()
        return true
    }

    static func encode1393(_ d: inout [Bool]) {
        d[9] = d[0] ^ d[1] ^ d[3] ^ d[5] ^ d[6]
        d[10] = d[0] ^ d[1] ^ d[2] ^ d[4] ^ d[6] ^ d[7]
        d[11] = d[0] ^ d[1] ^ d[2] ^ d[3] ^ d[5] ^ d[7] ^ d[8]
        d[12] = d[0] ^ d[2] ^ d[4] ^ d[5] ^ d[8]
    }

    /// Returns true when the block is valid (possibly after a 1-bit fix), like MMDVMHost's decode16114.
    static func decode16114(_ d: inout [Bool], _ o: Int) -> Bool {
        let c0 = d[o+0] ^ d[o+1] ^ d[o+2] ^ d[o+3] ^ d[o+5] ^ d[o+7] ^ d[o+8]
        let c1 = d[o+1] ^ d[o+2] ^ d[o+3] ^ d[o+4] ^ d[o+6] ^ d[o+8] ^ d[o+9]
        let c2 = d[o+2] ^ d[o+3] ^ d[o+4] ^ d[o+5] ^ d[o+7] ^ d[o+9] ^ d[o+10]
        let c3 = d[o+0] ^ d[o+1] ^ d[o+2] ^ d[o+4] ^ d[o+6] ^ d[o+7] ^ d[o+10]
        let c4 = d[o+0] ^ d[o+2] ^ d[o+5] ^ d[o+6] ^ d[o+8] ^ d[o+9] ^ d[o+10]
        var n = 0
        if c0 != d[o+11] { n |= 0x01 }
        if c1 != d[o+12] { n |= 0x02 }
        if c2 != d[o+13] { n |= 0x04 }
        if c3 != d[o+14] { n |= 0x08 }
        if c4 != d[o+15] { n |= 0x10 }
        if n == 0 { return true }
        let fix: [Int: Int] = [0x01: 11, 0x02: 12, 0x04: 13, 0x08: 14, 0x10: 15, 0x19: 0, 0x0B: 1, 0x1F: 2,
                               0x07: 3, 0x0E: 4, 0x15: 5, 0x1A: 6, 0x0D: 7, 0x13: 8, 0x16: 9, 0x1C: 10]
        guard let i = fix[n] else { return false }
        d[o + i].toggle()
        return true
    }

    static func encode16114(_ d: inout [Bool], _ o: Int) {
        d[o+11] = d[o+0] ^ d[o+1] ^ d[o+2] ^ d[o+3] ^ d[o+5] ^ d[o+7] ^ d[o+8]
        d[o+12] = d[o+1] ^ d[o+2] ^ d[o+3] ^ d[o+4] ^ d[o+6] ^ d[o+8] ^ d[o+9]
        d[o+13] = d[o+2] ^ d[o+3] ^ d[o+4] ^ d[o+5] ^ d[o+7] ^ d[o+9] ^ d[o+10]
        d[o+14] = d[o+0] ^ d[o+1] ^ d[o+2] ^ d[o+4] ^ d[o+6] ^ d[o+7] ^ d[o+10]
        d[o+15] = d[o+0] ^ d[o+2] ^ d[o+5] ^ d[o+6] ^ d[o+8] ^ d[o+9] ^ d[o+10]
    }
}

/// BPTC(196,96): the block product turbo code carrying full LC, CSBK and rate-1/2 data in a 33-byte burst
/// (bits 0..97 before the sync/slot-type centre, 98..195 after it).
enum BPTC19696 {
    private static let dataRanges: [ClosedRange<Int>] = [4...11, 16...26, 31...41, 46...56, 61...71, 76...86, 91...101, 106...116, 121...131]

    static func decode(_ burst: [UInt8]) -> [UInt8] {
        var raw = [Bool](repeating: false, count: 196)
        let inBits = Bits.fromBytes(Array(burst[0..<33]))
        for i in 0..<98 { raw[i] = inBits[i] }          // bytes 0..12 → bits 0..103, keep 0..97
        raw[98] = inBits[20 * 8 + 6]
        raw[99] = inBits[20 * 8 + 7]
        for i in 0..<96 { raw[100 + i] = inBits[21 * 8 + i] }
        // MMDVMHost copies all of byte 12 into raw[96..103] before overwriting 98/99 and 100+; same result.

        var d = [Bool](repeating: false, count: 196)
        for a in 0..<196 { d[a] = raw[(a * 181) % 196] }

        var count = 0
        var fixing: Bool
        repeat {
            fixing = false
            for c in 0..<15 {
                var col = [Bool](repeating: false, count: 13)
                var pos = c + 1
                for a in 0..<13 { col[a] = d[pos]; pos += 15 }
                if Hamming.decode1393(&col) {
                    pos = c + 1
                    for a in 0..<13 { d[pos] = col[a]; pos += 15 }
                    fixing = true
                }
            }
            for r in 0..<9 where Hamming.decode15113_2(&d, r * 15 + 1) { fixing = true }
            count += 1
        } while fixing && count < 5

        var out = [Bool]()
        for r in dataRanges { for a in r { out.append(d[a]) } }
        return Bits.toBytes(out)
    }

    /// Writes the 196 coded bits into `burst` (33 bytes), leaving the centre 68 bits (sync, slot type) intact.
    static func encode(_ data: [UInt8], into burst: inout [UInt8]) {
        let bData = Bits.fromBytes(Array(data[0..<12]))
        var d = [Bool](repeating: false, count: 196)
        var pos = 0
        for r in dataRanges { for a in r { d[a] = bData[pos]; pos += 1 } }

        for r in 0..<9 { Hamming.encode15113_2(&d, r * 15 + 1) }
        for c in 0..<15 {
            var col = [Bool](repeating: false, count: 13)
            var p = c + 1
            for a in 0..<13 { col[a] = d[p]; p += 15 }
            Hamming.encode1393(&col)
            p = c + 1
            for a in 0..<13 { d[p] = col[a]; p += 15 }
        }

        var raw = [Bool](repeating: false, count: 196)
        for a in 0..<196 { raw[(a * 181) % 196] = d[a] }

        for i in 0..<12 { burst[i] = Bits.byte(raw, i * 8) }
        let b = Bits.byte(raw, 96)
        burst[12] = (burst[12] & 0x3F) | (b & 0xC0)
        burst[20] = (burst[20] & 0xFC) | ((b >> 4) & 0x03)
        for i in 0..<12 { burst[21 + i] = Bits.byte(raw, 100 + i * 8) }
    }
}

/// Reed-Solomon (12,9) over GF(256), used as the full-LC checksum.
enum RS129 {
    private static let poly: [UInt8] = [64, 56, 14, 1]
    private static let tables: (exp: [UInt8], log: [UInt8]) = {
        var exp = [UInt8](repeating: 0, count: 512)
        var log = [UInt8](repeating: 0, count: 256)
        var x = 1
        for i in 0..<255 {
            exp[i] = UInt8(x)
            log[x] = UInt8(i)
            x <<= 1
            if x & 0x100 != 0 { x ^= 0x11D }
        }
        for i in 255..<512 { exp[i] = exp[i - 255] }
        return (exp, log)
    }()

    private static func gmul(_ a: UInt8, _ b: UInt8) -> UInt8 {
        if a == 0 || b == 0 { return 0 }
        return tables.exp[Int(tables.log[Int(a)]) + Int(tables.log[Int(b)])]
    }

    /// parity[0..2] as MMDVMHost returns them (stored reversed: lc[9]=p[2], lc[10]=p[1], lc[11]=p[0]).
    static func parity(_ msg: [UInt8]) -> [UInt8] {
        var p: [UInt8] = [0, 0, 0, 0]
        for i in 0..<9 {
            let db = msg[i] ^ p[2]
            p[2] = p[1] ^ gmul(poly[2], db)
            p[1] = p[0] ^ gmul(poly[1], db)
            p[0] = gmul(poly[0], db)
        }
        return p
    }

    static func check(_ lc: [UInt8]) -> Bool {
        let p = parity(lc)
        return lc[9] == p[2] && lc[10] == p[1] && lc[11] == p[0]
    }
}

enum Golay2087 {
    /// 8 data bits → 20-bit codeword as 3 bytes (data, cksum low, cksum high) in MMDVMHost's layout.
    static func encode(_ value: UInt8) -> [UInt8] {
        let ck = golay2087Encode[Int(value)]
        return [value, UInt8(ck & 0xFF), UInt8(ck >> 8)]
    }

    private static func syndrome(_ pattern: UInt32) -> UInt32 {
        var p = pattern
        var aux: UInt32 = 0x40000
        if p >= 0x800 {
            while p & 0xFFFF_F800 != 0 {
                while aux & p == 0 { aux >>= 1 }
                p ^= (aux / 0x800) * 0xC75
            }
        }
        return p
    }

    static func decode(_ d: [UInt8]) -> UInt8 {
        var code = (UInt32(d[0]) << 11) + (UInt32(d[1]) << 3) + (UInt32(d[2]) >> 5)
        let err = golay1987Decode[Int(syndrome(code))]
        if err != 0 { code ^= err }
        return UInt8((code >> 11) & 0xFF)
    }
}

enum QR1676 {
    static func encode(_ value7: UInt8) -> [UInt8] {
        let ck = qr1676Encode[Int(value7 & 0x7F)]
        return [UInt8(ck >> 8), UInt8(ck & 0xFF)]
    }

    private static func syndrome(_ pattern: UInt32) -> UInt32 {
        var p = pattern
        var aux: UInt32 = 0x4000
        if p >= 0x100 {
            while p & 0xFFFF_FF00 != 0 {
                while aux & p == 0 { aux >>= 1 }
                p ^= (aux / 0x100) * 0x139
            }
        }
        return p
    }

    static func decode(_ d: [UInt8]) -> UInt8 {
        var code = (UInt32(d[0]) << 7) + (UInt32(d[1]) >> 1)
        code ^= qr1576Decode[Int(syndrome(code))]
        return UInt8((code >> 7) & 0xFF)
    }
}

enum FiveBitCRC {
    static func compute(_ bits72: [Bool]) -> Int {
        var total = 0
        for i in stride(from: 0, to: 72, by: 8) { total += Int(Bits.byte(bits72, i)) }
        return total % 31
    }
}

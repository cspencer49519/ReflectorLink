import Foundation

/// CRC-16 used everywhere in D-STAR (header P_FCS, DPRS "$$CRC"): reflected poly 0x8408, init 0xFFFF, final
/// one's complement (CRC-16/X-25).
public enum CRC16 {
    public static func dstar<C: Collection>(_ bytes: C) -> UInt16 where C.Element == UInt8 {
        var crc: UInt16 = 0xFFFF
        for b in bytes {
            crc ^= UInt16(b)
            for _ in 0..<8 {
                crc = (crc & 1) != 0 ? (crc >> 1) ^ 0x8408 : crc >> 1
            }
        }
        return ~crc
    }
}

public enum Text {
    /// Trim, then pad with spaces / truncate to exactly `n` characters.
    public static func pad(_ s: String, _ n: Int) -> String {
        let t = s.trimmingCharacters(in: .whitespaces)
        if t.count >= n { return String(t.prefix(n)) }
        return t + String(repeating: " ", count: n - t.count)
    }

    /// Fixed-width ASCII bytes (non-ASCII becomes '?').
    public static func ascii(_ s: String, _ n: Int) -> [UInt8] {
        let p = pad(s, n)
        return p.unicodeScalars.map { $0.isASCII ? UInt8($0.value) : 0x3F }
    }

    /// Bytes → string, keeping printable ASCII, other bytes as space. Not trimmed.
    public static func string<C: Collection>(_ bytes: C) -> String where C.Element == UInt8 {
        String(bytes.map { ($0 >= 0x20 && $0 < 0x7F) ? Character(UnicodeScalar($0)) : " " })
    }

    public static func hex<C: Collection>(_ bytes: C) -> String where C.Element == UInt8 {
        bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
    }
}

public enum DStarConst {
    /// AMBE silence used for lost-frame fill.
    public static let nullAMBE: [UInt8] = [0x9E, 0x8D, 0x32, 0x88, 0x26, 0x1A, 0x3F, 0x61, 0xE8]
    /// Frame-sync slow-data bytes, carried on frame 0 of every 21-frame superframe.
    public static let syncBytes: [UInt8] = [0x55, 0x2D, 0x16]
    /// Scrambled filler slow-data (0x66 0x66 0x66 after descrambling).
    public static let fillerSlow: [UInt8] = [0x16, 0x29, 0xF5]
    /// Slow-data scrambler.
    public static let scrambler: [UInt8] = [0x70, 0x4F, 0x93]

    public static let nullFrameSync: [UInt8] = nullAMBE + syncBytes
    public static let nullFrame: [UInt8] = nullAMBE + fillerSlow
}

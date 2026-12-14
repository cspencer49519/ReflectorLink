import Foundation

/// The 41-byte D-STAR radio header: flags[3], RPT2 (destination repeater), RPT1 (departure repeater), UR, MY,
/// MY suffix, P_FCS (CRC, little-endian). Same layout in MMDVM 0x10 frames, DPlus/DExtra DSVT headers and DCS frames.
public struct DStarHeader: Equatable, Sendable {
    public var flags: [UInt8] = [0, 0, 0]
    public var rpt2: String = "DIRECT"
    public var rpt1: String = "DIRECT"
    public var ur: String = "CQCQCQ"
    public var my: String = ""
    public var suffix: String = ""

    public init(flags: [UInt8] = [0, 0, 0], rpt2: String, rpt1: String, ur: String, my: String, suffix: String) {
        self.flags = flags
        self.rpt2 = rpt2
        self.rpt1 = rpt1
        self.ur = ur
        self.my = my
        self.suffix = suffix
    }

    /// Parse 39+ bytes (CRC optional and not verified).
    public init?<C: Collection>(bytes: C) where C.Element == UInt8 {
        let b = Array(bytes)
        guard b.count >= 39 else { return nil }
        flags = Array(b[0..<3])
        rpt2 = Text.string(b[3..<11])
        rpt1 = Text.string(b[11..<19])
        ur = Text.string(b[19..<27])
        my = Text.string(b[27..<35])
        suffix = Text.string(b[35..<39])
    }

    /// 39 bytes without CRC.
    public var bodyBytes: [UInt8] {
        flags + Text.ascii(rpt2, 8) + Text.ascii(rpt1, 8) + Text.ascii(ur, 8) + Text.ascii(my, 8) + Text.ascii(suffix, 4)
    }

    /// 41 bytes with a correct CRC.
    public var bytes: [UInt8] {
        let body = bodyBytes
        let crc = CRC16.dstar(body)
        return body + [UInt8(crc & 0xFF), UInt8(crc >> 8)]
    }

    public var myTrimmed: String { my.trimmingCharacters(in: .whitespaces) }
    public var suffixTrimmed: String { suffix.trimmingCharacters(in: .whitespaces) }
}

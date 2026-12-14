import Foundation

/// D-STAR slow-data decoder. Feed the 3 slow-data bytes of every voice frame (still scrambled), in order.
///
/// Frame 0 of each 21-frame superframe carries sync (55 2D 16). The other 20 frames carry 10 six-byte blocks
/// split across frame pairs (odd frame = first half). After descrambling with 70 4F 93 the first byte of a block
/// is type|n: 0x3n = GPS/DPRS data (n bytes valid), 0x4n = text message block n (5 chars), 0x5n = header data.
public struct SlowDataDecoder {
    public enum Event: Equatable, Sendable {
        /// 20-character message (radio "TX message" / reflector text).
        case message(String)
        /// One complete GPS line. `dprs` is true for a CRC-valid "$$CRCxxxx,…" APRS packet.
        case gps(line: String, dprs: Bool)
    }

    private var frameIndex = 0
    private var half: [UInt8] = []
    private var text = [UInt8](repeating: 0x20, count: 20)
    private var textBlocks: UInt8 = 0
    private var gps: [UInt8] = []

    public init() {}

    public mutating func reset() {
        frameIndex = 0
        half.removeAll()
        textBlocks = 0
        gps.removeAll()
    }

    public mutating func feed(_ slow: [UInt8]) -> [Event] {
        guard slow.count == 3 else { return [] }
        if slow == DStarConst.syncBytes {
            frameIndex = 1
            half.removeAll()
            return []
        }
        if slow == [0x55, 0x55, 0x55] {  // end pattern
            reset()
            return []
        }
        defer { frameIndex += 1 }
        let d = zip(slow, DStarConst.scrambler).map { $0 ^ $1 }
        if frameIndex % 2 == 1 {
            half = d
            return []
        }
        guard half.count == 3 else { return [] }
        let block = half + d
        half.removeAll()
        return handle(block)
    }

    private mutating func handle(_ b: [UInt8]) -> [Event] {
        let type = b[0] & 0xF0
        let n = Int(b[0] & 0x0F)
        var out: [Event] = []
        switch type {
        case 0x40:
            let idx = n & 0x03
            for i in 0..<5 { text[idx * 5 + i] = b[1 + i] }
            textBlocks |= 1 << idx
            if textBlocks == 0x0F {
                textBlocks = 0
                var t = text
                if t[17] == 0x66 && t[18] == 0x66 && t[19] == 0x66 { t[17] = 0x20; t[18] = 0x20; t[19] = 0x20 }
                if t.allSatisfy({ $0 < 0x80 }) {
                    out.append(.message(Text.string(t)))
                }
            }
        case 0x30:
            let count = min(n, 5)
            for i in 0..<count {
                let c = b[1 + i]
                if c == 0x0D || c == 0x0A {
                    if let ev = finishGPSLine() { out.append(ev) }
                } else {
                    gps.append(c)
                    if gps.count > 256 { gps.removeAll() }
                }
            }
        default:
            break
        }
        return out
    }

    private mutating func finishGPSLine() -> Event? {
        defer { gps.removeAll() }
        guard !gps.isEmpty else { return nil }
        let line = String(decoding: gps, as: UTF8.self)
        return .gps(line: line, dprs: SlowDataDecoder.dprsPacket(line) != nil)
    }

    /// "$$CRCxxxx,PACKET" → PACKET if the CRC (D-STAR CRC over PACKET) matches.
    public static func dprsPacket(_ line: String) -> String? {
        guard line.hasPrefix("$$CRC"), line.count > 10 else { return nil }
        let chars = Array(line)
        guard chars[9] == "," else { return nil }
        let crcHex = String(chars[5..<9])
        let packet = String(chars[10...])
        guard let want = UInt16(crcHex, radix: 16) else { return nil }
        return CRC16.dstar(Array(packet.utf8)) == want ? packet : nil
    }

    /// APRS position from a TNC2 packet "SRC>DST,PATH:!DDMM.mmN/DDDMM.mmE…" in degrees.
    public static func position(fromAPRS packet: String) -> (lat: Double, lon: Double)? {
        guard let colon = packet.firstIndex(of: ":") else { return nil }
        let info = Array(packet[packet.index(after: colon)...])
        guard let first = info.first else { return nil }
        var start: Int
        switch first {
        case "!", "=": start = 1
        case "/", "@": start = 8
        case ";": start = 18
        case ")":
            guard let bang = info.firstIndex(where: { $0 == "!" || $0 == "_" }) else { return nil }
            start = bang + 1
        default: return nil
        }
        guard info.count >= start + 19 else { return nil }
        let lat = String(info[start..<(start + 8)])
        let lon = String(info[(start + 9)..<(start + 18)])
        func parse(_ s: String, degLen: Int) -> Double? {
            let c = Array(s)
            guard let deg = Double(String(c[0..<degLen])), let min = Double(String(c[degLen..<(c.count - 1)])) else { return nil }
            let v = deg + min / 60
            return (c.last == "S" || c.last == "W") ? -v : v
        }
        guard let la = parse(lat, degLen: 2), let lo = parse(lon, degLen: 3) else { return nil }
        return (la, lo)
    }
}

/// Encodes a 20-char text message into scrambled slow-data triplets. After the 24 message bytes it yields filler.
public struct SlowDataTextEncoder {
    private var data: [UInt8] = []
    private var pos = 0

    public init(text: String = "") { set(text) }

    public mutating func set(_ text: String) {
        let t = Text.ascii(text, 20)
        data = []
        for blk in 0..<4 {
            data.append(0x40 | UInt8(blk))
            data.append(contentsOf: t[(blk * 5)..<(blk * 5 + 5)])
        }
        pos = 0
    }

    public mutating func rewind() { pos = 0 }

    public mutating func next() -> [UInt8] {
        guard pos + 3 <= data.count else { return DStarConst.fillerSlow }
        let out = (0..<3).map { data[pos + $0] ^ DStarConst.scrambler[$0] }
        pos += 3
        return out
    }
}

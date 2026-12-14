// DMR burst structures, ported from MMDVMHost (G4KLX, GPL-2.0): DMRDefines.h, DMRLC, DMRFullLC, DMRSlotType,
// DMREMB, DMREmbeddedData, Sync. A burst is 33 bytes = 264 bits: 108 payload | 48 sync or EMB+embedded | 108 payload.

import Foundation

public enum DMR {
    public static let burstLength = 33

    public enum DataType: UInt8, Sendable {
        case voicePIHeader = 0x00, voiceLCHeader = 0x01, terminatorWithLC = 0x02, csbk = 0x03
        case mbcHeader = 0x04, mbcContinuation = 0x05, dataHeader = 0x06, rate12Data = 0x07
        case rate34Data = 0x08, idle = 0x09, rate1Data = 0x0A
    }

    /// Network / internal pseudo data types (MMDVMHost DT_VOICE_SYNC / DT_VOICE).
    public static let dtVoiceSync: UInt8 = 0xF0
    public static let dtVoice: UInt8 = 0xF1

    /// MMDVM modem→host control byte flags.
    public static let syncData: UInt8 = 0x40
    public static let syncAudio: UInt8 = 0x20

    static let bsAudioSync: [UInt8] = [0x07, 0x55, 0xFD, 0x7D, 0xF7, 0x5F, 0x70]
    static let bsDataSync: [UInt8] = [0x0D, 0xFF, 0x57, 0xD7, 0x5D, 0xF5, 0xD0]
    static let msAudioSync: [UInt8] = [0x07, 0xF7, 0xD5, 0xDD, 0x57, 0xDF, 0xD0]
    static let msDataSync: [UInt8] = [0x0D, 0x5D, 0x7F, 0x77, 0xFD, 0x75, 0x70]
    static let syncMask: [UInt8] = [0x0F, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xF0]

    static let idleBurst: [UInt8] = [
        0x53, 0xC2, 0x5E, 0xAB, 0xA8, 0x67, 0x1D, 0xC7, 0x38, 0x3B, 0xD9,
        0x36, 0x00, 0x0D, 0xFF, 0x57, 0xD7, 0x5D, 0xF5, 0xD0, 0x03, 0xF6,
        0xE4, 0x65, 0x17, 0x1B, 0x48, 0xCA, 0x6D, 0x4F, 0xC6, 0x10, 0xB4]
    static let silenceBurst: [UInt8] = [
        0xB9, 0xE8, 0x81, 0x52, 0x61, 0x73, 0x00, 0x2A, 0x6B, 0xB9, 0xE8,
        0x81, 0x52, 0x60, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x73, 0x00,
        0x2A, 0x6B, 0xB9, 0xE8, 0x81, 0x52, 0x61, 0x73, 0x00, 0x2A, 0x6B]

    /// `bsSourced` = duplex (repeater) sync; simplex/DMO hotspots use MS-sourced sync, as MMDVMHost does.
    static func addDataSync(_ b: inout [UInt8], bsSourced: Bool) {
        let s = bsSourced ? bsDataSync : msDataSync
        for i in 0..<7 { b[13 + i] = (b[13 + i] & ~syncMask[i]) | s[i] }
    }

    static func addAudioSync(_ b: inout [UInt8], bsSourced: Bool) {
        let s = bsSourced ? bsAudioSync : msAudioSync
        for i in 0..<7 { b[13 + i] = (b[13 + i] & ~syncMask[i]) | s[i] }
    }

    static func idle(colorCode: UInt8) -> [UInt8] {
        var b = idleBurst
        SlotType(colorCode: colorCode, dataType: DataType.idle.rawValue).write(into: &b)
        return b
    }
}

/// Link control: who is calling whom (DMRLC).
public struct DMRLC: Equatable, Sendable {
    public enum FLCO: UInt8, Sendable {
        case group = 0, userUser = 3, talkerAliasHeader = 4, talkerAliasBlock1 = 5, talkerAliasBlock2 = 6,
             talkerAliasBlock3 = 7, gpsInfo = 8
    }

    public var pf = false
    public var r = false
    public var flcoRaw: UInt8 = 0
    public var fid: UInt8 = 0
    public var options: UInt8 = 0
    public var srcId: UInt32
    public var dstId: UInt32

    public var isGroup: Bool { flcoRaw == FLCO.group.rawValue }

    public init(group: Bool, srcId: UInt32, dstId: UInt32) {
        flcoRaw = group ? FLCO.group.rawValue : FLCO.userUser.rawValue
        self.srcId = srcId
        self.dstId = dstId
    }

    public init(bytes b: [UInt8]) {
        pf = b[0] & 0x80 != 0
        r = b[0] & 0x40 != 0
        flcoRaw = b[0] & 0x3F
        fid = b[1]
        options = b[2]
        dstId = UInt32(b[3]) << 16 | UInt32(b[4]) << 8 | UInt32(b[5])
        srcId = UInt32(b[6]) << 16 | UInt32(b[7]) << 8 | UInt32(b[8])
    }

    public var bytes: [UInt8] {
        var b0 = flcoRaw
        if pf { b0 |= 0x80 }
        if r { b0 |= 0x40 }
        return [b0, fid, options, UInt8((dstId >> 16) & 0xFF), UInt8((dstId >> 8) & 0xFF), UInt8(dstId & 0xFF),
                UInt8((srcId >> 16) & 0xFF), UInt8((srcId >> 8) & 0xFF), UInt8(srcId & 0xFF)]
    }
}

/// Full LC in voice headers / terminators: 9 LC bytes + RS(12,9) parity XOR a type mask, BPTC-coded.
enum FullLC {
    private static func mask(_ dt: DMR.DataType) -> [UInt8] {
        dt == .voiceLCHeader ? [0x96, 0x96, 0x96] : [0x99, 0x99, 0x99]
    }

    static func decode(_ burst: [UInt8], type: DMR.DataType) -> DMRLC? {
        var lc = BPTC19696.decode(burst)
        let m = mask(type)
        lc[9] ^= m[0]; lc[10] ^= m[1]; lc[11] ^= m[2]
        guard RS129.check(lc) else { return nil }
        return DMRLC(bytes: lc)
    }

    static func encode(_ lc: DMRLC, into burst: inout [UInt8], type: DMR.DataType) {
        var d = lc.bytes
        let p = RS129.parity(d)
        let m = mask(type)
        d += [p[2] ^ m[0], p[1] ^ m[1], p[0] ^ m[2]]
        BPTC19696.encode(d, into: &burst)
    }
}

/// Colour code + data type, Golay(20,8)-coded around the sync.
struct SlotType {
    var colorCode: UInt8
    var dataType: UInt8

    init(colorCode: UInt8, dataType: UInt8) {
        self.colorCode = colorCode
        self.dataType = dataType
    }

    init(burst d: [UInt8]) {
        var st: [UInt8] = [0, 0, 0]
        st[0] = (d[12] << 2) & 0xFC
        st[0] |= (d[13] >> 6) & 0x03
        st[1] = (d[13] << 2) & 0xC0
        st[1] |= (d[19] << 2) & 0x3C
        st[1] |= (d[20] >> 6) & 0x03
        st[2] = (d[20] << 2) & 0xF0
        let code = Golay2087.decode(st)
        colorCode = (code >> 4) & 0x0F
        dataType = code & 0x0F
    }

    func write(into d: inout [UInt8]) {
        let st = Golay2087.encode(((colorCode << 4) & 0xF0) | (dataType & 0x0F))
        d[12] = (d[12] & 0xC0) | ((st[0] >> 2) & 0x3F)
        d[13] = (d[13] & 0x0F) | ((st[0] << 6) & 0xC0) | ((st[1] >> 2) & 0x30)
        d[19] = (d[19] & 0xF0) | ((st[1] >> 2) & 0x0F)
        d[20] = (d[20] & 0x03) | ((st[1] << 6) & 0xC0) | ((st[2] >> 2) & 0x3C)
    }
}

/// Embedded signalling field of voice bursts B–F: colour code, PI, LCSS, QR(16,7)-coded.
struct EMB {
    var colorCode: UInt8 = 0
    var pi = false
    var lcss: UInt8 = 0

    init(colorCode: UInt8, lcss: UInt8) {
        self.colorCode = colorCode
        self.lcss = lcss
    }

    init(burst d: [UInt8]) {
        let e: [UInt8] = [((d[13] << 4) & 0xF0) | ((d[14] >> 4) & 0x0F), ((d[18] << 4) & 0xF0) | ((d[19] >> 4) & 0x0F)]
        let code = QR1676.decode(e)
        colorCode = (code >> 4) & 0x0F
        pi = code & 0x08 != 0
        lcss = (code >> 1) & 0x03
    }

    func write(into d: inout [UInt8]) {
        var v = (colorCode << 4) & 0xF0
        if pi { v |= 0x08 }
        v |= (lcss << 1) & 0x06
        let e = QR1676.encode(v >> 1)
        d[13] = (d[13] & 0xF0) | ((e[0] >> 4) & 0x0F)
        d[14] = (d[14] & 0x0F) | ((e[0] << 4) & 0xF0)
        d[18] = (d[18] & 0xF0) | ((e[1] >> 4) & 0x0F)
        d[19] = (d[19] & 0x0F) | ((e[1] << 4) & 0xF0)
    }
}

/// Embedded LC spread over voice bursts B–E (Hamming(16,11,4) + column parity + 5-bit checksum).
struct EmbeddedLC {
    private var raw = [Bool](repeating: false, count: 128)
    private var data = [Bool](repeating: false, count: 72)
    private var stage = 0  // 0 none, 1 first, 2 second, 3 third
    private(set) var isValid = false
    private(set) var flcoRaw: UInt8 = 0

    init() {}

    init(lc: DMRLC) { setLC(lc) }

    mutating func reset() {
        stage = 0
        isValid = false
    }

    mutating func setLC(_ lc: DMRLC) {
        data = Bits.fromBytes(lc.bytes)
        flcoRaw = lc.flcoRaw
        isValid = true
        encode()
    }

    var lc: DMRLC? {
        guard isValid, flcoRaw == DMRLC.FLCO.group.rawValue || flcoRaw == DMRLC.FLCO.userUser.rawValue else { return nil }
        return DMRLC(bytes: Bits.toBytes(data))
    }

    var rawLC: [UInt8]? { isValid ? Bits.toBytes(data) : nil }

    private mutating func encode() {
        let crc = FiveBitCRC.compute(data)
        var d = [Bool](repeating: false, count: 128)
        d[106] = crc & 0x01 != 0
        d[90] = crc & 0x02 != 0
        d[74] = crc & 0x04 != 0
        d[58] = crc & 0x08 != 0
        d[42] = crc & 0x10 != 0
        var b = 0
        for r in [0..<11, 16..<27, 32..<42, 48..<58, 64..<74, 80..<90, 96..<106] {
            for a in r { d[a] = data[b]; b += 1 }
        }
        for a in stride(from: 0, to: 112, by: 16) { Hamming.encode16114(&d, a) }
        for a in 0..<16 {
            d[a + 112] = d[a] ^ d[a + 16] ^ d[a + 32] ^ d[a + 48] ^ d[a + 64] ^ d[a + 80] ^ d[a + 96]
        }
        b = 0
        for a in 0..<128 {
            raw[a] = d[b]
            b += 16
            if b > 127 { b -= 127 }
        }
    }

    private mutating func decode() {
        var d = [Bool](repeating: false, count: 128)
        var b = 0
        for a in 0..<128 {
            d[b] = raw[a]
            b += 16
            if b > 127 { b -= 127 }
        }
        for a in stride(from: 0, to: 112, by: 16) where !Hamming.decode16114(&d, a) { return }
        for a in 0..<16 {
            if d[a] ^ d[a + 16] ^ d[a + 32] ^ d[a + 48] ^ d[a + 64] ^ d[a + 80] ^ d[a + 96] ^ d[a + 112] { return }
        }
        var out = [Bool]()
        for r in [0..<11, 16..<27, 32..<42, 48..<58, 64..<74, 80..<90, 96..<106] { for a in r { out.append(d[a]) } }
        var crc = 0
        if d[42] { crc += 16 }
        if d[58] { crc += 8 }
        if d[74] { crc += 4 }
        if d[90] { crc += 2 }
        if d[106] { crc += 1 }
        guard FiveBitCRC.compute(out) == crc else { return }
        data = out
        isValid = true
        flcoRaw = Bits.byte(out, 0) & 0x3F
    }

    /// Feed a voice burst with its LCSS; returns true when a complete, valid LC has just been assembled.
    mutating func add(_ burst: [UInt8], lcss: UInt8) -> Bool {
        let bits = Bits.fromBytes(Array(burst[14...18]))
        let chunk = Array(bits[4..<36])
        switch (lcss, stage) {
        case (1, _):
            for a in 0..<32 { raw[a] = chunk[a] }
            stage = 1
            isValid = false
        case (3, 1):
            for a in 0..<32 { raw[a + 32] = chunk[a] }
            stage = 2
        case (3, 2):
            for a in 0..<32 { raw[a + 64] = chunk[a] }
            stage = 3
        case (2, 3):
            for a in 0..<32 { raw[a + 96] = chunk[a] }
            stage = 0
            decode()
            if isValid { encode() }
            return isValid
        default:
            break
        }
        return false
    }

    /// Writes the embedded fragment for voice burst n (1…4 = B…E; others get a null fragment); returns the LCSS.
    func write(into d: inout [UInt8], n: Int) -> UInt8 {
        guard n >= 1 && n < 5 else {
            d[14] &= 0xF0; d[15] = 0; d[16] = 0; d[17] = 0; d[18] &= 0x0F
            return 0
        }
        let k = n - 1
        var bits = [Bool](repeating: false, count: 40)
        for i in 0..<32 { bits[4 + i] = raw[k * 32 + i] }
        let by = Bits.toBytes(bits)
        d[14] = (d[14] & 0xF0) | (by[0] & 0x0F)
        d[15] = by[1]
        d[16] = by[2]
        d[17] = by[3]
        d[18] = (d[18] & 0x0F) | (by[4] & 0xF0)
        switch k {
        case 0: return 1
        case 3: return 2
        default: return 3
        }
    }
}

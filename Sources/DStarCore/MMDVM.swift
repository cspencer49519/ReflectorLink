import Foundation

/// MMDVM serial protocol (host side). Frame = E0 len cmd payload…, `len` counts the whole frame. len == 0 means a long
/// frame: the next byte is (length − 255) and cmd follows it (MMDVMHost Modem.cpp getResponse).
///
/// The parser and builders cover every mode MMDVMHost knows, so DMR/YSF/P25/NXDN can be added on top. D-STAR is the
/// only mode wired to the network today (the TH-D74 on OpenD74 and the TH-D75 are D-STAR-only terminals).
public enum MMDVM {
    public enum Cmd: UInt8 {
        case getVersion = 0x00, getStatus = 0x01, setConfig = 0x02, setMode = 0x03, setFreq = 0x04
        case sendCWID = 0x0A
        case dstarHeader = 0x10, dstarData = 0x11, dstarLost = 0x12, dstarEOT = 0x13
        case dmrData1 = 0x18, dmrLost1 = 0x19, dmrData2 = 0x1A, dmrLost2 = 0x1B
        case dmrShortLC = 0x1C, dmrStart = 0x1D, dmrAbort = 0x1E
        case ysfData = 0x20, ysfLost = 0x21
        case p25Header = 0x30, p25LDU = 0x31, p25Lost = 0x32
        case nxdnData = 0x40, nxdnLost = 0x41
        case m17LinkSetup = 0x45, m17Stream = 0x46, m17Packet = 0x47, m17Lost = 0x48, m17EOT = 0x49
        case pocsagData = 0x50
        case ack = 0x70, nak = 0x7F
        case serialData = 0x80, transparent = 0x90, qsoInfo = 0x91
    }

    /// Modem states for SET_MODE / GET_STATUS.
    public enum ModemMode: UInt8, Sendable {
        case idle = 0, dstar = 1, dmr = 2, ysf = 3, p25 = 4, nxdn = 5, pocsag = 6, m17 = 7, fm = 10
    }

    /// Capability bits (v2 caps1). The SET_CONFIG mode byte matches up to NXDN; there M17 is 0x40 (see setConfig).
    public struct Modes: OptionSet, Sendable, Hashable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }
        public static let dstar = Modes(rawValue: 0x01)
        public static let dmr = Modes(rawValue: 0x02)
        public static let ysf = Modes(rawValue: 0x04)
        public static let p25 = Modes(rawValue: 0x08)
        public static let nxdn = Modes(rawValue: 0x10)
        public static let m17 = Modes(rawValue: 0x20)
        public static let fm = Modes(rawValue: 0x40)

        public var names: [String] {
            var n: [String] = []
            if contains(.dstar) { n.append("D-STAR") }
            if contains(.dmr) { n.append("DMR") }
            if contains(.ysf) { n.append("YSF") }
            if contains(.p25) { n.append("P25") }
            if contains(.nxdn) { n.append("NXDN") }
            if contains(.m17) { n.append("M17") }
            if contains(.fm) { n.append("FM") }
            return n
        }
    }

    // MARK: - Builders

    public static func frame(_ cmd: UInt8, _ payload: [UInt8] = []) -> [UInt8] {
        let total = payload.count + 3
        if total <= 255 {
            return [0xE0, UInt8(total), cmd] + payload
        }
        // Long frame: E0 00 (len-255) cmd payload, len counts all bytes.
        let longTotal = payload.count + 4
        return [0xE0, 0x00, UInt8(longTotal - 255), cmd] + payload
    }

    public static func frame(_ cmd: Cmd, _ payload: [UInt8] = []) -> [UInt8] { frame(cmd.rawValue, payload) }

    public static var getVersion: [UInt8] { frame(.getVersion) }
    public static var getStatus: [UInt8] { frame(.getStatus) }
    public static var dstarEOT: [UInt8] { frame(.dstarEOT) }
    public static var dstarLost: [UInt8] { frame(.dstarLost) }

    public static func setMode(_ mode: ModemMode) -> [UInt8] { frame(.setMode, [mode.rawValue]) }

    /// D-STAR terminal SET_CONFIG: E0 15 02 82 01 0A 01 80 80 01 00 80 80 80 80 80 80 80 80 04 80
    /// (flags 0x82 = simplex + TX invert, modes = D-STAR only, txDelay 100 ms, mode D-STAR, levels 0x80).
    /// The TH-D75 ACKs SET_CONFIG only when the mode-enable byte is exactly 0x01.
    public static var setConfigDStar: [UInt8] {
        frame(.setConfig, [0x82, 0x01, 0x0A, 0x01, 0x80, 0x80, 0x01, 0x00, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x04, 0x80])
    }

    /// MMDVMHost CModem::setConfig1 (26 bytes) with its defaults: TX delay 100 ms, all levels 50 %, DC offsets 0,
    /// YSF TX hang 4, P25/NXDN/M17 TX hang 5. `simplex` sets 0x80 (DMO).
    public static func setConfig(modes: Modes, simplex: Bool, colorCode: UInt8) -> [UInt8] {
        let lvl: UInt8 = 128
        // Mode byte: D-STAR…NXDN as in caps1, POCSAG 0x20, M17 0x40.
        let modeByte = (modes.rawValue & 0x1F) | (modes.contains(.m17) ? 0x40 : 0)
        return frame(.setConfig, [simplex ? 0x80 : 0x00, modeByte, 10, ModemMode.idle.rawValue, lvl, lvl,
                                  colorCode & 0x0F, 0, 128, lvl, lvl, lvl, lvl, 128, 128, lvl, 4, lvl, lvl, 5, 5, lvl, 5])
    }

    /// SET_FREQ: E0 0C 04 00 rx(LE32) tx(LE32). TH-D74/D75 ACK and ignore it.
    public static func setFreq(_ hz: UInt32) -> [UInt8] {
        let le: [UInt8] = [UInt8(hz & 0xFF), UInt8((hz >> 8) & 0xFF), UInt8((hz >> 16) & 0xFF), UInt8(hz >> 24)]
        return frame(.setFreq, [0x00] + le + le)
    }

    public static func dstarHeader(_ header: DStarHeader) -> [UInt8] { frame(.dstarHeader, header.bytes) }

    /// 12 bytes: 9 AMBE + 3 slow data (on-air order, slow data scrambled).
    public static func dstarData(_ frame12: [UInt8]) -> [UInt8] {
        precondition(frame12.count == 12)
        return frame(.dstarData, frame12)
    }

    // MARK: - Received messages

    public struct VersionInfo: Sendable, Equatable {
        public var protocolVersion: UInt8
        public var description: String
        /// v2 only.
        public var capabilities: Modes?

        /// Modes the modem can actually carry. v1 doesn't say, so infer from the description: the TH-D75
        /// ("TH-D75 RTM…") and OpenD74 ("… D-Star terminal") are D-STAR-only.
        public var effectiveModes: Modes {
            if let c = capabilities { return c }
            let d = description.lowercased()
            if d.contains("d-star terminal") || d.hasPrefix("th-d75") || d.contains("rtm") { return [.dstar] }
            return [.dstar, .dmr, .ysf, .p25, .nxdn, .m17]
        }
    }

    public struct Status: Sendable, Equatable {
        public var enabledModes: Modes = []
        public var state: UInt8 = 0
        public var tx = false
        public var flags: UInt8 = 0
        public var dstarSpace: UInt8 = 0
        public var dmrSpace1: UInt8 = 0
        public var dmrSpace2: UInt8 = 0
        public var ysfSpace: UInt8 = 0
        public var p25Space: UInt8 = 0
        public var nxdnSpace: UInt8 = 0
        public var m17Space: UInt8 = 0
    }

    public enum Message: Sendable, Equatable {
        case version(VersionInfo)
        case status(Status)
        case ack(command: UInt8)
        case nak(command: UInt8, reason: UInt8)
        case dstarHeader(DStarHeader)
        case dstarData([UInt8])
        case dstarLost
        case dstarEOT
        /// Raw frames for the other modes; kept intact (ctl byte + raw channel bits) for future mode handlers.
        case other(command: UInt8, payload: [UInt8])
        case debug(String)
    }

    /// Byte-at-a-time frame assembler, including long frames.
    public struct Parser {
        private var buf = [UInt8]()
        private var expected = -1
        private var waitingExtended = false
        public private(set) var protocolVersion: UInt8 = 1

        public init() {}

        public mutating func reset() {
            buf.removeAll(keepingCapacity: true)
            expected = -1
            waitingExtended = false
        }

        public mutating func feed<C: Collection>(_ bytes: C) -> [Message] where C.Element == UInt8 {
            var out: [Message] = []
            for b in bytes {
                if let m = feed(byte: b) { out.append(m) }
            }
            return out
        }

        public mutating func feed(byte b: UInt8) -> Message? {
            if buf.isEmpty {
                if b == 0xE0 { buf.append(b) }
                return nil
            }
            buf.append(b)
            let n = buf.count
            if n == 2 {
                let len = Int(b)
                if len == 0 {
                    waitingExtended = true
                    return nil
                }
                if len < 3 {
                    reset()
                    return nil
                }
                expected = len
            }
            if waitingExtended && n == 3 {
                expected = Int(b) + 255
                waitingExtended = false
                if expected > 512 {
                    reset()
                    return nil
                }
            }
            guard expected > 0, n >= expected else { return nil }
            let frame = buf
            let long = frame[1] == 0
            reset()
            let typeIndex = long ? 3 : 2
            guard frame.count > typeIndex else { return nil }
            let cmd = frame[typeIndex]
            let p = Array(frame[(typeIndex + 1)...])
            return decode(cmd: cmd, payload: p)
        }

        private mutating func decode(cmd: UInt8, payload p: [UInt8]) -> Message? {
            switch cmd {
            case Cmd.getVersion.rawValue:
                guard p.count >= 1 else { return nil }
                let v = p[0]
                protocolVersion = v
                if v >= 2, p.count >= 20 {
                    let caps = Modes(rawValue: p[1])
                    let descStart = min(p.count, 20)
                    let desc = String(decoding: p[descStart...].prefix { $0 != 0 }, as: UTF8.self)
                    return .version(VersionInfo(protocolVersion: v, description: desc, capabilities: caps))
                }
                let desc = String(decoding: p.dropFirst().prefix { $0 != 0 }, as: UTF8.self)
                return .version(VersionInfo(protocolVersion: v, description: desc, capabilities: nil))

            case Cmd.getStatus.rawValue:
                var s = Status()
                if protocolVersion >= 2 {
                    guard p.count >= 9 else { return nil }
                    s.state = p[0]; s.flags = p[1]
                    s.dstarSpace = p[3]; s.dmrSpace1 = p[4]; s.dmrSpace2 = p[5]; s.ysfSpace = p[6]
                    s.p25Space = p[7]; s.nxdnSpace = p[8]
                    if p.count > 9 { s.m17Space = p[9] }
                } else {
                    guard p.count >= 4 else { return nil }
                    s.enabledModes = Modes(rawValue: p[0]); s.state = p[1]; s.flags = p[2]; s.dstarSpace = p[3]
                    if p.count > 4 { s.dmrSpace1 = p[4] }
                    if p.count > 5 { s.dmrSpace2 = p[5] }
                    if p.count > 6 { s.ysfSpace = p[6] }
                    if p.count > 7 { s.p25Space = p[7] }
                    if p.count > 8 { s.nxdnSpace = p[8] }
                    if p.count > 10 { s.m17Space = p[10] }  // [9] is POCSAG
                }
                s.tx = (s.flags & 0x01) != 0
                return .status(s)

            case Cmd.ack.rawValue:
                return .ack(command: p.first ?? 0)
            case Cmd.nak.rawValue:
                guard p.count >= 2 else { return nil }
                return .nak(command: p[0], reason: p[1])

            case Cmd.dstarHeader.rawValue:
                guard p.count >= 41, let h = DStarHeader(bytes: p.prefix(41)) else { return nil }
                return .dstarHeader(h)
            case Cmd.dstarData.rawValue:
                guard p.count >= 12 else { return nil }
                return .dstarData(Array(p.prefix(12)))
            case Cmd.dstarLost.rawValue:
                return .dstarLost
            case Cmd.dstarEOT.rawValue:
                return .dstarEOT

            case 0xF1...0xF5:
                return .debug(String(decoding: p.prefix { $0 != 0 }, as: UTF8.self))

            default:
                return .other(command: cmd, payload: p)
            }
        }
    }
}

import Foundation

/// DCS (DCS and XLX reflectors, UDP 30051).
///
/// Link:   → 519 bytes: call[8] myModule refModule ' ' refName[8] + HTML client badge, space-padded
///         ← 14 bytes, "ACK"/"NAK" at 10..12
/// Keep-alive: ← 22 bytes → call[7] myModule ' ' destination[8] (no keep-alive for 20 s → link again)
/// Unlink: → call[8] myModule ' ' 0x00 refName[7] ' '  (19 bytes)
/// Voice:  100-byte frames carrying the header on every frame:
///     0..3 "0001", 4..6 flags, 7..42 RPT2 RPT1 UR MY SFX, 43..44 session (LE), 45 seq | 0x40 end,
///     46..57 AMBE+slow, 58..60 frame counter (LE24), 61..63 01 00 21, 64.. client text.
public final class DCSClient: ReflectorClientBase, ReflectorClient {
    /// Shown in the reflector's dashboard.
    public static var clientBadge = "<table border=\"0\" width=\"95%\"><tr><td width=\"100%\"><font size=\"2\"><b>ReflectorLink</b> for \(osName)</font></td></tr></table>"
    public static var clientText = Text.pad("ReflectorLink \(osName)", 22)

    #if os(Windows)
    static let osName = "Windows"
    #elseif os(Linux)
    static let osName = "Linux"
    #else
    static let osName = "macOS"
    #endif

    private var lastKeepalive = Date.distantPast
    private var rxSession: Int?

    // TX
    private var txHeader: DStarHeader?
    private var txCounter = 0

    public override init(target: ReflectorTarget, callsign: String, gatewayModule: Character, queue: DispatchQueue) {
        super.init(target: target, callsign: callsign, gatewayModule: gatewayModule, queue: queue)
    }

    public func link() {
        openSocket()
        state = .linking
        lastKeepalive = .distantPast
        startTimer()
    }

    public func unlink() {
        if udp != nil {
            let s = Text.pad(callsign, 8) + String(gatewayModule) + " "
            let tail = Text.pad(target.name, 7) + " "
            send(Array(s.utf8) + [0x00] + Array(tail.utf8))
        }
        stopSocket()
        state = .unlinked
    }

    var loginBytes: [UInt8] {
        let s = Text.pad(callsign, 8) + String(gatewayModule) + String(target.module) + " " + Text.pad(target.name, 8)
            + DCSClient.clientBadge
        var b = Array(s.utf8.prefix(519))
        b += [UInt8](repeating: 0x20, count: 519 - b.count)
        return b
    }

    override func tick() {
        if Date().timeIntervalSince(lastKeepalive) > 20, state != .linking, state.isActive {
            onEvent?(.log("DCS: no keep-alive for 20 s, linking again"))
            state = .linking
        }
        if state == .linking { send(loginBytes) }
    }

    override func received(_ b: [UInt8]) {
        switch b.count {
        case 14:
            let r = String(decoding: b[10..<13], as: UTF8.self)
            if r == "ACK" {
                state = .linked
                lastKeepalive = Date()
            } else if r == "NAK" {
                state = .refused("link rejected")
                unlink()
            }
        case 22:
            let s = Text.pad(callsign, 7) + String(gatewayModule) + " " + target.destination
            send(Array(s.utf8))
            lastKeepalive = Date()
        case 100:
            guard b[0] == 0x30, b[1] == 0x30, b[2] == 0x30, b[3] == 0x31 else { return }
            handleVoice(b)
        default:
            break
        }
    }

    private func handleVoice(_ b: [UInt8]) {
        let session = Int(b[43]) | (Int(b[44]) << 8)
        let seqByte = b[45]
        if session != rxSession {
            rxSession = session
            if let h = DStarHeader(bytes: b[4..<43]) {
                onEvent?(.streamStart(header: h, streamID: UInt16(session)))
            }
        }
        if (seqByte & 0x40) != 0 {
            onEvent?(.streamEnd)
            return
        }
        onEvent?(.voice(seq: Int(seqByte & 0x1F), frame: Array(b[46..<58])))
    }

    // MARK: TX

    public func beginTX(header: DStarHeader) {
        txStreamID = newStreamID()
        txSeq = 0
        txCounter = 0
        txHeader = header
    }

    private func frame(_ payload: [UInt8], end: Bool) -> [UInt8] {
        var f = [UInt8](repeating: 0, count: 100)
        f[0] = 0x30; f[1] = 0x30; f[2] = 0x30; f[3] = 0x31
        if let h = txHeader {
            let body = h.bodyBytes  // flags + 36 callsign bytes
            for i in 0..<36 { f[7 + i] = body[3 + i] }
        }
        f[43] = UInt8(txStreamID & 0xFF)
        f[44] = UInt8(txStreamID >> 8)
        f[45] = end ? (txSeq | 0x40) : txSeq
        for i in 0..<12 { f[46 + i] = payload[i] }
        f[58] = UInt8(txCounter & 0xFF)
        f[59] = UInt8((txCounter >> 8) & 0xFF)
        f[60] = UInt8((txCounter >> 16) & 0xFF)
        f[61] = 0x01; f[62] = 0x00; f[63] = 0x21
        let text = Array(DCSClient.clientText.utf8.prefix(36))
        for (i, c) in text.enumerated() { f[64 + i] = c }
        return f
    }

    public func sendVoice(_ frame12: [UInt8]) {
        guard txHeader != nil else { return }
        send(frame(frame12, end: false))
        txCounter += 1
        txSeq = (txSeq + 1) % 21
    }

    public func endTX() {
        guard txHeader != nil else { return }
        send(frame([0x55, 0x55, 0x55, 0x55, 0xC8, 0x7A, 0x00, 0x00, 0x00, 0x55, 0x55, 0x55], end: true))
        txHeader = nil
    }
}

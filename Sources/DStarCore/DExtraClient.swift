import Foundation

/// DExtra (XRF reflectors, UDP 30001): the standard DExtra link protocol, with the same DSVT frames as D-Plus minus the 2-byte prefix.
///
/// Link:   → call[8] myModule refModule 0x00 (11 B)   ← same + "ACK"/"NAK" + 0x00 (14 B)
/// Keep-alive: both sides send call[8] 0x00 (9 B); nothing heard for 30 s → link again
/// Unlink: → call[8] myModule ' ' 0x00
/// Data:   56-byte header, 27-byte voice (seq | 0x40 on the last frame)
public final class DExtraClient: ReflectorClientBase, ReflectorClient {
    private var lastHeard = Date.distantPast
    private var selectedStream: UInt16?
    private var txHeader: DStarHeader?

    public override init(target: ReflectorTarget, callsign: String, gatewayModule: Character, queue: DispatchQueue) {
        super.init(target: target, callsign: callsign, gatewayModule: gatewayModule, queue: queue)
    }

    private var callBytes: [UInt8] { Text.ascii(callsign, 8) }

    public func link() {
        openSocket()
        state = .linking
        lastHeard = .distantPast
        startTimer()
    }

    public func unlink() {
        if udp != nil { send(callBytes + [UInt8(ascii: gatewayModule), 0x20, 0x00]) }
        stopSocket()
        state = .unlinked
    }

    override func tick() {
        if state == .linked, Date().timeIntervalSince(lastHeard) > 30 {
            onEvent?(.log("DExtra: reflector silent for 30 s, linking again"))
            state = .linking
        }
        switch state {
        case .linking:
            send(callBytes + [UInt8(ascii: gatewayModule), UInt8(ascii: target.module), 0x00])
        case .linked:
            send(callBytes + [0x00])
        default:
            break
        }
    }

    override func received(_ b: [UInt8]) {
        lastHeard = Date()
        switch b.count {
        case 14:
            let r = String(decoding: b[10..<13], as: UTF8.self)
            if r == "ACK" { state = .linked }
            if r == "NAK" { state = .refused("link rejected"); unlink() }
        case 11 where state == .linking:
            // Some reflectors echo the 11-byte link request as the acknowledgement.
            if b[9] == UInt8(ascii: target.module) { state = .linked }
        case 27, 56:
            guard let f = DSVT.parse(b) else { return }
            if f.isHeader {
                guard let h = DStarHeader(bytes: f.payload) else { return }
                if selectedStream != f.streamID {
                    selectedStream = f.streamID
                    onEvent?(.streamStart(header: h, streamID: f.streamID))
                }
            } else if f.streamID == selectedStream {
                if (f.seqByte & 0x40) != 0 {
                    selectedStream = nil
                    onEvent?(.streamEnd)
                } else {
                    onEvent?(.voice(seq: Int(f.seqByte & 0x1F), frame: Array(f.payload.prefix(12))))
                }
            }
        default:
            break
        }
    }

    public func beginTX(header: DStarHeader) {
        txStreamID = newStreamID()
        txSeq = 0
        txHeader = header
        for _ in 0..<2 { send(DSVT.header(streamID: txStreamID, header: header)) }
    }

    public func sendVoice(_ frame12: [UInt8]) {
        guard let h = txHeader else { return }
        if txSeq == 0 { send(DSVT.header(streamID: txStreamID, header: h)) }
        send(DSVT.voice(streamID: txStreamID, seq: txSeq, frame: frame12))
        txSeq = (txSeq + 1) % 21
    }

    public func endTX() {
        guard txHeader != nil else { return }
        send(DSVT.voice(streamID: txStreamID, seq: txSeq | 0x40,
                        frame: [0x55, 0x55, 0x55, 0x55, 0xC8, 0x7A, 0x00, 0x00, 0x00, 0x55, 0x55, 0x55]))
        txHeader = nil
    }
}

extension UInt8 {
    init(ascii c: Character) { self = c.asciiValue ?? 0x20 }
}

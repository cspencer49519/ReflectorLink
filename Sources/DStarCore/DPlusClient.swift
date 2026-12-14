import Foundation

/// D-Plus (REF reflectors, UDP 20001).
///
/// Link:  → 05 00 18 00 01            ← 05 00 18 00 01 (echo)
/// Login: → 1C C0 04 00 call[16] "DV019999"   ← 08 C0 04 00 "OKRW" | "BUSY"
/// Ping:  ← 03 60 00 → 03 60 00 (no ping for 20 s → log in again)
/// Unlink: → 05 00 18 00 00
/// Data: [len, 0x80] + DSVT (58-byte header, 29-byte voice, 32-byte end).
public final class DPlusClient: ReflectorClientBase, ReflectorClient {
    private var lastPing = Date.distantPast
    private var selectedStream: UInt16?
    private var announcedStream: UInt16?

    public override init(target: ReflectorTarget, callsign: String, gatewayModule: Character, queue: DispatchQueue) {
        super.init(target: target, callsign: callsign, gatewayModule: gatewayModule, queue: queue)
    }

    public func link() {
        openSocket()
        state = .linking
        lastPing = .distantPast
        startTimer()
    }

    public func unlink() {
        if udp != nil { send([0x05, 0x00, 0x18, 0x00, 0x00]) }
        stopSocket()
        state = .unlinked
    }

    override func tick() {
        if Date().timeIntervalSince(lastPing) > 20, state == .linked || state == .authorizing {
            onEvent?(.log("D-Plus: no ping for 20 s, logging in again"))
            state = .linking
        }
        switch state {
        case .linking: send([0x05, 0x00, 0x18, 0x00, 0x01])
        case .authorizing: sendLogin()
        default: break
        }
    }

    private func sendLogin() {
        var b = [UInt8](repeating: 0, count: 28)
        b[0] = 0x1C; b[1] = 0xC0; b[2] = 0x04; b[3] = 0x00
        let call = Array(callsign.trimmingCharacters(in: .whitespaces).utf8.prefix(16))
        for (i, c) in call.enumerated() { b[4 + i] = c }
        let dev: [UInt8] = Array("DV019999".utf8)
        for i in 0..<8 { b[20 + i] = dev[i] }
        send(b)
    }

    private func ping() {
        send([0x03, 0x60, 0x00])
        lastPing = Date()
    }

    override func received(_ b: [UInt8]) {
        switch b.count {
        case 3:
            ping()
        case 5:
            if b[4] == 0x01 {
                state = .authorizing
                sendLogin()
            } else if b[4] == 0x00 {
                state = .unlinked
                onEvent?(.log("D-Plus: reflector logged us out"))
            }
        case 8:
            let reply = String(decoding: b[4..<8], as: UTF8.self)
            if reply == "BUSY" {
                state = .refused("reflector busy")
                unlink()
            } else {
                state = .linked
                ping()
            }
        case 29, 32, 58:
            guard b[1] == 0x80, let f = DSVT.parse(b[2...]) else { return }
            handleData(f, length: b.count)
        default:
            break
        }
    }

    private func handleData(_ f: DSVT.Parsed, length: Int) {
        if f.isHeader {
            guard let h = DStarHeader(bytes: f.payload) else { return }
            let dest = target.destination
            guard h.rpt2 == dest || h.rpt1 == dest else { return }
            selectedStream = f.streamID
            if announcedStream != f.streamID {
                announcedStream = f.streamID
                onEvent?(.streamStart(header: h, streamID: f.streamID))
            }
            return
        }
        guard f.streamID == selectedStream else { return }
        if length == 32 || (f.seqByte & 0x40) != 0 {
            selectedStream = nil
            onEvent?(.streamEnd)
            return
        }
        onEvent?(.voice(seq: Int(f.seqByte & 0x1F), frame: Array(f.payload.prefix(12))))
    }

    // MARK: TX

    private var txHeader: DStarHeader?

    public func beginTX(header: DStarHeader) {
        txStreamID = newStreamID()
        txSeq = 0
        txHeader = header
        sendHeader()
        sendHeader()
    }

    private func sendHeader() {
        guard let h = txHeader else { return }
        send([58, 0x80] + DSVT.header(streamID: txStreamID, header: h))
    }

    public func sendVoice(_ frame12: [UInt8]) {
        guard txHeader != nil else { return }
        if txSeq == 0 { sendHeader(); sendHeader() }  // re-send the header every superframe
        send([29, 0x80] + DSVT.voice(streamID: txStreamID, seq: txSeq, frame: frame12))
        txSeq = (txSeq + 1) % 21
    }

    public func endTX() {
        guard txHeader != nil else { return }
        // End-of-stream frame.
        let sid = [UInt8(txStreamID & 0xFF), UInt8(txStreamID >> 8)]
        let end: [UInt8] = [32, 0x80, 0x44, 0x53, 0x56, 0x54, 0x20, 0x00, 0x81, 0x00, 0x20, 0x00, 0x01, 0x02] + sid
            + [txSeq | 0x40, 0x55, 0xC8, 0x7A, 0x55, 0x55, 0x55, 0x55, 0x55, 0x55, 0x55, 0x55, 0x55, 0x25, 0x1A, 0xC6]
        send(end)
        txSeq = 0
        txHeader = nil
    }
}

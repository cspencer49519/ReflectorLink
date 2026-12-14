// DMR simplex (DMO) hotspot logic for slot 2, ported from MMDVMHost CDMRSlot (G4KLX, GPL-2.0):
// writeModem (RF → network), writeNetwork (network → RF), insertSilence, writeEndNet. As MMDVMHost with
// Duplex=0: MS-sourced sync, all traffic on TS2, host→modem control byte 0.
// Not ported: CSBK/data calls, talker alias and GPS forwarding, AMBE FEC regeneration, BER/RSSI, duplex.

import Foundation

public enum DMRBridgeEvent: Sendable {
    /// Call started (src → dst) from the radio or the network; nil = call ended.
    case call(src: UInt32, dst: UInt32, group: Bool, fromRadio: Bool)
    case callEnd(fromRadio: Bool, frames: Int, lost: Int)
    case log(String)
}

final class DMRBridge {
    var colorCode: UInt8
    /// Frames to the modem: 33-byte bursts (the gateway wraps them as MMDVM DMR_DATA2 with control byte 0).
    var toModem: (([UInt8]) -> Void)?
    var toNetwork: ((DMRPacket) -> Void)?
    var onEvent: ((DMRBridgeEvent) -> Void)?

    private let jitterSlots = 6        // MMDVMHost default Jitter=360 ms → 6 idle bursts before a network call
    private let headersSimplex = 8     // NO_HEADERS_SIMPLEX

    // RF → network
    private enum RFState { case listening, lateEntry, audio }
    private var rfState: RFState = .listening
    private var rfLC: DMRLC?
    private var rfEmbedded = EmbeddedLC()
    private var rfSeq: UInt8 = 0
    private var rfStream: UInt32 = 0
    private var rfLastN: UInt8 = 0
    private var rfFrames = 0

    // Network → RF
    private var netActive = false
    private var netLC: DMRLC?
    private var netEmbedded = EmbeddedLC()
    private var netN: UInt8 = 0
    private var netFrames = 0
    private var netLost = 0
    private var lastFrame: [UInt8]?
    private var netStream: UInt32 = 0
    private(set) var lastNetPacket = Date.distantPast

    init(colorCode: UInt8) {
        self.colorCode = colorCode
    }

    var isNetActive: Bool { netActive }
    var isRFActive: Bool { rfState == .audio }

    // MARK: - RF → network

    /// A DMR_DATA2 payload from the modem: control byte + 33-byte burst.
    func fromModem(control: UInt8, burst inBurst: [UInt8]) {
        guard inBurst.count >= 33 else { return }
        var b = Array(inBurst.prefix(33))
        let dataSync = control & DMR.syncData != 0
        let audioSync = control & DMR.syncAudio != 0

        if dataSync {
            let dt = control & 0x0F
            switch DMR.DataType(rawValue: dt) {
            case .voiceLCHeader:
                if rfState == .audio { return }
                guard let lc = FullLC.decode(b, type: .voiceLCHeader) else {
                    onEvent?(.log("DMR RF: voice header failed its checksum"))
                    return
                }
                startRF(lc)
                FullLC.encode(lc, into: &b, type: .voiceLCHeader)
                SlotType(colorCode: colorCode, dataType: dt).write(into: &b)
                DMR.addDataSync(&b, bsSourced: false)
                sendRF(b, dataType: dt)
            case .terminatorWithLC:
                guard rfState == .audio, let lc = rfLC else { return }
                FullLC.encode(lc, into: &b, type: .terminatorWithLC)
                SlotType(colorCode: colorCode, dataType: dt).write(into: &b)
                DMR.addDataSync(&b, bsSourced: false)
                sendRF(b, dataType: dt)
                endRF()
            case .voicePIHeader:
                break  // privacy header: MMDVMHost drops it unless "protect" is set
            default:
                onEvent?(.log(String(format: "DMR RF: data type 0x%X not bridged", dt)))
            }
        } else if audioSync {
            if rfState == .audio {
                rfLastN = 0
                DMR.addAudioSync(&b, bsSourced: false)
                rfFrames += 1
                sendRF(b, dataType: DMR.dtVoiceSync, n: 0)
            } else if rfState == .listening {
                rfEmbedded.reset()
                rfState = .lateEntry
            }
        } else {
            let n = control & 0x0F
            if rfState == .audio {
                guard n <= 5, n != rfLastN, n == rfLastN + 1 else { return }
                rfLastN = n
                rfFrames += 1
                let lcss = rfEmbedded.write(into: &b, n: Int(n))
                EMB(colorCode: colorCode, lcss: lcss).write(into: &b)
                sendRF(b, dataType: DMR.dtVoice, n: n)
            } else if rfState == .lateEntry {
                let emb = EMB(burst: b)
                guard emb.colorCode == colorCode else { return }
                var e = rfEmbedded
                _ = e.add(b, lcss: emb.lcss)
                rfEmbedded = e
                guard let lc = rfEmbedded.lc, n <= 5 else { return }
                // Late entry: synthesise the header the network missed, then carry on with this frame.
                startRF(lc)
                var hdr = [UInt8](repeating: 0, count: 33)
                DMR.addDataSync(&hdr, bsSourced: false)
                FullLC.encode(lc, into: &hdr, type: .voiceLCHeader)
                SlotType(colorCode: colorCode, dataType: DMR.DataType.voiceLCHeader.rawValue).write(into: &hdr)
                sendRF(hdr, dataType: DMR.DataType.voiceLCHeader.rawValue)
                rfLastN = n
                rfFrames += 1
                let lcss = rfEmbedded.write(into: &b, n: Int(n))
                EMB(colorCode: colorCode, lcss: lcss).write(into: &b)
                sendRF(b, dataType: DMR.dtVoice, n: n)
            }
        }
    }

    /// DMR_LOST2 from the modem.
    func modemLost() {
        if rfState == .audio, let lc = rfLC {
            var b = [UInt8](repeating: 0, count: 33)
            DMR.addDataSync(&b, bsSourced: false)
            FullLC.encode(lc, into: &b, type: .terminatorWithLC)
            SlotType(colorCode: colorCode, dataType: DMR.DataType.terminatorWithLC.rawValue).write(into: &b)
            sendRF(b, dataType: DMR.DataType.terminatorWithLC.rawValue)
            endRF()
        } else {
            rfState = .listening
        }
    }

    private func startRF(_ lc: DMRLC) {
        rfLC = lc
        rfEmbedded = EmbeddedLC(lc: lc)
        rfSeq = 0
        rfFrames = 0
        rfLastN = 0
        rfStream = UInt32.random(in: 1...0xFFFF_FFFE)
        rfState = .audio
        onEvent?(.call(src: lc.srcId, dst: lc.dstId, group: lc.isGroup, fromRadio: true))
    }

    private func endRF() {
        rfState = .listening
        onEvent?(.callEnd(fromRadio: true, frames: rfFrames, lost: 0))
        rfLC = nil
    }

    private func sendRF(_ burst: [UInt8], dataType: UInt8, n: UInt8 = 0) {
        // MMDVMHost drops RF traffic while a network call is playing (writeNetworkRF checks m_netState).
        guard !netActive, let lc = rfLC else { return }
        var p = DMRPacket(srcId: lc.srcId, dstId: lc.dstId, group: lc.isGroup, dataType: dataType, n: n, burst: burst)
        p.seq = rfSeq
        p.streamId = rfStream
        rfSeq &+= 1
        toNetwork?(p)
    }

    // MARK: - Network → RF

    func fromNetwork(_ p: DMRPacket) {
        guard p.slot == 2 else { return }  // simplex: TS2 only (MMDVMHost drops TS1 when not duplex)
        guard rfState != .audio || netActive else { return }
        lastNetPacket = Date()
        var b = p.burst

        switch p.dataType {
        case DMR.DataType.voiceLCHeader.rawValue:
            if netActive { return }
            let lc = FullLC.decode(b, type: .voiceLCHeader) ?? DMRLC(group: p.group, srcId: p.srcId, dstId: p.dstId)
            startNet(lc, stream: p.streamId)
            FullLC.encode(lc, into: &b, type: .voiceLCHeader)
            SlotType(colorCode: colorCode, dataType: p.dataType).write(into: &b)
            DMR.addDataSync(&b, bsSourced: false)
            for _ in 0..<jitterSlots { toModem?(DMR.idle(colorCode: colorCode)) }
            for _ in 0..<headersSimplex { toModem?(b) }

        case DMR.DataType.terminatorWithLC.rawValue:
            guard netActive else { return }
            endNet(writeTerminators: true)

        case DMR.dtVoiceSync:
            if !netActive {
                let lc = DMRLC(group: p.group, srcId: p.srcId, dstId: p.dstId)
                startNet(lc, stream: p.streamId)
                var hdr = [UInt8](repeating: 0, count: 33)
                DMR.addDataSync(&hdr, bsSourced: false)
                FullLC.encode(lc, into: &hdr, type: .voiceLCHeader)
                SlotType(colorCode: colorCode, dataType: DMR.DataType.voiceLCHeader.rawValue).write(into: &hdr)
                for _ in 0..<jitterSlots { toModem?(DMR.idle(colorCode: colorCode)) }
                for _ in 0..<headersSimplex { toModem?(hdr) }
            }
            DMR.addAudioSync(&b, bsSourced: false)
            queueVoice(b, n: 0)

        case DMR.dtVoice:
            guard netActive else { return }
            let lcss = netEmbedded.write(into: &b, n: Int(p.n))
            EMB(colorCode: colorCode, lcss: lcss).write(into: &b)
            queueVoice(b, n: p.n)

        default:
            break  // CSBK / data: not bridged
        }
    }

    private func queueVoice(_ b: [UInt8], n: UInt8) {
        if netFrames == 0 {
            lastFrame = b
            netN = 5
            netLost = 0
        }
        if insertSilence(b, seqNo: n) { toModem?(b) }
        netFrames += 1
        netN = n
    }

    /// CDMRSlot::insertSilence(data, seqNo): fill a gap in the 6-frame voice cycle.
    private func insertSilence(_ data: [UInt8], seqNo: UInt8) -> Bool {
        if seqNo == netN { return false }
        let seq = (netN + 1) % 6
        if seq == seqNo {
            lastFrame = data
            return true
        }
        let count = (Int(seqNo) - Int(seq) + 6) % 6
        insertSilence(count: count)
        lastFrame = data
        return true
    }

    private func insertSilence(count: Int) {
        var data: [UInt8]
        if let lf = lastFrame {
            // Repeat the last AMBE block of the previous frame (MMDVMHost's copy pattern).
            data = lf
            for i in 0..<9 { data[i] = lf[24 + i] }
            for i in 0..<9 { data[24 + i] = data[i] }
            for i in 0..<5 { data[9 + i] = data[i] }
            for i in 0..<5 { data[19 + i] = data[4 + i] }
        } else {
            data = DMR.silenceBurst
        }
        var n = (netN + 1) % 6
        for i in 0..<count {
            if i > 0 {
                data = DMR.silenceBurst
                lastFrame = nil
            }
            if n == 0 {
                DMR.addAudioSync(&data, bsSourced: false)
            } else {
                let lcss = netEmbedded.write(into: &data, n: Int(n))
                EMB(colorCode: colorCode, lcss: lcss).write(into: &data)
            }
            toModem?(data)
            netN = n
            netFrames += 1
            netLost += 1
            n = (n + 1) % 6
        }
    }

    private func startNet(_ lc: DMRLC, stream: UInt32) {
        netLC = lc
        netEmbedded = EmbeddedLC(lc: lc)
        netActive = true
        netFrames = 0
        netLost = 0
        netN = 0
        lastFrame = nil
        netStream = stream
        onEvent?(.call(src: lc.srcId, dst: lc.dstId, group: lc.isGroup, fromRadio: false))
    }

    /// CDMRSlot::writeEndNet: three terminators to the modem (simplex), then idle.
    func endNet(writeTerminators: Bool) {
        guard netActive else { return }
        if writeTerminators, let lc = netLC {
            var t = [UInt8](repeating: 0, count: 33)
            DMR.addDataSync(&t, bsSourced: false)
            FullLC.encode(lc, into: &t, type: .terminatorWithLC)
            SlotType(colorCode: colorCode, dataType: DMR.DataType.terminatorWithLC.rawValue).write(into: &t)
            for _ in 0..<3 { toModem?(t) }
        }
        netActive = false
        onEvent?(.callEnd(fromRadio: false, frames: netFrames, lost: netLost))
        netLC = nil
        lastFrame = nil
    }

    /// Call from a periodic timer: the 1.5 s network watchdog (CDMRSlot m_networkWatchdog).
    func clock() {
        if netActive, Date().timeIntervalSince(lastNetPacket) > 1.5 {
            onEvent?(.log("DMR network stream timed out"))
            endNet(writeTerminators: true)
        }
    }

    func reset() {
        if netActive { endNet(writeTerminators: false) }
        rfState = .listening
        rfLC = nil
    }
}

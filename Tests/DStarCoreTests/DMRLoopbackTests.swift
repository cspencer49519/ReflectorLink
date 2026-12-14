import CryptoKit
import Darwin
import Foundation
import Testing
@testable import DStarCore

/// An MMDVM_HS-style modem with DMR (v1, simplex): answers version/status/config/mode, records DMR_DATA2 frames.
final class FakeDMRModem: RadioTransport, @unchecked Sendable {
    var displayName: String { "fake-dmr" }
    var isBluetooth: Bool { false }
    var onData: (([UInt8]) -> Void)?
    var onState: ((TransportState) -> Void)?
    private let lock = NSLock()
    private(set) var dmrOut: [[UInt8]] = []   // bursts written by the host
    private(set) var commands: [[UInt8]] = []

    func open() { onState?(.connected) }
    func close() { onState?(.idle) }

    func write(_ b: [UInt8]) {
        guard b.count >= 3, b[0] == 0xE0 else { return }
        lock.withLock {
            commands.append(b)
            if b[2] == 0x1A { dmrOut.append(Array(b[4...])) }
        }
        switch b[2] {
        case 0x00: reply(MMDVM.frame(0x00, [1] + Array("MMDVM_HS test".utf8)))
        case 0x01: reply([0xE0, 13, 0x01, 0x02, 0x02, 0x00, 0, 10, 40, 0, 0, 0, 0])  // dmrSpace2 = 40
        case 0x02, 0x03, 0x04: reply([0xE0, 4, 0x70, b[2]])
        default: break
        }
    }

    private func reply(_ b: [UInt8]) {
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(1)) { self.onData?(b) }
    }

    func send(control: UInt8, burst: [UInt8]) { onData?(MMDVM.frame(0x1A, [control] + burst)) }

    var snapshot: (out: [[UInt8]], cmds: [[UInt8]]) { lock.withLock { (dmrOut, commands) } }
}

/// A BrandMeister master on 127.0.0.1.
final class FakeMaster: @unchecked Sendable {
    let fd: Int32
    let port: UInt16
    let password: String
    private let lock = NSLock()
    private var peer = sockaddr_in()
    private var peerLen = socklen_t(0)
    private var running = true
    private(set) var log: [String] = []
    private(set) var dmrd: [DMRPacket] = []
    private(set) var configLength = 0
    private let salt: [UInt8] = [0xDE, 0xAD, 0xBE, 0xEF]

    init?(port: UInt16, password: String) {
        self.port = port
        self.password = password
        fd = socket(AF_INET, SOCK_DGRAM, 0)
        var a = sockaddr_in()
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = port.bigEndian
        a.sin_addr.s_addr = inet_addr("127.0.0.1")
        let r = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard r == 0 else { close(fd); return nil }
        var tv = timeval(tv_sec: 0, tv_usec: 100_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        Thread { self.loop() }.start()
    }

    private func loop() {
        var buf = [UInt8](repeating: 0, count: 2048)
        while lock.withLock({ running }) {
            var from = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &from) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buf, buf.count, 0, $0, &len) } }
            guard n > 0 else { continue }
            let p = Array(buf[0..<n])
            lock.withLock { peer = from; peerLen = len }
            let tag = String(decoding: p.prefix(7), as: UTF8.self)
            let id = Array(p.count >= 8 ? p[4..<8] : [])
            if tag.hasPrefix("RPTL") {
                note("RPTL"); send(Array("RPTACK".utf8) + salt)
            } else if tag.hasPrefix("RPTK") {
                let want = Array(SHA256.hash(data: Data(salt + Array(password.utf8))))
                if Array(p[8..<40]) == want { note("RPTK ok"); send(Array("RPTACK".utf8) + id) } else { note("RPTK bad"); send(Array("MSTNAK".utf8) + id) }
            } else if tag.hasPrefix("RPTC") && !tag.hasPrefix("RPTCL") {
                lock.withLock { configLength = n - 8 }
                note("RPTC"); send(Array("RPTACK".utf8) + id)
            } else if tag.hasPrefix("RPTPING") {
                send(Array("MSTPONG".utf8) + Array(p[7..<11]))
            } else if tag.hasPrefix("RPTCL") {
                note("RPTCL")
            } else if tag.hasPrefix("DMRD"), let d = DMRPacket(p) {
                lock.withLock { dmrd.append(d) }
            }
        }
    }

    private func note(_ s: String) { lock.withLock { log.append(s) } }

    func send(_ b: [UInt8]) {
        var p = lock.withLock { peer }
        let l = lock.withLock { peerLen }
        _ = withUnsafePointer(to: &p) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(fd, b, b.count, 0, $0, l) } }
    }

    var snapshot: (log: [String], dmrd: [DMRPacket], config: Int) { lock.withLock { (log, dmrd, configLength) } }

    func stop() {
        lock.withLock { running = false }
        close(fd)
    }
}

/// Builds standards-shaped bursts with the (oracle-verified) encoders.
enum Bursts {
    static func header(_ lc: DMRLC, cc: UInt8, type: DMR.DataType = .voiceLCHeader) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 33)
        DMR.addDataSync(&b, bsSourced: false)
        FullLC.encode(lc, into: &b, type: type)
        SlotType(colorCode: cc, dataType: type.rawValue).write(into: &b)
        return b
    }

    static func voice(_ lc: DMRLC, cc: UInt8, n: Int) -> [UInt8] {
        var b = DMR.silenceBurst
        if n == 0 {
            DMR.addAudioSync(&b, bsSourced: false)
        } else {
            let lcss = EmbeddedLC(lc: lc).write(into: &b, n: n)
            EMB(colorCode: cc, lcss: lcss).write(into: &b)
        }
        return b
    }
}

@Suite(.serialized) struct DMRLoopbackTests {
    private func wait(_ s: Double = 5, until c: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(s)
        while Date() < end {
            if c() { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return c()
    }

    @Test func brandMeisterBothDirections() async throws {
        let port: UInt16 = 62_099
        guard let master = FakeMaster(port: port, password: "s3cret") else { Issue.record("port busy"); return }
        defer { master.stop() }

        var s = GatewaySettings()
        s.callsign = "N0CALL"
        s.mode = .dmr
        s.dmr.host = "127.0.0.1"
        s.dmr.port = port
        s.dmr.dmrId = 3_100_001
        s.dmr.essid = 1
        s.dmr.callsign = "N0CALL"
        s.dmr.colorCode = 1
        s.dmr.masterName = "Test"
        let gw = Gateway(settings: s, hosts: HostList(cacheURL: nil), announcerData: nil)
        let events = DMREvents()
        gw.onEvent = { events.add($0) }

        let modem = FakeDMRModem()
        gw.attachRadio(modem)
        // Handshake: SET_CONFIG with DMR enabled, simplex, cc 1; then SET_MODE DMR.
        #expect(await wait { modem.snapshot.cmds.contains { $0[2] == 0x03 } })
        let cfg = try #require(modem.snapshot.cmds.first { $0[2] == 0x02 })
        #expect(cfg.count == 26)
        #expect(cfg[3] == 0x80)
        #expect(cfg[4] == 0x02)
        #expect(cfg[9] == 1)
        #expect(modem.snapshot.cmds.first { $0[2] == 0x03 }?[3] == 2)

        gw.setDMRPassword("s3cret")
        gw.connectDMR()
        #expect(await wait { events.linked })
        #expect(master.snapshot.log.prefix(3) == ["RPTL", "RPTK ok", "RPTC"])
        #expect(master.snapshot.config == 294)

        // Network → radio: header, A, B, C, (D lost), E, F, A, terminator.
        let netLC = DMRLC(group: true, srcId: 2_041_234, dstId: 91)
        func pkt(_ dt: UInt8, n: UInt8 = 0, _ burst: [UInt8], seq: UInt8) -> [UInt8] {
            var p = DMRPacket(srcId: netLC.srcId, dstId: netLC.dstId, group: true, dataType: dt, n: n, burst: burst)
            p.seq = seq
            p.streamId = 0x1234_5678
            return p.bytes(repeaterId: 2_041_234)
        }
        var seq: UInt8 = 0
        master.send(pkt(DMR.DataType.voiceLCHeader.rawValue, Bursts.header(netLC, cc: 7), seq: seq)); seq += 1
        for n in [0, 1, 2, 4, 5, 0] {
            master.send(pkt(n == 0 ? DMR.dtVoiceSync : DMR.dtVoice, n: UInt8(n), Bursts.voice(netLC, cc: 7, n: n), seq: seq)); seq += 1
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        master.send(pkt(DMR.DataType.terminatorWithLC.rawValue, Bursts.header(netLC, cc: 7, type: .terminatorWithLC), seq: seq))
        let expectedOut = 24  // idle×6, header×8, A B C [D filled] E F A, terminator×3
        #expect(await wait { modem.snapshot.out.count >= expectedOut })
        let out = modem.snapshot.out
        #expect(out.count == expectedOut)
        #expect(out.allSatisfy { $0.count == 33 })
        for b in out[0..<6] { #expect(SlotType(burst: b).dataType == DMR.DataType.idle.rawValue) }
        for b in out[6..<14] {
            #expect(SlotType(burst: b).colorCode == 1)  // re-coloured to our colour code
            #expect(FullLC.decode(b, type: .voiceLCHeader) == netLC)
        }
        let voice = Array(out[14..<21])
        #expect(voice[3] != voice[2])           // the gap was filled, not duplicated
        let embD = EMB(burst: voice[3])
        #expect(embD.colorCode == 1)
        #expect(embD.lcss == 3)  // D carries LC fragment 3
        var emb = EmbeddedLC()
        var got = false
        for b in voice[1...4] { if emb.add(b, lcss: EMB(burst: b).lcss) { got = true } }
        #expect(got)
        #expect(emb.lc == netLC)
        for b in out[21...] { #expect(FullLC.decode(b, type: .terminatorWithLC) == netLC) }
        #expect(events.calls.contains { $0.src == 2_041_234 && $0.dst == 91 && !$0.fromRadio })

        // Radio → network: header, A–F, A, terminator.
        let rfLC = DMRLC(group: true, srcId: 3_100_001, dstId: 3100)
        modem.send(control: 0x40 | 0x01, burst: Bursts.header(rfLC, cc: 1))
        for (i, n) in [0, 1, 2, 3, 4, 5, 0].enumerated() {
            modem.send(control: n == 0 ? 0x20 : UInt8(n), burst: Bursts.voice(rfLC, cc: 1, n: n))
            _ = i
        }
        modem.send(control: 0x40 | 0x02, burst: Bursts.header(rfLC, cc: 1, type: .terminatorWithLC))
        #expect(await wait { master.snapshot.dmrd.count >= 9 })
        let up = master.snapshot.dmrd
        #expect(up.count == 9)
        for p in up {
            #expect(p.srcId == 3_100_001)
            #expect(p.dstId == 3100)
            #expect(p.group)
            #expect(p.slot == 2)
        }
        let seqs: [UInt8] = up.map { $0.seq }
        #expect(seqs == [0, 1, 2, 3, 4, 5, 6, 7, 8])
        #expect(Set(up.map(\.streamId)).count == 1)
        #expect(up.first?.dataType == DMR.DataType.voiceLCHeader.rawValue)
        #expect(up.last?.dataType == DMR.DataType.terminatorWithLC.rawValue)
        #expect(up[1].dataType == DMR.dtVoiceSync)
        #expect(up[2].dataType == DMR.dtVoice)
        #expect(up[2].n == 1)
        #expect(FullLC.decode(up[0].burst, type: .voiceLCHeader) == rfLC)
        #expect(events.calls.contains { $0.src == 3_100_001 && $0.fromRadio })

        gw.disconnectDMR()
        #expect(await wait { master.snapshot.log.contains("RPTCL") })
        gw.detachRadio()
    }

    @Test func wrongPasswordIsReported() async throws {
        let port: UInt16 = 62_098
        guard let master = FakeMaster(port: port, password: "right") else { Issue.record("port busy"); return }
        defer { master.stop() }
        var s = GatewaySettings()
        s.mode = .dmr
        s.dmr.host = "127.0.0.1"; s.dmr.port = port; s.dmr.dmrId = 3_100_001; s.dmr.callsign = "N0CALL"
        let gw = Gateway(settings: s, hosts: HostList(cacheURL: nil), announcerData: nil)
        let events = DMREvents()
        gw.onEvent = { events.add($0) }
        gw.setDMRPassword("wrong")
        gw.connectDMR()
        #expect(await wait { events.refused })
    }
}

final class DMREvents: @unchecked Sendable {
    struct Call { var src: UInt32; var dst: UInt32; var fromRadio: Bool }
    private let lock = NSLock()
    private var all: [GatewayEvent] = []
    func add(_ e: GatewayEvent) { lock.withLock { all.append(e) } }
    var linked: Bool { lock.withLock { all.contains { if case .dmrLink(.linked, _) = $0 { return true }; return false } } }
    var refused: Bool { lock.withLock { all.contains { if case .dmrLink(.refused, _) = $0 { return true }; return false } } }
    var calls: [Call] {
        lock.withLock { all.compactMap { if case .dmrCall(let s, let d, _, let r) = $0 { return Call(src: s, dst: d, fromRadio: r) }; return nil } }
    }
}

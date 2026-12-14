import Foundation
import Testing
@testable import DStarCore

/// A BrandMeister Open DMR Terminal server on 127.0.0.1: challenge → SHA-256 check → keep-alive, subscriptions,
/// and a record of everything received.
final class FakeRewindServer: @unchecked Sendable {
    let sock: PortableSocket
    let password: String
    private let lock = NSLock()
    private var peer: SocketAddress?
    private var running = true
    private var counter: UInt32 = 0
    private(set) var received: [(type: UInt16, flags: UInt16, seq: UInt32, data: [UInt8])] = []
    private(set) var authenticated = false
    private let salt: [UInt8] = [0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88]

    init?(port: UInt16, password: String) {
        self.password = password
        guard let s = PortableSocket(), s.bind(PortableSocket.loopback(port: port)) else { return nil }
        sock = s
        Thread { self.loop() }.start()
    }

    private func loop() {
        while lock.withLock({ running }) {
            guard case .data(let p, let from) = sock.receive(timeoutMs: 100) else { continue }
            guard p.count >= 18, Array(p[0..<8]) == Array("REWIND01".utf8) else { continue }
            let type = UInt16(p[8]) | UInt16(p[9]) << 8
            let flags = UInt16(p[10]) | UInt16(p[11]) << 8
            let seq = UInt32(p[12]) | UInt32(p[13]) << 8 | UInt32(p[14]) << 16 | UInt32(p[15]) << 24
            let len = Int(UInt16(p[16]) | UInt16(p[17]) << 8)
            let data = Array(p[18..<(18 + len)])
            lock.withLock { received.append((type, flags, seq, data)); peer = from }
            switch type {
            case 0x0000:
                if lock.withLock({ authenticated }) { send(0x0000) } else { send(0x0002, salt) }
            case 0x0003:
                if data == SHA256.hash(salt + Array(password.utf8)) {
                    lock.withLock { authenticated = true }
                    send(0x0000)
                }
            case 0x0901:
                send(0x0901)
            default:
                break
            }
        }
    }

    func send(_ type: UInt16, _ data: [UInt8] = [], realTime: Bool = false) {
        guard let to = lock.withLock({ peer }) else { return }
        let seq = lock.withLock { () -> UInt32 in counter += 1; return counter }
        var b: [UInt8] = Array("REWIND01".utf8)
        b += OpenTerminalClient.le16(type)
        b += OpenTerminalClient.le16(realTime ? 1 : 0)
        b += OpenTerminalClient.le32(seq)
        b += OpenTerminalClient.le16(UInt16(data.count))
        b += data
        sock.send(b, to: to)
    }

    var snapshot: [(type: UInt16, flags: UInt16, seq: UInt32, data: [UInt8])] { lock.withLock { received } }

    func stop() {
        lock.withLock { running = false }
        sock.close()
    }
}

@Suite(.serialized) struct OpenTerminalTests {
    private func wait(_ s: Double = 5, until c: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(s)
        while Date() < end {
            if c() { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return c()
    }

    @Test func audioFrameBurstRoundTrip() {
        let audio = (0..<27).map { UInt8($0 * 9 + 1) }
        let burst = OpenTerminalClient.burst(fromAudio: audio)
        #expect(burst.count == 33)
        #expect(OpenTerminalClient.audio(fromBurst: burst) == audio)
        // The 48 sync/EMB bits in the middle are left to the bridge.
        #expect(burst[13] & 0x0F == 0 && burst[19] & 0xF0 == 0 && burst[14..<19].allSatisfy { $0 == 0 })
    }

    @Test func headerLCHasValidParity() {
        let lc = DMRLC(group: true, srcId: 3_166_650, dstId: 91)
        var b = OpenTerminalClient.headerLC(lc)
        #expect(b.count == 12)
        b[9] ^= 0x96; b[10] ^= 0x96; b[11] ^= 0x96
        #expect(RS129.check(b))
        #expect(DMRLC(bytes: b) == lc)
    }

    @Test func loginSubscribeAndCallsBothWays() async throws {
        let port: UInt16 = 54_096
        guard let server = FakeRewindServer(port: port, password: "s3cret") else { Issue.record("port busy"); return }
        defer { server.stop() }

        var s = GatewaySettings()
        s.callsign = "N0CALL"
        s.mode = .dmr
        s.dmr.host = "127.0.0.1"
        s.dmr.openTerminalPort = port
        s.dmr.dmrId = 3_100_001
        s.dmr.essid = 3           // ignored: the terminal logs in with the plain DMR ID
        s.dmr.talkgroup = 91
        s.dmr.masterName = "Test"
        let gw = Gateway(settings: s, hosts: HostList(cacheURL: nil), announcerData: nil)
        let events = DMREvents()
        gw.onEvent = { events.add($0) }
        let modem = FakeDMRModem()
        gw.attachRadio(modem)
        #expect(await wait { modem.snapshot.cmds.contains { $0[2] == 0x03 } })

        gw.setDMRPassword("s3cret")
        gw.connectDMR()
        #expect(await wait { events.linked })
        // Keep-alive: DMR ID (LE), service 0x21, client name.
        let ka = try #require(server.snapshot.first { $0.type == 0x0000 })
        #expect(Array(ka.data[0..<4]) == OpenTerminalClient.le32(3_100_001))
        #expect(OpenTerminalClient.le32(0x0102_0304) == [4, 3, 2, 1])
        #expect(ka.data[4] == 0x21)
        #expect(String(decoding: ka.data[5...], as: UTF8.self).hasPrefix("ReflectorLink"))
        #expect(await wait { server.snapshot.contains { $0.type == 0x0901 } })
        let sub = try #require(server.snapshot.first { $0.type == 0x0901 })
        #expect(sub.data == [7, 0, 0, 0, 91, 0, 0, 0])

        // Radio → network on TG 3100: a new subscription, header ×3, 7 audio frames, terminator.
        let rfLC = DMRLC(group: true, srcId: 3_100_001, dstId: 3100)
        modem.send(control: 0x40 | 0x01, burst: Bursts.header(rfLC, cc: 1))
        var sentAudio: [[UInt8]] = []
        for n in [0, 1, 2, 3, 4, 5, 0] {
            let b = Bursts.voice(rfLC, cc: 1, n: n)
            sentAudio.append(OpenTerminalClient.audio(fromBurst: b))
            modem.send(control: n == 0 ? 0x20 : UInt8(n), burst: b)
        }
        modem.send(control: 0x40 | 0x02, burst: Bursts.header(rfLC, cc: 1, type: .terminatorWithLC))
        #expect(await wait { server.snapshot.contains { $0.type == 0x0912 } })
        let rx = server.snapshot
        #expect(rx.contains { $0.type == 0x0902 })  // old subscription cancelled
        #expect(rx.contains { $0.type == 0x0901 && $0.data == [7, 0, 0, 0, 0x1C, 0x0C, 0, 0] })
        let headers = rx.filter { $0.type == 0x0911 }
        #expect(headers.count == 3)
        #expect(headers.allSatisfy { $0.flags == 1 && DMRLC(bytes: Array($0.data[0..<9])) == rfLC })
        let audio = rx.filter { $0.type == 0x0920 }
        #expect(audio.map(\.data) == sentAudio)
        let realTime = rx.filter { $0.flags == 1 }.map(\.seq)
        #expect(realTime == Array(0..<UInt32(realTime.count)))  // own counter, from 0
        #expect(events.calls.contains { $0.src == 3_100_001 && $0.dst == 3100 && $0.fromRadio })

        // Network → radio: header ×2 (the repeat is ignored), 7 frames, terminator.
        let netLC = DMRLC(group: true, srcId: 2_041_234, dstId: 91)
        let before = modem.snapshot.out.count
        let header = OpenTerminalClient.headerLC(netLC)
        server.send(0x0911, header, realTime: true)
        server.send(0x0911, header, realTime: true)
        for n in [0, 1, 2, 3, 4, 5, 0] {
            server.send(0x0920, OpenTerminalClient.audio(fromBurst: Bursts.voice(netLC, cc: 1, n: n)), realTime: true)
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        server.send(0x0912, realTime: true)
        // idle ×6, header ×8, 7 voice, terminator ×3
        #expect(await wait { modem.snapshot.out.count - before >= 24 })
        let out = Array(modem.snapshot.out[before...])
        #expect(out.count == 24)
        for b in out[6..<14] { #expect(FullLC.decode(b, type: .voiceLCHeader) == netLC) }
        var emb = EmbeddedLC()
        var got = false
        for b in out[15...18] { if emb.add(b, lcss: EMB(burst: b).lcss) { got = true } }
        #expect(got)
        #expect(emb.lc == netLC)
        for (i, b) in out[14..<21].enumerated() {
            #expect(OpenTerminalClient.audio(fromBurst: b) == OpenTerminalClient.audio(fromBurst: Bursts.voice(netLC, cc: 1, n: [0, 1, 2, 3, 4, 5, 0][i])))
        }
        for b in out[21...] { #expect(FullLC.decode(b, type: .terminatorWithLC) == netLC) }
        #expect(events.calls.contains { $0.src == 2_041_234 && $0.dst == 91 && !$0.fromRadio })

        gw.disconnectDMR()
        #expect(await wait { server.snapshot.contains { $0.type == 0x0001 } })
        gw.detachRadio()
    }

    @Test func wrongPasswordIsRefused() async throws {
        let port: UInt16 = 54_097
        guard let server = FakeRewindServer(port: port, password: "right") else { Issue.record("port busy"); return }
        defer { server.stop() }
        var s = GatewaySettings()
        s.mode = .dmr
        s.dmr.host = "127.0.0.1"; s.dmr.openTerminalPort = port; s.dmr.dmrId = 3_100_001
        let gw = Gateway(settings: s, hosts: HostList(cacheURL: nil), announcerData: nil)
        let events = DMREvents()
        gw.onEvent = { events.add($0) }
        gw.setDMRPassword("wrong")
        gw.connectDMR()
        // The server answers each keep-alive (every 5 s) with a new challenge; the fourth one gives up.
        #expect(await wait(25) { events.refused })
    }

    @Test func savedSettingsWithoutNewFieldsStillDecode() throws {
        let old = #"{"masterName":"BM 3102","host":"74.91.114.19","port":62031,"dmrId":3166650,"essid":3,"callsign":"N0CALL","colorCode":1,"rxFrequency":430000000,"txFrequency":430000000,"latitude":0,"longitude":0,"location":"","description":"x","url":"","options":""}"#
        let c = try JSONDecoder().decode(DMRNetworkConfig.self, from: Data(old.utf8))
        #expect(c.masterName == "BM 3102" && c.dmrId == 3_166_650 && c.essid == 3)
        #expect(c.openTerminal && c.openTerminalPort == 54006 && c.talkgroup == 0)
        #expect(c.loginId == 3_166_650)
    }
}

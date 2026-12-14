import Foundation
import Testing
@testable import DStarCore

/// A radio that answers like OpenD74's dmr/arm/mmdvm.c in terminal mode.
final class FakeOpenD74: RadioTransport, @unchecked Sendable {
    var displayName: String { "fake" }
    var isBluetooth: Bool { false }
    var onData: (([UInt8]) -> Void)?
    var onState: ((TransportState) -> Void)?
    private let lock = NSLock()
    private var parser = MMDVM.Parser()
    private(set) var received: [MMDVM.Message] = []
    private(set) var commands: [UInt8] = []

    func open() { onState?(.connected) }
    func close() { onState?(.idle) }

    func write(_ bytes: [UInt8]) {
        lock.lock()
        // Requests from the host have a command byte at [2]; record it and answer.
        if bytes.count >= 3, bytes[0] == 0xE0 { commands.append(bytes[2]) }
        let msgs = parser.feed(bytes)
        received += msgs
        lock.unlock()
        guard bytes.count >= 3 else { return }
        switch bytes[2] {
        case 0x00: reply(MMDVM.frame(0x00, [1] + Array("OpenD74 TH-D74 MMDVM D-Star terminal".utf8)))
        case 0x01: reply([0xE0, 10, 0x01, 0x01, 0x01, 0x00, 0x7F, 0, 0, 0])
        case 0x02, 0x03, 0x04: reply([0xE0, 4, 0x70, bytes[2]])
        default: break
        }
    }

    private func reply(_ b: [UInt8]) {
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(2)) { self.onData?(b) }
    }

    func key(_ frames: [[UInt8]]) { for f in frames { onData?(f) } }

    var snapshot: (msgs: [MMDVM.Message], cmds: [UInt8]) { lock.withLock { (received, commands) } }
}

/// Minimal DCS reflector on 127.0.0.1:30051.
final class FakeDCSReflector: @unchecked Sendable {
    let sock: PortableSocket
    private var peer: SocketAddress?
    private let lock = NSLock()
    private(set) var packets: [[UInt8]] = []
    private var running = true

    init?() {
        guard let s = PortableSocket(), s.bind(PortableSocket.loopback(port: 30051)) else { return nil }
        sock = s
        Thread { self.loop() }.start()
    }

    private func loop() {
        while lock.withLock({ running }) {
            guard case .data(let p, let from) = sock.receive(timeoutMs: 100) else { continue }
            lock.withLock { packets.append(p); peer = from }
            if p.count == 519 {  // login → ACK
                send(Array(p[0..<10]) + Array("ACK".utf8) + [0])
            }
        }
    }

    func send(_ b: [UInt8]) {
        guard let p = lock.withLock({ peer }) else { return }
        sock.send(b, to: p)
    }

    func voice(session: UInt16, seq: UInt8, end: Bool = false) -> [UInt8] {
        var f = [UInt8](repeating: 0, count: 100)
        f[0...3] = [0x30, 0x30, 0x30, 0x31]
        let calls = Array("XLX007 BXLX007 GCQCQCQ  K1ABC   D75 ".utf8)
        for (i, c) in calls.enumerated() { f[7 + i] = c }
        f[43] = UInt8(session & 0xFF); f[44] = UInt8(session >> 8)
        f[45] = end ? (seq | 0x40) : seq
        let v = seq == 0 ? DStarConst.nullFrameSync : DStarConst.nullFrame
        for i in 0..<12 { f[46 + i] = v[i] }
        return f
    }

    var received: [[UInt8]] { lock.withLock { packets } }

    func stop() {
        lock.withLock { running = false }
        sock.close()
    }
}

@Suite(.serialized) struct GatewayLoopbackTests {
    private func wait(_ seconds: Double = 5, until cond: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if cond() { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return cond()
    }

    @Test func dcsBothDirections() async throws {
        guard let server = FakeDCSReflector() else {
            Issue.record("port 30051 busy; skipping")
            return
        }
        defer { server.stop() }

        var s = GatewaySettings()
        s.callsign = "N0CALL"
        s.announcements = false
        s.confirmTX = false
        let hosts = HostList(cacheURL: nil)
        hosts.set(.xlx, ["XLX007": "127.0.0.1"])
        let gw = Gateway(settings: s, hosts: hosts, announcerData: nil)
        let events = EventBox()
        gw.onEvent = { events.add($0) }

        let radio = FakeOpenD74()
        gw.attachRadio(radio)
        #expect(await wait { radio.snapshot.cmds.contains(0x02) })
        // Handshake order: GET_VERSION, SET_FREQ, SET_CONFIG.
        let cmds = radio.snapshot.cmds.filter { $0 != 0x01 }
        #expect(Array(cmds.prefix(3)) == [0x00, 0x04, 0x02])

        gw.link(name: "XLX007", module: "B")
        #expect(await wait { events.linked })
        let login = try #require(server.received.first { $0.count == 519 })
        #expect(Text.string(login[0..<19]) == "N0CALL  DB XLX007  ")

        // Reflector → radio: 25 frames, frame 5 lost, then the end frame.
        for seq in 0..<25 where seq != 5 {
            server.send(server.voice(session: 0x4242, seq: UInt8(seq % 21)))
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        server.send(server.voice(session: 0x4242, seq: 4, end: true))
        #expect(await wait { radio.snapshot.msgs.contains(.dstarEOT) })
        let toRadio = radio.snapshot.msgs
        guard case .dstarHeader(let h)? = toRadio.first(where: { if case .dstarHeader = $0 { return true }; return false }) else {
            Issue.record("no header to radio"); return
        }
        #expect(h.rpt2 == "XLX007 B")
        #expect(h.rpt1 == "N0CALL D")
        #expect(h.myTrimmed == "K1ABC")
        let data = toRadio.filter { if case .dstarData = $0 { return true }; return false }
        #expect(data.count == 25)  // 24 received + 1 filled
        #expect(events.heardCalls.contains("K1ABC"))

        // Radio → reflector: header, 30 frames, EOT.
        let before = server.received.filter { $0.count == 100 }.count
        let txHeader = DStarHeader(rpt2: "DIRECT", rpt1: "DIRECT", ur: "CQCQCQ", my: "N0CALL", suffix: "D74")
        var key = [MMDVM.dstarHeader(txHeader)]
        for i in 0..<30 { key.append(MMDVM.dstarData(i % 21 == 0 ? DStarConst.nullFrameSync : DStarConst.nullFrame)) }
        key.append(MMDVM.dstarEOT)
        radio.key(key)
        #expect(await wait { server.received.filter { $0.count == 100 }.count >= before + 31 })
        let tx = Array(server.received.filter { $0.count == 100 }.dropFirst(before))
        #expect(Text.string(tx[0][7..<15]) == "XLX007 B")
        #expect(Text.string(tx[0][15..<23]) == "N0CALL D")
        #expect(Text.string(tx[0][31..<39]) == "N0CALL  ")
        #expect(Text.string(tx[0][39..<43]) == "D74 ")
        #expect(tx[0][45] == 0 && tx[1][45] == 1 && tx[21][45] == 0)
        #expect((tx[30][45] & 0x40) != 0)

        gw.unlink()
        #expect(await wait { server.received.contains { $0.count == 19 } })
        gw.detachRadio()
    }
}

final class EventBox: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [GatewayEvent] = []
    func add(_ e: GatewayEvent) { lock.withLock { all.append(e) } }
    var linked: Bool {
        lock.withLock { all.contains { if case .link(_, .linked) = $0 { return true }; return false } }
    }
    var heardCalls: [String] {
        lock.withLock { all.compactMap { if case .heard(let h) = $0 { return h.call }; return nil } }
    }
}

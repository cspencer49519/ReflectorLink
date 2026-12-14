import Darwin
import Foundation
import MMDVMCore
import Testing
@testable import DStarCore

/// An MMDVM modem with YSF, P25 and NXDN (v1 status with space for every mode) that records what the host sends.
final class FakeMultiModem: RadioTransport, @unchecked Sendable {
    var displayName: String { "fake-multi" }
    var isBluetooth: Bool { false }
    var onData: (([UInt8]) -> Void)?
    var onState: ((TransportState) -> Void)?
    private let lock = NSLock()
    private(set) var frames: [(cmd: UInt8, payload: [UInt8])] = []
    private(set) var commands: [UInt8] = []

    func open() { onState?(.connected) }
    func close() { onState?(.idle) }

    func write(_ b: [UInt8]) {
        guard b.count >= 3, b[0] == 0xE0 else { return }
        lock.withLock {
            commands.append(b[2])
            if [0x20, 0x30, 0x31, 0x40, 0x45, 0x46, 0x49].contains(b[2]) { frames.append((b[2], Array(b[3...]))) }
        }
        switch b[2] {
        case 0x00: reply(MMDVM.frame(0x00, [1] + Array("MMDVM_HS test".utf8)))
        case 0x01: reply([0xE0, 14, 0x01, 0x5F, 0x00, 0x00, 10, 10, 10, 10, 10, 10, 10, 10])  // …, POCSAG, M17
        case 0x02, 0x03, 0x04: reply([0xE0, 4, 0x70, b[2]])
        default: break
        }
    }

    private func reply(_ b: [UInt8]) {
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(1)) { self.onData?(b) }
    }

    func key(_ cmd: UInt8, _ payload: [UInt8]) { onData?(MMDVM.frame(cmd, payload)) }

    var snapshot: (frames: [(cmd: UInt8, payload: [UInt8])], cmds: [UInt8]) { lock.withLock { (frames: frames, cmds: commands) } }
}

/// A reflector that answers link/polls and, like a parrot, replays a stream 300 ms after it goes quiet.
final class FakeParrot: @unchecked Sendable {
    enum Kind { case ysf, fcs, p25, nxdn, m17 }
    let kind: Kind
    let fd: Int32
    private let lock = NSLock()
    private var peer = sockaddr_in()
    private var peerLen = socklen_t(0)
    private var running = true
    private(set) var stream: [[UInt8]] = []
    private(set) var control: [[UInt8]] = []
    private var lastData = Date.distantFuture
    private(set) var replayed = 0

    init?(kind: Kind, port: UInt16) {
        self.kind = kind
        fd = socket(AF_INET, SOCK_DGRAM, 0)
        var a = sockaddr_in()
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = port.bigEndian
        a.sin_addr.s_addr = inet_addr("127.0.0.1")
        let r = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard r == 0 else { close(fd); return nil }
        var tv = timeval(tv_sec: 0, tv_usec: 20_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        Thread { self.loop() }.start()
    }

    private func isData(_ p: [UInt8]) -> Bool {
        switch kind {
        case .ysf: return p.count == 155 && p.starts(with: Array("YSFD".utf8))
        case .fcs: return p.count == 130
        case .p25: return p.first != 0xF0 && p.first != 0xF1
        case .nxdn: return p.count == 43 && p.starts(with: Array("NXDND".utf8))
        case .m17: return p.count == 54 && p.starts(with: Array("M17 ".utf8))
        }
    }

    private func loop() {
        var buf = [UInt8](repeating: 0, count: 2048)
        while lock.withLock({ running }) {
            var from = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &from) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buf, buf.count, 0, $0, &len) } }
            if n > 0 {
                let p = Array(buf[0..<n])
                lock.withLock { peer = from; peerLen = len }
                if isData(p) {
                    lock.withLock { stream.append(p); lastData = Date() }
                } else {
                    lock.withLock { control.append(p) }
                    switch kind {
                    case .ysf: if p.starts(with: Array("YSFP".utf8)) { send(Array("YSFP".utf8) + Array("PARROT    ".utf8)) }
                    case .fcs: if p.starts(with: Array("PING".utf8)) { send(Array("PINGACK".utf8) + [0, 0, 0]) }
                    case .p25: if p.first == 0xF0 { send(p) }
                    case .nxdn: if p.starts(with: Array("NXDNP".utf8)) { send(p) }
                    case .m17:
                        if p.starts(with: Array("CONN".utf8)) {
                            send(Array("ACKN".utf8))
                            send(Array("PING".utf8) + Array(repeating: 0, count: 6))
                        }
                    }
                }
            }
            let replay: [[UInt8]] = lock.withLock {
                if Date().timeIntervalSince(lastData) > 0.3 { lastData = .distantFuture; return stream }
                return []
            }
            for p in replay {
                send(p)
                usleep(kind == .p25 ? 20_000 : 40_000)
            }
            if !replay.isEmpty { lock.withLock { replayed += replay.count } }
        }
    }

    func send(_ b: [UInt8]) {
        var p = lock.withLock { peer }
        let l = lock.withLock { peerLen }
        _ = withUnsafePointer(to: &p) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(fd, b, b.count, 0, $0, l) } }
    }

    var snapshot: (stream: [[UInt8]], control: [[UInt8]], replayed: Int) { lock.withLock { (stream: stream, control: control, replayed: replayed) } }

    func stop() {
        lock.withLock { running = false }
        close(fd)
    }
}

final class ModeEvents: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [GatewayEvent] = []
    func add(_ e: GatewayEvent) { lock.withLock { all.append(e) } }
    var linked: Bool { lock.withLock { all.contains { if case .modeLink(_, .linked) = $0 { return true }; return false } } }
    func calls(fromRadio: Bool) -> [(String, String)] {
        lock.withLock {
            all.compactMap {
                if case .modeCall(_, let s, let d, let r) = $0, r == fromRadio { return (s, d) }
                return nil
            }
        }
    }
    var ends: Int { lock.withLock { all.filter { if case .modeCallEnd = $0 { return true }; return false }.count } }
}

@Suite(.serialized) struct ModeLoopbackTests {
    private func wait(_ s: Double = 8, until c: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(s)
        while Date() < end {
            if c() { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return c()
    }

    private func gateway(_ mode: RadioMode, configure: (inout GatewaySettings) -> Void = { _ in }) -> (Gateway, FakeMultiModem, ModeEvents) {
        var s = GatewaySettings()
        s.callsign = "N0CALL"
        s.mode = mode
        s.dmr.dmrId = 3_100_001
        s.nxdnId = 1234
        configure(&s)
        let gw = Gateway(settings: s, hosts: HostList(cacheURL: nil), announcerData: nil)
        let ev = ModeEvents()
        gw.onEvent = { ev.add($0) }
        let modem = FakeMultiModem()
        gw.attachRadio(modem)
        return (gw, modem, ev)
    }

    // MARK: YSF

    private func ysfKeyUp(_ modem: FakeMultiModem) async throws {
        var out = [UInt8](repeating: 0, count: 200)
        func send(_ kind: Int32, _ fn: UInt32) {
            let n = mmdvm_sim_ysf(kind, fn, "N0CALL", "ALL", &out)
            modem.key(0x20, Array(out[0..<Int(n)]))
        }
        send(0, 0)
        for fn in 0..<14 { send(1, UInt32(fn % 7)); try await Task.sleep(nanoseconds: 5_000_000) }
        send(2, 0)
    }

    private func checkYSFOutput(_ modem: FakeMultiModem) {
        let ysf = modem.snapshot.frames.filter { $0.cmd == 0x20 }
        #expect(ysf.count >= 16)
        var fi: UInt32 = 9, fn: UInt32 = 0, dt: UInt32 = 0
        let first = Array(ysf[0].payload.dropFirst())  // control byte, then the 120-byte frame
        #expect(mmdvm_decode_ysf_fich(first, &fi, &fn, &dt))
        #expect(fi == 0)  // header
        var src = [CChar](repeating: 0, count: 11)
        #expect(mmdvm_decode_ysf_source(first, &src))
        #expect(String(cString: src).trimmingCharacters(in: .whitespaces) == "N0CALL")
        let valid = ysf.filter { f in
            var a: UInt32 = 0, b: UInt32 = 0, c: UInt32 = 0
            return mmdvm_decode_ysf_fich(Array(f.payload.dropFirst()), &a, &b, &c)
        }
        #expect(valid.count == ysf.count)
    }

    @Test func ysfReflectorParrot() async throws {
        guard let parrot = FakeParrot(kind: .ysf, port: 42_099) else { Issue.record("port busy"); return }
        defer { parrot.stop() }
        let (gw, modem, ev) = gateway(.ysf)
        #expect(await wait { modem.snapshot.cmds.contains(0x03) })
        let cfg = modem.snapshot.cmds
        #expect(cfg.contains(0x02))
        gw.linkMode(ModeTarget(network: .ysf, name: "PARROT", host: "127.0.0.1", port: 42_099))
        #expect(await wait { ev.linked })
        #expect(parrot.snapshot.control.contains { $0.starts(with: Array("YSFP".utf8)) && Text.string($0[4..<14]) == "N0CALL    " })

        try await ysfKeyUp(modem)
        #expect(await wait { parrot.snapshot.stream.count >= 16 })
        let up = parrot.snapshot.stream
        #expect(Text.string(up[0][14..<24]).trimmingCharacters(in: .whitespaces) == "N0CALL")  // source
        #expect(up.last.map { $0[34] & 0x01 } == 1)  // end flag on the terminator
        #expect(ev.calls(fromRadio: true).contains { $0.0 == "N0CALL" })

        #expect(await wait { parrot.snapshot.replayed >= 16 })
        #expect(await wait { modem.snapshot.frames.filter { $0.cmd == 0x20 }.count >= 16 })
        checkYSFOutput(modem)
        #expect(await wait { ev.calls(fromRadio: false).contains { $0.0 == "N0CALL" } })
        gw.unlinkMode()
        #expect(await wait { parrot.snapshot.control.contains { $0.starts(with: Array("YSFU".utf8)) } })
        gw.detachRadio()
    }

    @Test func fcsRoomParrot() async throws {
        guard let parrot = FakeParrot(kind: .fcs, port: 62_599) else { Issue.record("port busy"); return }
        defer { parrot.stop() }
        let (gw, modem, ev) = gateway(.ysf)
        #expect(await wait { modem.snapshot.cmds.contains(0x03) })
        gw.linkMode(ModeTarget(network: .fcs, name: "FCS00290", host: "127.0.0.1", port: 62_599))
        #expect(await wait { ev.linked })
        let ping = try #require(parrot.snapshot.control.first { $0.starts(with: Array("PING".utf8)) })
        #expect(ping.count == 25)
        #expect(Text.string(ping[10..<18]) == "FCS00290")

        try await ysfKeyUp(modem)
        #expect(await wait { parrot.snapshot.stream.count >= 16 })
        let up = parrot.snapshot.stream
        #expect(up.allSatisfy { Text.string($0[121..<129]) == "FCS00290" })
        #expect(await wait { modem.snapshot.frames.filter { $0.cmd == 0x20 }.count >= 16 })
        checkYSFOutput(modem)
        gw.unlinkMode()
        gw.detachRadio()
    }

    // MARK: P25

    @Test func p25ReflectorParrot() async throws {
        guard let parrot = FakeParrot(kind: .p25, port: 41_099) else { Issue.record("port busy"); return }
        defer { parrot.stop() }
        let (gw, modem, ev) = gateway(.p25)
        #expect(await wait { modem.snapshot.cmds.contains(0x03) })
        gw.linkMode(ModeTarget(network: .p25, name: "10200", host: "127.0.0.1", port: 41_099, tg: 10200))
        #expect(await wait { ev.linked })

        var out = [UInt8](repeating: 0, count: 300)
        var cmd: UInt8 = 0
        for kind in [0, 1, 2, 1, 2, 3] as [Int32] {
            let n = mmdvm_sim_p25(kind, 3_100_001, 10200, 0x293, &out, &cmd)
            modem.key(cmd, Array(out[0..<Int(n)]))
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        #expect(await wait { parrot.snapshot.stream.count >= 18 })  // 9 records per LDU
        let up = parrot.snapshot.stream
        // The destination TG record carries the linked talkgroup.
        let rec65 = try #require(up.first { $0.first == 0x65 })
        #expect((UInt32(rec65[1]) << 16 | UInt32(rec65[2]) << 8 | UInt32(rec65[3])) == 10200)
        #expect(ev.calls(fromRadio: true).contains { $0.0 == "3100001" && $0.1 == "TG 10200" })

        #expect(await wait { modem.snapshot.frames.contains { $0.cmd == 0x31 && $0.payload.count > 100 } })
        #expect(await wait(3) { false } == false)  // let the replay finish
        let frames = modem.snapshot.frames.filter { $0.cmd == 0x30 || $0.cmd == 0x31 }
        var ldu1 = 0
        for f in frames {
            var duid: UInt32 = 0, s: UInt32 = 0, d: UInt32 = 0
            let ok = mmdvm_decode_p25(Array(f.payload.dropFirst()), 0x293, &duid, &s, &d)
            #expect(ok)
            if duid == 0x05 {
                ldu1 += 1
                #expect(s == 3_100_001)
                #expect(d == 10200)
            }
        }
        #expect(ldu1 >= 2)
        #expect(ev.calls(fromRadio: false).contains { $0.0 == "3100001" })
        gw.unlinkMode()
        #expect(await wait { parrot.snapshot.control.contains { $0.first == 0xF1 } })
        gw.detachRadio()
    }

    // MARK: NXDN

    @Test func nxdnReflectorParrot() async throws {
        guard let parrot = FakeParrot(kind: .nxdn, port: 41_499) else { Issue.record("port busy"); return }
        defer { parrot.stop() }
        let (gw, modem, ev) = gateway(.nxdn)
        #expect(await wait { modem.snapshot.cmds.contains(0x03) })
        gw.linkMode(ModeTarget(network: .nxdn, name: "65000", host: "127.0.0.1", port: 41_499, tg: 65000))
        #expect(await wait { ev.linked })
        let poll = try #require(parrot.snapshot.control.first { $0.starts(with: Array("NXDNP".utf8)) })
        #expect(poll.count == 17)
        #expect((UInt32(poll[15]) << 8 | UInt32(poll[16])) == 65000)

        var out = [UInt8](repeating: 0, count: 100)
        func send(_ kind: Int32, _ n: UInt32) {
            let len = mmdvm_sim_nxdn(kind, n, 1234, 65000, 1, &out)
            modem.key(0x40, Array(out[0..<Int(len)]))
        }
        send(0, 0)
        for n in 0..<8 { send(1, UInt32(n)); try await Task.sleep(nanoseconds: 5_000_000) }
        send(2, 0)
        #expect(await wait { parrot.snapshot.stream.count >= 10 })
        let up = parrot.snapshot.stream
        #expect((UInt32(up[0][5]) << 8 | UInt32(up[0][6])) == 1234)   // source
        #expect((UInt32(up[0][7]) << 8 | UInt32(up[0][8])) == 65000)  // talkgroup
        #expect(up[0][9] & 0x05 == 0x05)                             // group, voice header
        #expect(ev.calls(fromRadio: true).contains { $0.0 == "1234" && $0.1 == "TG 65000" })

        #expect(await wait { modem.snapshot.frames.filter { $0.cmd == 0x40 }.count >= 10 })
        let frames = modem.snapshot.frames.filter { $0.cmd == 0x40 }
        guard !frames.isEmpty else { return }
        var usc: UInt32 = 0, type: UInt32 = 0, s: UInt32 = 0, d: UInt32 = 0
        #expect(mmdvm_decode_nxdn(Array(frames[0].payload.dropFirst()), &usc, &type, &s, &d))
        #expect(type == 0x01)  // VCALL
        #expect(s == 1234)
        #expect(d == 65000)
        #expect(ev.calls(fromRadio: false).contains { $0.0 == "1234" })
        gw.unlinkMode()
        gw.detachRadio()
    }

    // MARK: M17

    private func m17KeyUp(_ modem: FakeMultiModem, dest: String) async throws {
        var out = [UInt8](repeating: 0, count: 60)
        var n = mmdvm_sim_m17(0, 0, false, "N0CALL", dest, 0, &out)
        modem.key(0x45, Array(out[0..<Int(n)]))
        for fn in 0..<12 {
            n = mmdvm_sim_m17(1, UInt32(fn), fn == 11, "N0CALL", dest, 0, &out)
            modem.key(0x46, Array(out[0..<Int(n)]))
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        modem.key(0x49, [])
    }

    @Test func m17ReflectorParrot() async throws {
        guard let parrot = FakeParrot(kind: .m17, port: 17_099) else { Issue.record("port busy"); return }
        defer { parrot.stop() }
        let (gw, modem, ev) = gateway(.m17)
        #expect(await wait { modem.snapshot.cmds.contains(0x03) })
        // SET_CONFIG enables M17 with the 0x40 mode bit; SET_MODE 7.
        gw.linkMode(ModeTarget(network: .m17, name: "M17-TST", host: "127.0.0.1", port: 17_099, module: "A"))
        #expect(await wait { ev.linked })
        let conn = try #require(parrot.snapshot.control.first { $0.starts(with: Array("CONN".utf8)) })
        #expect(conn.count == 11)
        #expect(M17Callsign.decode(conn[4..<10]) == "N0CALL")
        #expect(conn[10] == 0x41)  // "A"
        #expect(await wait { parrot.snapshot.control.contains { $0.starts(with: Array("PONG".utf8)) } })

        try await m17KeyUp(modem, dest: "ALL")
        // MMDVMHost clears the EOF bit on RF frames and adds its own EOF packet on the modem's EOT: 12 + 1.
        #expect(await wait { parrot.snapshot.stream.count >= 13 })
        let up = parrot.snapshot.stream
        #expect(up.count == 13)
        #expect(up.allSatisfy { M17Callsign.decode($0[6..<12]) == "M17-TST A" })  // destination = reflector + module
        #expect(M17Callsign.decode(up[0][12..<18]) == "N0CALL")
        #expect(up.filter { $0[34] & 0x80 != 0 }.count == 1)
        #expect(up.last.map { $0[34] & 0x80 } == 0x80)
        #expect(await wait { ev.calls(fromRadio: true).contains { $0.0 == "N0CALL" } })

        #expect(await wait { modem.snapshot.frames.contains { $0.cmd == 0x49 } })
        let frames = modem.snapshot.frames
        let setup = try #require(frames.first { $0.cmd == 0x45 })
        var src = [CChar](repeating: 0, count: 10), dst = [CChar](repeating: 0, count: 10)
        var can: UInt32 = 99
        #expect(mmdvm_decode_m17_lsf(Array(setup.payload.dropFirst()), &src, &dst, &can))
        #expect(String(cString: dst).trimmingCharacters(in: .whitespaces) == "ALL")
        #expect(can == 0)
        #expect(frames.filter { $0.cmd == 0x46 }.count >= 12)
        #expect(await wait { ev.calls(fromRadio: false).contains { $0.0 == "N0CALL" } })
        gw.unlinkMode()
        #expect(await wait { parrot.snapshot.control.contains { $0.starts(with: Array("DISC".utf8)) } })
        gw.detachRadio()
    }

    @Test func m17LinkFromRadioDestination() async throws {
        guard let parrot = FakeParrot(kind: .m17, port: 17_098) else { Issue.record("port busy"); return }
        defer { parrot.stop() }
        let (gw, modem, ev) = gateway(.m17)
        gw.resolveM17Reflector = { name in
            name == "M17-TST" ? ModeTarget(network: .m17, name: "M17-TST", host: "127.0.0.1", port: 17_098) : nil
        }
        #expect(await wait { modem.snapshot.cmds.contains(0x03) })
        gw.linkMode(ModeTarget(network: .m17, name: "M17-TST", host: "127.0.0.1", port: 17_098, module: "A"))
        #expect(await wait { ev.linked })
        try await m17KeyUp(modem, dest: "M17-TST C")
        #expect(await wait { parrot.snapshot.control.contains { $0.starts(with: Array("CONN".utf8)) && $0[10] == 0x43 } })
        #expect(parrot.snapshot.stream.isEmpty)  // a link command is not forwarded
        gw.detachRadio()
    }
}

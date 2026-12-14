// The gateway half for YSF, FCS, P25 and NXDN: what G4KLX's YSFGateway, P25Gateway and NXDNGateway do between
// MMDVMHost's network packets (produced/consumed by the vendored classes) and the reflectors (GPL-2.0 protocols).

import Foundation

public enum ModeNetwork: String, Codable, Sendable, CaseIterable, Identifiable {
    case ysf = "YSF", fcs = "FCS", p25 = "P25", nxdn = "NXDN", m17 = "M17"
    public var id: String { rawValue }
}

public struct ModeTarget: Codable, Equatable, Hashable, Sendable {
    public var network: ModeNetwork
    /// YSF: reflector name; FCS: room "FCS00290"; P25/NXDN: talkgroup as text.
    public var name: String
    public var host: String
    public var port: UInt16
    /// P25 / NXDN talkgroup (the reflector's designator).
    public var tg: UInt32
    /// M17 reflector module, "A"…"Z".
    public var module: String

    public init(network: ModeNetwork, name: String, host: String, port: UInt16, tg: UInt32 = 0, module: String = "") {
        self.network = network
        self.name = name
        self.host = host
        self.port = port
        self.tg = tg
        self.module = module
    }

    public var label: String {
        switch network {
        case .ysf: return name
        case .fcs: return String(name.prefix(6)) + "-" + String(name.dropFirst(6))
        case .p25, .nxdn: return "TG \(tg)"
        case .m17: return "\(name) \(module)"
        }
    }

    /// FCS room "FCS00290" → fcs002.xreflector.net:62500 (CFCSNetwork::writeLink).
    public static func fcs(room: String) -> ModeTarget {
        let r = room.uppercased()
        return ModeTarget(network: .fcs, name: r, host: "\(r.prefix(6).lowercased()).xreflector.net", port: 62500)
    }
}

class ModeLink {
    let target: ModeTarget
    let callsign: String
    let queue: DispatchQueue
    var onState: ((LinkState) -> Void)?
    var onLog: ((String) -> Void)?
    var onPacket: ((Bool, [UInt8]) -> Void)?
    /// Packets for the vendored MMDVMHost network class.
    var toEngine: (([UInt8]) -> Void)?

    var udp: UDPLink?
    private var timer: DispatchSourceTimer?
    var lastHeard = Date()
    var state: LinkState = .unlinked {
        didSet { if state != oldValue { onState?(state) } }
    }

    init(target: ModeTarget, callsign: String, queue: DispatchQueue) {
        self.target = target
        self.callsign = callsign.uppercased()
        self.queue = queue
    }

    var callsign10: [UInt8] { Text.ascii(callsign, 10) }

    func start(tickEvery interval: DispatchTimeInterval) {
        let u = UDPLink(host: target.host, port: target.port, queue: queue)
        u.onReceive = { [weak self] b in
            guard let self else { return }
            self.lastHeard = Date()
            self.onPacket?(false, b)
            self.received(b)
        }
        u.onError = { [weak self] e in
            guard let self, self.state.isActive else { return }
            self.onLog?("\(self.target.network.rawValue) \(self.target.host): \(e)")
            if e.contains("resolved") { self.state = .failed(e) }
        }
        udp = u
        u.start()
        state = .linking
        lastHeard = Date()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + interval, repeating: interval)
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
        linked()
    }

    func send(_ b: [UInt8]) {
        udp?.send(b)
        onPacket?(true, b)
    }

    func stopTransport() {
        timer?.cancel()
        timer = nil
        let u = udp
        udp = nil
        queue.asyncAfter(deadline: .now() + .milliseconds(300)) { u?.cancel() }
        state = .unlinked
    }

    // Overridden
    func linked() {}
    func tick() {}
    func received(_ b: [UInt8]) {}
    func fromEngine(_ b: [UInt8]) {}
    func stop() {}
}

/// YSF reflector (YSFGateway CYSFNetwork): "YSFP"+callsign polls every 5 s (MMDVMHost's own poll is passed on),
/// three on link; "YSFU" ×3 to unlink; YSFD packets pass through unchanged both ways.
final class YSFLink: ModeLink {
    func begin() { start(tickEvery: .seconds(5)) }

    override func linked() {
        for _ in 0..<3 { send(Array("YSFP".utf8) + callsign10) }
    }

    override func tick() {
        if Date().timeIntervalSince(lastHeard) > 60, state == .linked {
            onLog?("YSF: reflector silent for 60 s")
            state = .linking
        }
    }

    override func received(_ b: [UInt8]) {
        guard b.count >= 4 else { return }
        let tag = String(decoding: b[0..<4], as: UTF8.self)
        if tag == "YSFP" { state = .linked }
        if tag == "YSFD", b.count >= 155 { toEngine?(Array(b.prefix(155))) }
    }

    override func fromEngine(_ b: [UInt8]) {
        guard b.count >= 4 else { return }
        let tag = String(decoding: b[0..<4], as: UTF8.self)
        if tag == "YSFP" || tag == "YSFD" { send(b) }
    }

    override func stop() {
        for _ in 0..<3 { send(Array("YSFU".utf8) + callsign10) }
        stopTransport()
    }
}

/// FCS room (YSFGateway CFCSNetwork): 25-byte PING every 800 ms; linked on a 7- or 10-byte reply; 130-byte frames
/// = 120-byte YSF frame + frame counter + room name; "CLOSE      " ×3 to unlink.
final class FCSLink: ModeLink {
    var rxFrequency: UInt32 = 430_000_000
    var txFrequency: UInt32 = 430_000_000
    var locator = "      "
    var id: UInt32 = 0
    private var n: UInt8 = 0
    private var lastFrame = Date.distantPast

    private var print: String { String(target.name.prefix(6)) + "-" + String(target.name.dropFirst(6)) }

    func begin() { start(tickEvery: .milliseconds(800)) }

    private var ping: [UInt8] {
        var p = [UInt8](repeating: 0, count: 25)
        p[0...3] = [0x50, 0x49, 0x4E, 0x47]
        for i in 4..<10 { p[i] = 0x20 }
        for (i, c) in callsign.utf8.prefix(6).enumerated() { p[4 + i] = c }
        for (i, c) in Text.ascii(target.name, 8).enumerated() { p[10 + i] = c }
        return p
    }

    override func linked() { send(ping) }
    override func tick() {
        send(ping)
        if Date().timeIntervalSince(lastFrame) > 1 { n = 0 }
        if Date().timeIntervalSince(lastHeard) > 60, state == .linked {
            onLog?("FCS: room silent for 60 s")
            state = .linking
        }
    }

    override func received(_ b: [UInt8]) {
        if (b.count == 7 || b.count == 10), state != .linked {
            state = .linked
            // CFCSNetwork m_info: "%9u%9u%-6.6s%-12.12s%7u" + 57 spaces = 100 bytes.
            func right(_ v: UInt32, _ w: Int) -> String {
                let t = String(v)
                return String(repeating: " ", count: max(0, w - t.count)) + t
            }
            let info = right(rxFrequency, 9) + right(txFrequency, 9) + Text.pad(locator, 6) + Text.pad("MMDVM", 12) + right(id, 7)
            send(Array(info.utf8.prefix(43)) + [UInt8](repeating: 0x20, count: 57))
        }
        guard b.count == 130 else { return }
        lastFrame = Date()
        var d = [UInt8](repeating: 0x20, count: 155)
        d[0...3] = [0x59, 0x53, 0x46, 0x44]  // "YSFD"
        for (i, c) in Array(print.utf8.prefix(9)).enumerated() { d[4 + i] = c }
        d[34] = n
        n &+= 2
        for i in 0..<120 { d[35 + i] = b[i] }
        toEngine?(d)
    }

    override func fromEngine(_ b: [UInt8]) {
        guard state == .linked, b.count >= 155, String(decoding: b[0..<4], as: UTF8.self) == "YSFD" else { return }
        var p = [UInt8](repeating: 0x20, count: 130)
        for i in 0..<120 { p[i] = b[35 + i] }
        p[120] = b[34]
        for (i, c) in Text.ascii(target.name, 8).enumerated() { p[121 + i] = c }
        send(p)
    }

    override func stop() {
        if state == .linked { for _ in 0..<3 { send(Array("CLOSE      ".utf8)) } }
        stopTransport()
    }
}

/// P25 reflector (P25Gateway): 0xF0+callsign polls every 5 s (×3 on link), 0xF1 ×3 to unlink; voice records pass
/// through with the LCF (0x64) and destination TG (0x65) rewritten to the linked talkgroup, both ways.
final class P25Link: ModeLink {
    func begin() { start(tickEvery: .seconds(5)) }

    private func poll() { send([0xF0] + callsign10) }

    override func linked() { for _ in 0..<3 { poll() } }
    override func tick() {
        poll()
        if Date().timeIntervalSince(lastHeard) > 60, state == .linked {
            onLog?("P25: reflector silent for 60 s")
            state = .linking
        }
    }

    private func rewrite(_ b: inout [UInt8]) {
        guard b.count >= 4 else { return }
        if b[0] == 0x64 {
            b[1] = 0x00
        } else if b[0] == 0x65 {
            b[1] = UInt8((target.tg >> 16) & 0xFF)
            b[2] = UInt8((target.tg >> 8) & 0xFF)
            b[3] = UInt8(target.tg & 0xFF)
        }
    }

    override func received(_ b: [UInt8]) {
        guard let first = b.first else { return }
        state = .linked
        if first == 0xF0 || first == 0xF1 { return }
        var p = b
        rewrite(&p)
        toEngine?(p)
    }

    override func fromEngine(_ b: [UInt8]) {
        var p = b
        rewrite(&p)
        send(p)
    }

    override func stop() {
        for _ in 0..<3 { send([0xF1] + callsign10) }
        stopTransport()
    }
}

/// NXDN reflector (NXDNGateway + its Icom side): "NXDNP"+callsign+TG polls every 5 s (×3 on link), "NXDNU" ×3 to
/// unlink; MMDVMHost's 102-byte Icom packets ↔ 43-byte "NXDND" (src, dst, flags, 33-byte frame).
final class NXDNLink: ModeLink {
    private var srcId: UInt16 = 0
    private var dstTG: UInt16 = 0
    private var grp = true

    func begin() { start(tickEvery: .seconds(5)) }

    private func control(_ letter: Character) -> [UInt8] {
        Array("NXDN".utf8) + [UInt8(ascii: letter)] + callsign10 + [UInt8((target.tg >> 8) & 0xFF), UInt8(target.tg & 0xFF)]
    }

    override func linked() { for _ in 0..<3 { send(control("P")) } }
    override func tick() {
        send(control("P"))
        if Date().timeIntervalSince(lastHeard) > 60, state == .linked {
            onLog?("NXDN: reflector silent for 60 s")
            state = .linking
        }
    }

    override func received(_ b: [UInt8]) {
        guard b.count >= 5 else { return }
        let tag = String(decoding: b[0..<5], as: UTF8.self)
        if tag == "NXDNP" { state = .linked }
        guard tag == "NXDND", b.count == 43 else { return }
        state = .linked
        let dst = UInt32(b[7]) << 8 | UInt32(b[8])
        let group = b[9] & 0x01 != 0
        guard group, dst == target.tg else { return }
        // CIcomNetwork::write: wrap the 33-byte frame as MMDVMHost's Icom packet.
        let d = Array(b[10..<43])
        var p = [UInt8](repeating: 0, count: 102)
        p[0...7] = [0x49, 0x43, 0x4F, 0x4D, 0x01, 0x01, 0x08, 0xE0]
        if d[0] & 0xF0 == 0x90 {
            p[37] = 0x23; p[38] = 0x02; p[39] = 0x18
        } else {
            p[37] = 0x23; p[38] = (d[0] == 0x81 || d[0] == 0x83) ? 0x1C : 0x10; p[39] = 0x21
        }
        for i in 0..<33 { p[40 + i] = d[i] }
        toEngine?(p)
    }

    override func fromEngine(_ b: [UInt8]) {
        guard b.count == 102, String(decoding: b[0..<4], as: UTF8.self) == "ICOM" else { return }
        let d = Array(b[40..<73])
        if (d[0] == 0x81 || d[0] == 0x83) && (d[5] == 0x01 || d[5] == 0x08) {
            grp = d[7] & 0x20 == 0x20
            srcId = UInt16(d[8]) << 8 | UInt16(d[9])
            dstTG = UInt16(d[10]) << 8 | UInt16(d[11])
        }
        // CNXDNNetwork::writeData
        var p = [UInt8](repeating: 0, count: 43)
        p[0...4] = [0x4E, 0x58, 0x44, 0x4E, 0x44]
        p[5] = UInt8(srcId >> 8); p[6] = UInt8(srcId & 0xFF)
        p[7] = UInt8(dstTG >> 8); p[8] = UInt8(dstTG & 0xFF)
        var f: UInt8 = grp ? 0x01 : 0x00
        if d[0] == 0x81 || d[0] == 0x83 {
            if d[5] == 0x01 { f |= 0x04 }
            if d[5] == 0x08 { f |= 0x08 }
        } else if d[0] & 0xF0 == 0x90 {
            f |= 0x02
            if [0x90, 0x92, 0x9C, 0x9E].contains(d[0]) {
                if d[2] == 0x09 { f |= 0x04 }
                if d[2] == 0x08 { f |= 0x08 }
            }
        }
        p[9] = f
        for i in 0..<33 { p[10 + i] = d[i] }
        send(p)
    }

    override func stop() {
        for _ in 0..<3 { send(control("U")) }
        stopTransport()
    }
}

/// M17 callsign base-40 coding (M17Utils::encodeCallsign / decodeCallsign).
public enum M17Callsign {
    static let chars = Array(" ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-/.")

    public static func encode(_ callsign: String) -> [UInt8] {
        if callsign.trimmingCharacters(in: .whitespaces) == "ALL" { return [UInt8](repeating: 0xFF, count: 6) }
        var v: UInt64 = 0
        for c in Array(callsign.uppercased().prefix(9)).reversed() {
            v = v * 40 + UInt64(chars.firstIndex(of: c) ?? 0)
        }
        return (0..<6).map { UInt8((v >> UInt64(40 - 8 * $0)) & 0xFF) }
    }

    public static func decode(_ b: ArraySlice<UInt8>) -> String {
        let bytes = Array(b.prefix(6))
        guard bytes.count == 6 else { return "" }
        if bytes.allSatisfy({ $0 == 0xFF }) { return "ALL" }
        var v = bytes.reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        if v >= 262_144_000_000_000 { return "" }  // 40^9: reserved / broadcast range
        var s = ""
        while v > 0 {
            s.append(chars[Int(v % 40)])
            v /= 40
        }
        return s
    }
}

/// M17 reflector (mrefd, as M17Gateway's CM17Network): "CONN"+callsign+module every second until "ACKN" (or
/// "NACK"); answer "PING" with "PONG"; 30 s without traffic = lost; "DISC" to unlink. Stream packets ("M17 ", 54
/// bytes) pass through with the destination rewritten: to the reflector it is the reflector + module, to the
/// radio it is "ALL", and every ~40 frames the META field carries the source and reflector (callsign data).
final class M17Link: ModeLink {
    enum Command { case unlink, link(String, String) }
    var onCommand: ((Command) -> Void)?

    private var n = 0
    private var refName: String { Text.pad(target.name, 7) + " " + target.module }
    private var encodedCall: [UInt8] {
        // CM17Network: callsign padded to 8, then the suffix letter (none here).
        M17Callsign.encode(Text.pad(callsign, 8))
    }

    func begin() { start(tickEvery: .seconds(1)) }

    override func linked() { sendConnect() }

    private func sendConnect() {
        send(Array("CONN".utf8) + encodedCall + [target.module.utf8.first ?? 0x41])
    }

    override func tick() {
        switch state {
        case .linking: sendConnect()
        case .linked:
            if Date().timeIntervalSince(lastHeard) > 30 {
                onLog?("M17: link to \(target.label) lost, relinking")
                state = .linking
                sendConnect()
            }
        default: break
        }
    }

    override func received(_ b: [UInt8]) {
        guard b.count >= 4 else { return }
        switch String(decoding: b[0..<4], as: UTF8.self) {
        case "ACKN": state = .linked
        case "NACK":
            onLog?("M17: link refused by \(target.label)")
            stopTransport()
            state = .failed("refused by \(target.name)")
        case "DISC": state = .unlinked
        case "PING":
            if state == .linked { send(Array("PONG".utf8) + encodedCall) }
        case "M17 ":
            guard state == .linked, b.count == 54 else { return }
            var p = b
            if n > 40 {
                // Encryption type none, subtype 2 (callsigns); META = encoded source + reflector.
                p[19] = (p[19] & 0x87) | (0x02 << 5)
                for i in 20..<34 { p[i] = 0 }
                for i in 0..<6 { p[20 + i] = b[12 + i] }
                for (i, c) in M17Callsign.encode(refName).enumerated() { p[26 + i] = c }
                if n > 45 { n = 0 }
            }
            n += 1
            for i in 6..<12 { p[i] = 0xFF }  // destination ALL
            if p[34] & 0x80 != 0 { n = 0 }
            toEngine?(p)
        default: break
        }
    }

    override func fromEngine(_ b: [UInt8]) {
        guard b.count == 54, String(decoding: b[0..<4], as: UTF8.self) == "M17 " else { return }
        let dst = M17Callsign.decode(b[6..<12]).trimmingCharacters(in: .whitespaces)
        if dst == "UNLINK" {
            if b[34] & 0x80 != 0 { onCommand?(.unlink) }
            return
        }
        // "M17-USA C": 9 characters ending in a module letter asks the gateway to link there (on the last frame).
        let padded = M17Callsign.decode(b[6..<12])
        if padded.count == 9, let m = padded.last, ("A"..."Z").contains(m) {
            let name = String(padded.dropLast()).trimmingCharacters(in: .whitespaces)
            if name != target.name || String(m) != target.module {
                if b[34] & 0x80 != 0 { onCommand?(.link(name, String(m))) }
                return
            }
        }
        guard state == .linked else { return }
        var p = b
        for (i, c) in M17Callsign.encode(refName).enumerated() { p[6 + i] = c }
        send(p)
    }

    override func stop() {
        if state == .linked || state == .linking { send(Array("DISC".utf8) + encodedCall) }
        stopTransport()
    }
}

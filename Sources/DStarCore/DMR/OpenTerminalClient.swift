// BrandMeister Open DMR Terminal Protocol (ODTP) on the Rewind transport, as in BrandMeister's DigestPlay (ODMRTP
// branch, RewindClient.c) and the protocol's wiki page.
//
// Rewind header (little-endian): "REWIND01"(8) type(2) flags(2) sequence(4) length(2), then data. Two sequence
// counters: one for routine messages, one for real-time data (types 0x0910…0x0920, flag REAL_TIME_1).
// Login: KEEP_ALIVE {DMR ID (LE32, no hotspot suffix), service 0x21, "name version"} every 5 s → server CHALLENGE
// {salt} → AUTHENTICATION {SHA-256(salt + password)} → server empty KEEP_ALIVE (success; failures get no answer).
// Then SUBSCRIPTION {type 7 = group voice, TG} (LE32 each). Calls: VOICE HEADER (0x0911, 12-byte full LC, sent
// three times), AUDIO_FRAME (0x0920, three 9-byte AMBE+2 frames as they sit in a DMR voice burst, every 60 ms),
// VOICE TERMINATOR (0x0912, empty).
//
// The DMR bridge works in 33-byte bursts; this client converts both ways, so the radio side is unchanged.

import Foundation

public final class OpenTerminalClient: DMRNetworkClient {
    enum RewindType {
        static let keepAlive: UInt16 = 0x0000
        static let close: UInt16 = 0x0001
        static let challenge: UInt16 = 0x0002
        static let authentication: UInt16 = 0x0003
        static let redirection: UInt16 = 0x0008
        static let report: UInt16 = 0x0100
        static let subscription: UInt16 = 0x0901
        static let cancelling: UInt16 = 0x0902
        static let voiceHeader: UInt16 = 0x0911
        static let voiceTerminator: UInt16 = 0x0912
        static let audioFrame: UInt16 = 0x0920
        static let embeddedData: UInt16 = 0x0927
        static let superHeader: UInt16 = 0x0928
        static let failureCode: UInt16 = 0x0929
        static let terminalWakeup: UInt16 = 0x0A04
    }

    static let sign = Array("REWIND01".utf8)
    static let realTime: UInt16 = 1
    static let serviceOpenTerminal: UInt8 = 0x21
    static let groupVoice: UInt32 = 7

    public let config: DMRNetworkConfig
    private let password: String
    private let queue: DispatchQueue
    public var onEvent: ((HomebrewEvent) -> Void)?

    private enum Status { case connecting, authenticating, running }
    private var status: Status = .connecting
    private var udp: UDPLink?
    private var timer: DispatchSourceTimer?
    private var counters: [UInt32] = [0, 0]
    private var lastHeard = Date()
    private var lastKeepAlive = Date.distantPast
    private var challenges = 0
    private var stopped = true
    private var subscribed: UInt32?

    // Network → radio
    private var rxActive = false
    private var rxLC: DMRLC?
    private var rxN: UInt8 = 0
    private var rxStream: UInt32 = 0
    // Radio → network
    private var txActive = false
    private var txLC: DMRLC?

    public init(config: DMRNetworkConfig, password: String, queue: DispatchQueue) {
        self.config = config
        self.password = password
        self.queue = queue
    }

    static var clientName: String {
        #if os(Windows)
        "ReflectorLink 1.0 Windows"
        #elseif os(Linux)
        "ReflectorLink 1.0 Linux"
        #else
        "ReflectorLink 1.0 macOS"
        #endif
    }

    public func start() {
        stopped = false
        open()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 1, repeating: 1)
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    public func stop() {
        guard !stopped else { return }
        send(RewindType.close)
        stopped = true
        timer?.cancel()
        timer = nil
        let u = udp
        udp = nil
        queue.asyncAfter(deadline: .now() + .milliseconds(300)) { u?.cancel() }
        onEvent?(.state(.unlinked))
    }

    private func open() {
        let u = UDPLink(host: config.host, port: config.openTerminalPort, queue: queue)
        u.onReceive = { [weak self] b in self?.received(b) }
        u.onError = { [weak self] e in
            guard let self, !self.stopped else { return }
            self.onEvent?(.log("BrandMeister \(self.config.host): \(e)"))
            if e.contains("resolved") { self.onEvent?(.state(.failed(e))) }
        }
        udp = u
        u.start()
        status = .connecting
        challenges = 0
        subscribed = nil
        counters = [0, 0]
        lastHeard = Date()
        onEvent?(.state(.linking))
        keepAlive()
    }

    private func reconnect(_ why: String) {
        onEvent?(.log("BrandMeister: \(why), reconnecting"))
        udp?.cancel()
        udp = nil
        open()
    }

    private func tick() {
        guard !stopped else { return }
        if Date().timeIntervalSince(lastHeard) > 30 { return reconnect("no reply for 30 s") }
        if Date().timeIntervalSince(lastKeepAlive) >= 5 { keepAlive() }
    }

    // MARK: Rewind transport

    static func le16(_ v: UInt16) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8)] }
    static func le32(_ v: UInt32) -> [UInt8] { (0..<4).map { UInt8((v >> (8 * UInt32($0))) & 0xFF) } }

    /// One Rewind packet; real-time data uses the second sequence counter.
    func packet(_ type: UInt16, _ data: [UInt8] = [], realTime: Bool = false) -> [UInt8] {
        let index = realTime ? 1 : 0
        let seq = counters[index]
        counters[index] &+= 1
        return Self.sign + Self.le16(type) + Self.le16(realTime ? Self.realTime : 0) + Self.le32(seq)
            + Self.le16(UInt16(data.count)) + data
    }

    private func send(_ type: UInt16, _ data: [UInt8] = [], realTime: Bool = false) {
        let b = packet(type, data, realTime: realTime)
        udp?.send(b)
        onEvent?(.packet(sent: true, bytes: b))
    }

    private func keepAlive() {
        lastKeepAlive = Date()
        send(RewindType.keepAlive, Self.le32(config.dmrId) + [Self.serviceOpenTerminal] + Array(Self.clientName.utf8))
    }

    private func subscribe(_ tg: UInt32) {
        guard tg > 0, subscribed != tg else { return }
        if subscribed != nil { send(RewindType.cancelling) }
        subscribed = tg
        send(RewindType.subscription, Self.le32(Self.groupVoice) + Self.le32(tg))
        onEvent?(.log("BrandMeister: subscribing to TG \(tg)"))
    }

    private func received(_ b: [UInt8]) {
        guard !stopped, b.count >= 18, Array(b[0..<8]) == Self.sign else { return }
        lastHeard = Date()
        let type = UInt16(b[8]) | UInt16(b[9]) << 8
        let length = Int(UInt16(b[16]) | UInt16(b[17]) << 8)
        let data = Array(b[18..<min(b.count, 18 + length)])
        if type != RewindType.audioFrame { onEvent?(.packet(sent: false, bytes: b)) }

        switch type {
        case RewindType.challenge:
            challenges += 1
            if challenges > 3 {
                onEvent?(.log("BrandMeister: login failed (wrong password? It is the hotspot security password set in BrandMeister SelfCare for your DMR ID)"))
                onEvent?(.state(.refused("wrong password?")))
                stop()
                return
            }
            status = .authenticating
            onEvent?(.state(.authorizing))
            send(RewindType.authentication, SHA256.hash(data + Array(password.utf8)))
        case RewindType.keepAlive:
            if status != .running {
                status = .running
                challenges = 0
                onEvent?(.state(.linked))
                subscribe(config.talkgroup)
            }
        case RewindType.close:
            reconnect("server closed the connection")
        case RewindType.terminalWakeup:
            reconnect("server restarted")
        case RewindType.report:
            onEvent?(.log("BrandMeister: \(String(decoding: data.prefix { $0 != 0 }, as: UTF8.self))"))
        case RewindType.subscription:
            if let tg = subscribed { onEvent?(.log("BrandMeister: subscribed to TG \(tg)")) }
        case RewindType.failureCode:
            onEvent?(.log("BrandMeister: failure code \(Text.hex(data))"))
        case RewindType.redirection:
            onEvent?(.log("BrandMeister: redirection requested (not supported)"))
        case RewindType.superHeader:
            // type(4) source(4) destination(4) source call(10) destination call(10)
            if data.count >= 12 {
                let t = UInt32(data[0]) | UInt32(data[1]) << 8 | UInt32(data[2]) << 16 | UInt32(data[3]) << 24
                let src = UInt32(data[4]) | UInt32(data[5]) << 8 | UInt32(data[6]) << 16 | UInt32(data[7]) << 24
                let dst = UInt32(data[8]) | UInt32(data[9]) << 8 | UInt32(data[10]) << 16 | UInt32(data[11]) << 24
                if !rxActive { rxLC = DMRLC(group: t == Self.groupVoice, srcId: src, dstId: dst) }
            }
        case RewindType.voiceHeader:
            netHeader(data)
        case RewindType.audioFrame:
            netAudio(data)
        case RewindType.voiceTerminator:
            netTerminator()
        default:
            break
        }
    }

    // MARK: Network → radio

    private func netHeader(_ data: [UInt8]) {
        guard data.count >= 9 else { return }
        let lc = DMRLC(bytes: Array(data[0..<9]))
        if rxActive, let cur = rxLC, cur.srcId == lc.srcId, cur.dstId == lc.dstId { return }  // repeated header
        rxLC = lc
        startRX(lc)
    }

    private func startRX(_ lc: DMRLC) {
        rxActive = true
        rxN = 0
        rxStream = UInt32.random(in: 1...UInt32.max)
        var burst = [UInt8](repeating: 0, count: 33)
        FullLC.encode(lc, into: &burst, type: .voiceLCHeader)
        deliver(DMR.DataType.voiceLCHeader.rawValue, lc, burst: burst, n: 0)
    }

    private func netAudio(_ data: [UInt8]) {
        guard data.count >= 27 else { return }
        if !rxActive {
            guard let lc = rxLC else { return }  // late entry needs the IDs from a (super) header
            startRX(lc)
        }
        guard let lc = rxLC else { return }
        let n = rxN
        rxN = (rxN + 1) % 6
        deliver(n == 0 ? DMR.dtVoiceSync : DMR.dtVoice, lc, burst: Self.burst(fromAudio: data), n: n)
    }

    private func netTerminator() {
        guard rxActive, let lc = rxLC else { return }
        var burst = [UInt8](repeating: 0, count: 33)
        FullLC.encode(lc, into: &burst, type: .terminatorWithLC)
        deliver(DMR.DataType.terminatorWithLC.rawValue, lc, burst: burst, n: 0)
        rxActive = false
        rxLC = nil
    }

    private func deliver(_ dataType: UInt8, _ lc: DMRLC, burst: [UInt8], n: UInt8) {
        var p = DMRPacket(srcId: lc.srcId, dstId: lc.dstId, group: lc.isGroup, dataType: dataType, n: n, burst: burst)
        p.streamId = rxStream
        onEvent?(.data(p))
    }

    /// Three 72-bit AMBE+2 frames into a voice burst: bits 0…107 and 156…263 (the sync/EMB field between them is
    /// filled in by the DMR bridge).
    static func burst(fromAudio a: [UInt8]) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 33)
        for i in 0..<13 { b[i] = a[i] }
        b[13] = a[13] & 0xF0
        b[19] = a[13] & 0x0F
        for i in 0..<13 { b[20 + i] = a[14 + i] }
        return b
    }

    /// The three AMBE+2 frames of a voice burst, as an AUDIO_FRAME payload (27 bytes).
    static func audio(fromBurst b: [UInt8]) -> [UInt8] {
        Array(b[0..<13]) + [(b[13] & 0xF0) | (b[19] & 0x0F)] + Array(b[20..<33])
    }

    // MARK: Radio → network

    /// Full LC for a voice header: 9 LC bytes + RS(12,9) parity masked for a voice LC header.
    static func headerLC(_ lc: DMRLC) -> [UInt8] {
        let d = lc.bytes
        let p = RS129.parity(d)
        return d + [p[2] ^ 0x96, p[1] ^ 0x96, p[0] ^ 0x96]
    }

    public func write(_ p: DMRPacket) {
        guard status == .running else { return }
        let lc = DMRLC(group: p.group, srcId: p.srcId, dstId: p.dstId)
        switch p.dataType {
        case DMR.DataType.voiceLCHeader.rawValue:
            if !txActive || txLC != lc { beginTX(lc) }
        case DMR.dtVoiceSync, DMR.dtVoice:
            if !txActive { beginTX(lc) }
            send(RewindType.audioFrame, Self.audio(fromBurst: p.burst), realTime: true)
        case DMR.DataType.terminatorWithLC.rawValue:
            guard txActive else { return }
            send(RewindType.voiceTerminator, realTime: true)
            txActive = false
        default:
            break
        }
    }

    private func beginTX(_ lc: DMRLC) {
        if lc.isGroup { subscribe(lc.dstId) }
        let header = Self.headerLC(lc)
        for _ in 0..<3 { send(RewindType.voiceHeader, header, realTime: true) }
        txActive = true
        txLC = lc
    }
}

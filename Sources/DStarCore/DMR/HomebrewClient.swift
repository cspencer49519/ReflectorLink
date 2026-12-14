// BrandMeister / Homebrew repeater protocol client, following G4KLX DMRGateway's CDMRNetwork (GPL-2.0).
//
// Login:  RPTL id → RPTACK salt(4) → RPTK id sha256(salt+password) → RPTACK → RPTC id config(294) → RPTACK
//         [→ RPTO id options → RPTACK] → running.
// Keep-alive: RPTPING id every 10 s (the retry timer) ← MSTPONG; nothing for 60 s → reconnect.
// MSTNAK while running → log in again; MSTCL → reconnect; RPTCL id on close.
// Data:   DMRD seq src(3) dst(3) rptId(4) flags stream(4) burst(33) ber rssi = 55 bytes.
//         flags: 0x80 slot 2, 0x40 private call, 0x20 data sync (low nibble = data type), 0x10 voice sync,
//         otherwise voice with low nibble = n (1…5 = B…F).

import Foundation

public struct DMRNetworkConfig: Codable, Equatable, Sendable {
    #if os(Windows)
    static let defaultDescription = "ReflectorLink Windows"
    #elseif os(Linux)
    static let defaultDescription = "ReflectorLink Linux"
    #else
    static let defaultDescription = "ReflectorLink macOS"
    #endif

    public var masterName = ""
    public var host = ""
    public var port: UInt16 = 62031
    /// Your DMR ID.
    public var dmrId: UInt32 = 0
    /// Hotspot suffix (ESSID) 1…99; 0 = none. BrandMeister's repeater ID is dmrId*100 + essid.
    public var essid: UInt8 = 1
    public var callsign = ""
    public var colorCode: UInt8 = 1
    public var rxFrequency: UInt32 = 430_000_000
    public var txFrequency: UInt32 = 430_000_000
    public var latitude: Double = 0
    public var longitude: Double = 0
    public var location = ""
    public var description = DMRNetworkConfig.defaultDescription
    public var url = ""
    /// Optional RPTO options string (DMR+/FreeDMR style, e.g. "TS2=91;").
    public var options = ""
    /// BrandMeister's Open DMR Terminal Protocol (Rewind, UDP 54006, plain DMR ID) instead of the MMDVM Homebrew
    /// hotspot protocol. BrandMeister refuses terminals that log in as hotspots.
    public var openTerminal = true
    public var openTerminalPort: UInt16 = 54006
    /// Talkgroup subscribed after an Open DMR Terminal login (0 = none); keying up on a talkgroup switches to it.
    public var talkgroup: UInt32 = 0

    public init() {}

    enum CodingKeys: String, CodingKey {
        case masterName, host, port, dmrId, essid, callsign, colorCode, rxFrequency, txFrequency, latitude, longitude
        case location, description, url, options, openTerminal, openTerminalPort, talkgroup
    }

    /// Every field is optional so settings saved by older versions keep their values.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = DMRNetworkConfig()
        func v<T: Decodable>(_ k: CodingKeys, _ def: T) -> T { (try? c.decodeIfPresent(T.self, forKey: k)) ?? def }
        masterName = v(.masterName, d.masterName)
        host = v(.host, d.host)
        port = v(.port, d.port)
        dmrId = v(.dmrId, d.dmrId)
        essid = v(.essid, d.essid)
        callsign = v(.callsign, d.callsign)
        colorCode = v(.colorCode, d.colorCode)
        rxFrequency = v(.rxFrequency, d.rxFrequency)
        txFrequency = v(.txFrequency, d.txFrequency)
        latitude = v(.latitude, d.latitude)
        longitude = v(.longitude, d.longitude)
        location = v(.location, d.location)
        description = v(.description, d.description)
        url = v(.url, d.url)
        options = v(.options, d.options)
        openTerminal = v(.openTerminal, d.openTerminal)
        openTerminalPort = v(.openTerminalPort, d.openTerminalPort)
        talkgroup = v(.talkgroup, d.talkgroup)
    }

    /// The ID the network sees: the plain DMR ID for an Open DMR Terminal, the hotspot ID otherwise.
    public var loginId: UInt32 { openTerminal ? dmrId : repeaterId }

    public var repeaterId: UInt32 { essid == 0 ? dmrId : dmrId * 100 + UInt32(essid) }

    /// DMRGateway::getConfig, field for field.
    public var configBytes: [UInt8] {
        func s(_ v: String, _ n: Int, left: Bool = true) -> String {
            let t = String(v.prefix(n))
            let pad = String(repeating: " ", count: n - t.count)
            return left ? t + pad : pad + t
        }
        func num(_ v: UInt32, _ n: Int) -> String {
            let t = String(v)
            return String(repeating: "0", count: max(0, n - t.count)) + t
        }
        let lat = String(String(format: "%08f", latitude).prefix(8))
        let lon = String(String(format: "%09f", longitude).prefix(9))
        let txt = s(callsign.uppercased(), 8) + num(rxFrequency, 9) + num(txFrequency, 9) + "01" + num(UInt32(colorCode), 2)
            + s(lat, 8, left: false) + s(lon, 9, left: false) + "000" + s(location, 20) + s(description, 19) + "4"
            + s(url, 124) + s("ReflectorLink 1.0", 40) + s("MMDVM", 40)
        return Array(txt.utf8)
    }
}

public struct DMRPacket: Equatable, Sendable {
    public var seq: UInt8 = 0
    public var srcId: UInt32
    public var dstId: UInt32
    public var slot: Int = 2
    public var group = true
    /// DMR.DataType raw value, DMR.dtVoiceSync or DMR.dtVoice.
    public var dataType: UInt8
    public var n: UInt8 = 0
    public var streamId: UInt32 = 0
    public var burst: [UInt8]
    public var ber: UInt8 = 0
    public var rssi: UInt8 = 0

    public init(srcId: UInt32, dstId: UInt32, group: Bool, dataType: UInt8, n: UInt8 = 0, burst: [UInt8]) {
        self.srcId = srcId
        self.dstId = dstId
        self.group = group
        self.dataType = dataType
        self.n = n
        self.burst = burst
    }

    public init?(_ b: [UInt8]) {
        guard b.count >= 53, b[0] == 0x44, b[1] == 0x4D, b[2] == 0x52, b[3] == 0x44 else { return nil }
        seq = b[4]
        srcId = UInt32(b[5]) << 16 | UInt32(b[6]) << 8 | UInt32(b[7])
        dstId = UInt32(b[8]) << 16 | UInt32(b[9]) << 8 | UInt32(b[10])
        let f = b[15]
        slot = f & 0x80 != 0 ? 2 : 1
        group = f & 0x40 == 0
        if f & 0x20 != 0 {
            dataType = f & 0x0F
        } else if f & 0x10 != 0 {
            dataType = DMR.dtVoiceSync
        } else {
            dataType = DMR.dtVoice
            n = f & 0x0F
        }
        streamId = UInt32(b[16]) << 24 | UInt32(b[17]) << 16 | UInt32(b[18]) << 8 | UInt32(b[19])
        burst = Array(b[20..<53])
        if b.count >= 55 { ber = b[53]; rssi = b[54] }
    }

    public func bytes(repeaterId: UInt32) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 55)
        b[0] = 0x44; b[1] = 0x4D; b[2] = 0x52; b[3] = 0x44
        b[4] = seq
        b[5] = UInt8((srcId >> 16) & 0xFF); b[6] = UInt8((srcId >> 8) & 0xFF); b[7] = UInt8(srcId & 0xFF)
        b[8] = UInt8((dstId >> 16) & 0xFF); b[9] = UInt8((dstId >> 8) & 0xFF); b[10] = UInt8(dstId & 0xFF)
        b[11] = UInt8(repeaterId >> 24); b[12] = UInt8((repeaterId >> 16) & 0xFF)
        b[13] = UInt8((repeaterId >> 8) & 0xFF); b[14] = UInt8(repeaterId & 0xFF)
        var f: UInt8 = slot == 2 ? 0x80 : 0x00
        if !group { f |= 0x40 }
        if dataType == DMR.dtVoiceSync { f |= 0x10 } else if dataType == DMR.dtVoice { f |= n & 0x0F } else { f |= 0x20 | (dataType & 0x0F) }
        b[15] = f
        b[16] = UInt8(streamId >> 24); b[17] = UInt8((streamId >> 16) & 0xFF)
        b[18] = UInt8((streamId >> 8) & 0xFF); b[19] = UInt8(streamId & 0xFF)
        for i in 0..<33 { b[20 + i] = burst[i] }
        b[53] = ber
        b[54] = rssi
        return b
    }
}

public enum HomebrewEvent: Sendable {
    case state(LinkState)
    case data(DMRPacket)
    case log(String)
    case packet(sent: Bool, bytes: [UInt8])
}

/// A DMR network link the gateway drives: MMDVM Homebrew (hotspot) or BrandMeister Open DMR Terminal.
public protocol DMRNetworkClient: AnyObject {
    var onEvent: ((HomebrewEvent) -> Void)? { get set }
    func start()
    func stop()
    /// A packet from the radio (bursts as the DMR bridge produces them).
    func write(_ p: DMRPacket)
}

public final class HomebrewClient: DMRNetworkClient {
    enum Status { case waitingLogin, waitingAuthorisation, waitingConfig, waitingOptions, running }

    public let config: DMRNetworkConfig
    private let password: String
    private let queue: DispatchQueue
    public var onEvent: ((HomebrewEvent) -> Void)?

    private var udp: UDPLink?
    private var status: Status = .waitingLogin
    private var salt: [UInt8] = []
    private var retry: DispatchSourceTimer?
    private var lastHeard = Date()
    private var stopped = true

    public init(config: DMRNetworkConfig, password: String, queue: DispatchQueue) {
        self.config = config
        self.password = password
        self.queue = queue
    }

    private var idBytes: [UInt8] {
        let id = config.repeaterId
        return [UInt8(id >> 24), UInt8((id >> 16) & 0xFF), UInt8((id >> 8) & 0xFF), UInt8(id & 0xFF)]
    }

    public func start() {
        stopped = false
        open()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 10, repeating: 10)
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        retry = t
    }

    private func open() {
        let u = UDPLink(host: config.host, port: config.port, queue: queue)
        u.onReceive = { [weak self] b in self?.received(b) }
        u.onError = { [weak self] e in
            guard let self, !self.stopped else { return }
            self.onEvent?(.log("BrandMeister \(self.config.host): \(e)"))
            if e.contains("resolved") { self.onEvent?(.state(.failed(e))) }
        }
        udp = u
        u.start()
        status = .waitingLogin
        lastHeard = Date()
        onEvent?(.state(.linking))
        send(Array("RPTL".utf8) + idBytes)
    }

    public func stop() {
        guard !stopped else { return }
        if status == .running { send(Array("RPTCL".utf8) + idBytes) }
        stopped = true
        retry?.cancel()
        retry = nil
        let u = udp
        udp = nil
        queue.asyncAfter(deadline: .now() + .milliseconds(300)) { u?.cancel() }
        onEvent?(.state(.unlinked))
    }

    private func reconnect(_ why: String) {
        onEvent?(.log("BrandMeister: \(why), reconnecting"))
        udp?.cancel()
        udp = nil
        open()
    }

    private func send(_ b: [UInt8]) {
        udp?.send(b)
        onEvent?(.packet(sent: true, bytes: b))
    }

    private func tick() {
        guard !stopped else { return }
        if Date().timeIntervalSince(lastHeard) > 60 { return reconnect("no reply for 60 s") }
        switch status {
        case .waitingLogin: send(Array("RPTL".utf8) + idBytes)
        case .waitingAuthorisation: sendAuthorisation()
        case .waitingConfig: send(Array("RPTC".utf8) + idBytes + config.configBytes)
        case .waitingOptions: send(Array("RPTO".utf8) + idBytes + Array(config.options.utf8))
        case .running: send(Array("RPTPING".utf8) + idBytes)
        }
    }

    private func sendAuthorisation() {
        send(Array("RPTK".utf8) + idBytes + SHA256.hash(salt + Array(password.utf8)))
    }

    private func has(_ b: [UInt8], _ prefix: String) -> Bool {
        let p = Array(prefix.utf8)
        return b.count >= p.count && Array(b[0..<p.count]) == p
    }

    private func received(_ b: [UInt8]) {
        guard !stopped else { return }
        lastHeard = Date()
        if has(b, "DMRD") {
            guard status == .running, b.count >= 53, let p = DMRPacket(b) else { return }
            onEvent?(.data(p))
            return
        }
        onEvent?(.packet(sent: false, bytes: b))
        if has(b, "MSTNAK") {
            if status == .running {
                onEvent?(.log("BrandMeister: login refused while running, logging in again"))
                status = .waitingLogin
                onEvent?(.state(.linking))
                send(Array("RPTL".utf8) + idBytes)
            } else {
                let stage = status == .waitingAuthorisation ? "wrong hotspot password?" : (status == .waitingLogin ? "ID refused" : "configuration refused")
                onEvent?(.log("BrandMeister: login failed (\(stage))"))
                if status == .waitingConfig {
                    // The master gives no reason: show what it was sent (callsign, RX, TX, power, colour code,
                    // position, height, location, description, slots, URL, software, package).
                    let text = String(decoding: config.configBytes, as: UTF8.self)
                        .split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
                    onEvent?(.log("BrandMeister: configuration sent for hotspot ID \(config.repeaterId): \(text)"))
                }
                onEvent?(.state(.refused(stage)))
                stop()
            }
        } else if has(b, "RPTACK") {
            switch status {
            case .waitingLogin:
                guard b.count >= 10 else { return }
                salt = Array(b[6..<10])
                status = .waitingAuthorisation
                onEvent?(.state(.authorizing))
                sendAuthorisation()
            case .waitingAuthorisation:
                status = .waitingConfig
                send(Array("RPTC".utf8) + idBytes + config.configBytes)
            case .waitingConfig:
                if config.options.isEmpty {
                    status = .running
                    onEvent?(.state(.linked))
                } else {
                    status = .waitingOptions
                    send(Array("RPTO".utf8) + idBytes + Array(config.options.utf8))
                }
            case .waitingOptions:
                status = .running
                onEvent?(.state(.linked))
            case .running:
                break
            }
        } else if has(b, "MSTCL") {
            reconnect("master is closing down")
        } else if has(b, "MSTPONG") || has(b, "RPTSBKN") {
            // keep-alive / beacon request: nothing to do
        }
    }

    /// Send a DMRD packet (only while logged in).
    public func write(_ p: DMRPacket) {
        guard status == .running else { return }
        send(p.bytes(repeaterId: config.repeaterId))
    }
}

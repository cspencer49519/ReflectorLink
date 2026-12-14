import Foundation

public struct GatewaySettings: Equatable, Sendable, Codable {
    public var callsign = ""
    /// Gateway module letter used as RPT1 ("CALL   D") and in link requests (default D).
    public var module: String = "D"
    /// Sent with SET_FREQ; the TH-D74/D75 ACK and ignore it.
    public var frequencyHz: UInt32 = 430_000_000
    /// Fill lost network frames with silence.
    public var fillLostFrames = true
    /// Spoken "linked to …" announcements on the radio.
    public var announcements = true
    /// After you unkey, play a short confirmation burst back to the radio.
    public var confirmTX = true
    /// XRF reflectors: true = DExtra (port 30001); false = D-Plus (accepted by XLX-based XRFs).
    public var xrfUseDExtra = true
    /// DCS/XLX TX prebuffer for Bluetooth (500 ms when not on USB serial).
    public var bluetoothPrebufferMs = 500
    public var aprsEnabled = false
    public var aprsServer = "rotate.aprs2.net"
    public var aprsPort: UInt16 = 14580
    /// Hex-log every serial and network packet.
    public var trafficLog = false
    /// Which mode the radio/modem runs in. The TH-D74 on OpenD74 and the TH-D75 only offer D-STAR today.
    public var mode: RadioMode = .dstar
    /// BrandMeister / Homebrew network (the hotspot password is kept outside the settings, in the Keychain).
    public var dmr = DMRNetworkConfig()
    /// P25 network access code (MMDVMHost default 0x293).
    public var p25NAC: UInt32 = 0x293
    /// NXDN radio access number and 16-bit NXDN ID.
    public var nxdnRAN: UInt32 = 1
    public var nxdnId: UInt32 = 0
    /// M17 channel access number (0–15).
    public var m17CAN: UInt32 = 0

    public init() {}

    enum CodingKeys: String, CodingKey {
        case callsign, module, frequencyHz, fillLostFrames, announcements, confirmTX, xrfUseDExtra
        case bluetoothPrebufferMs, aprsEnabled, aprsServer, aprsPort, trafficLog, mode, dmr, p25NAC, nxdnRAN, nxdnId, m17CAN
    }

    /// Tolerates settings saved by older versions (missing keys keep their defaults).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func v<T: Decodable>(_ k: CodingKeys, _ d: T) -> T { (try? c.decodeIfPresent(T.self, forKey: k)) ?? d }
        let d = GatewaySettings()
        callsign = v(.callsign, d.callsign)
        module = v(.module, d.module)
        frequencyHz = v(.frequencyHz, d.frequencyHz)
        fillLostFrames = v(.fillLostFrames, d.fillLostFrames)
        announcements = v(.announcements, d.announcements)
        confirmTX = v(.confirmTX, d.confirmTX)
        xrfUseDExtra = v(.xrfUseDExtra, d.xrfUseDExtra)
        bluetoothPrebufferMs = v(.bluetoothPrebufferMs, d.bluetoothPrebufferMs)
        aprsEnabled = v(.aprsEnabled, d.aprsEnabled)
        aprsServer = v(.aprsServer, d.aprsServer)
        aprsPort = v(.aprsPort, d.aprsPort)
        trafficLog = v(.trafficLog, d.trafficLog)
        mode = v(.mode, d.mode)
        dmr = v(.dmr, d.dmr)
        p25NAC = v(.p25NAC, d.p25NAC)
        nxdnRAN = v(.nxdnRAN, d.nxdnRAN)
        nxdnId = v(.nxdnId, d.nxdnId)
        m17CAN = v(.m17CAN, d.m17CAN)
    }

    public var moduleChar: Character { Character((module.uppercased().first.map(String.init) ?? "D")) }
}

public enum RadioMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case dstar = "D-STAR"
    case dmr = "DMR"
    case ysf = "YSF"
    case p25 = "P25"
    case nxdn = "NXDN"
    case m17 = "M17"
    public var id: String { rawValue }

    var engineKind: MMDVMEngine.Kind? {
        switch self {
        case .ysf: return .ysf
        case .p25: return .p25
        case .nxdn: return .nxdn
        case .m17: return .m17
        default: return nil
        }
    }

    public var modemBit: MMDVM.Modes {
        switch self {
        case .dstar: return .dstar
        case .dmr: return .dmr
        case .ysf: return .ysf
        case .p25: return .p25
        case .nxdn: return .nxdn
        case .m17: return .m17
        }
    }
}

public enum QSOState: String, Sendable {
    case listening, rx, tx
}

public struct HeardEntry: Identifiable, Sendable, Equatable {
    public let id = UUID()
    public var call: String
    public var suffix: String
    public var via: String
    public var date: Date
    public var fromRadio: Bool

    public init(call: String, suffix: String, via: String, date: Date, fromRadio: Bool) {
        self.call = call
        self.suffix = suffix
        self.via = via
        self.date = date
        self.fromRadio = fromRadio
    }
}

public enum GatewayEvent: Sendable {
    case radioState(TransportState)
    case radioVersion(MMDVM.VersionInfo)
    case radioSpace(Int)
    case link(target: ReflectorTarget?, state: LinkState)
    /// Current talker (call empty = none).
    case talker(call: String, suffix: String, ur: String, fromRadio: Bool)
    case qso(QSOState)
    case message(String, fromRadio: Bool)
    case position(lat: Double, lon: Double, raw: String)
    case heard(HeardEntry)
    case networkErrors(Int)
    case log(String)
    /// BrandMeister link state.
    case dmrLink(state: LinkState, master: String)
    /// DMR call start (src → dst) or end (src 0).
    case dmrCall(src: UInt32, dst: UInt32, group: Bool, fromRadio: Bool)
    case dmrCallEnd(fromRadio: Bool, frames: Int, lost: Int)
    /// YSF / FCS / P25 / NXDN link state.
    case modeLink(target: ModeTarget?, state: LinkState)
    /// YSF / P25 / NXDN call start (from MMDVMHost's status JSON).
    case modeCall(mode: RadioMode, source: String, destination: String, fromRadio: Bool)
    case modeCallEnd(mode: RadioMode, fromRadio: Bool)
}

/// Bridges the MMDVM radio to one D-STAR reflector. All state lives on `queue`.
public final class Gateway: @unchecked Sendable {
    public let queue = DispatchQueue(label: "gateway", qos: .userInteractive)
    public var onEvent: ((GatewayEvent) -> Void)?

    public let hosts: HostList
    private var settings: GatewaySettings
    private var announcer: Announcer?

    // Radio
    private var transport: RadioTransport?
    private var wantRadio = false
    private var parser = MMDVM.Parser()
    private var radioUp = false
    private var dstarSpace = 70  // assumed D-STAR space until the first status
    private var radioQueue: [[UInt8]] = []
    private var radioTimer: DispatchSourceTimer?
    private var radioTick = 0
    private var statusTimer: DispatchSourceTimer?
    private var lastStatusReply = Date.distantPast

    // Reflector
    private var client: ReflectorClient?
    private var linkState: LinkState = .unlinked

    // Network → radio
    private var rxActive = false
    private var rxLastFrame = Date.distantPast
    private var seq = SequenceTracker()
    private var netSlow = SlowDataDecoder()

    // Radio → network
    private enum TxTask { case voice([UInt8]), end }
    private var txQueue: [(token: Int, task: TxTask)] = []
    private var txToken = 0
    private var txActive = false
    private var txSawVoice = false
    private var canStream = true
    private var prebuffer: [[UInt8]] = []
    private var prebuffering = false
    private var txTimer: DispatchSourceTimer?
    private var radioSlow = SlowDataDecoder()
    private var radioCall = ""
    private var radioSuffix = ""
    private var lastAPRS = Date.distantPast
    private var aprs: APRSClient?

    // QSO state
    private var lastRX = Date.distantPast
    private var lastTX = Date.distantPast
    private var qso: QSOState = .listening
    private var housekeeping: DispatchSourceTimer?

    // DMR
    private var dmrBridge = DMRBridge(colorCode: 1)
    private var homebrew: DMRNetworkClient?
    private var dmrPassword = ""
    private var dmrSpace = 0

    // YSF / P25 / NXDN (vendored MMDVMHost)
    private var engine: MMDVMEngine?
    private var modeLink: ModeLink?
    private var modeSpace = 0

    // Announcements
    private var announceWork: DispatchWorkItem?
    private var announceFrames: [[UInt8]] = []
    private var announceTimer: DispatchSourceTimer?
    private var announceHeaderSent = false

    public init(settings: GatewaySettings, hosts: HostList, announcerData: Data?) {
        self.settings = settings
        self.hosts = hosts
        if let announcerData { announcer = Announcer(data: announcerData) }
        queue.async {
            self.startTimers()
            self.restartAPRS()
            self.wireDMR()
            self.wireModes()
            self.rebuildEngine()
        }
    }

    // MARK: - Public API (thread-safe)

    public func update(settings new: GatewaySettings) {
        queue.async {
            let old = self.settings
            self.settings = new
            if old.mode != new.mode { self.modeChanged(from: old.mode) }
            if old.dmr.colorCode != new.dmr.colorCode, new.mode == .dmr, self.radioUp { self.configureModem() }
            if old.mode == new.mode, old.callsign != new.callsign || old.dmr.dmrId != new.dmr.dmrId
                || old.p25NAC != new.p25NAC || old.nxdnRAN != new.nxdnRAN || old.nxdnId != new.nxdnId
                || old.m17CAN != new.m17CAN {
                self.rebuildEngine()
            }
            if old.aprsEnabled != new.aprsEnabled || old.aprsServer != new.aprsServer || old.aprsPort != new.aprsPort
                || old.callsign != new.callsign {
                self.restartAPRS()
            }
        }
    }

    public func attachRadio(_ t: RadioTransport) {
        t.onData = { [weak self, weak t] bytes in
            self?.queue.async {
                guard let self, let t, self.transport === t else { return }
                self.radioData(bytes)
            }
        }
        t.onState = { [weak self, weak t] st in
            self?.queue.async {
                guard let self, let t, self.transport === t else { return }
                self.radioState(st)
            }
        }
        queue.async {
            self.detachRadioLocked()
            self.wantRadio = true
            self.transport = t
            t.open()
        }
    }

    public func detachRadio() {
        queue.async { self.detachRadioLocked() }
    }

    /// Link by name ("XLX007") using the host lists.
    public func link(name: String, module: Character) {
        queue.async {
            guard let found = self.hosts.host(for: name) else {
                self.log("No host known for \(name). Refresh the reflector lists.")
                self.onEvent?(.link(target: nil, state: .failed("unknown reflector \(name)")))
                return
            }
            self.linkLocked(self.makeTarget(name: name, module: module, kind: found.kind, host: found.host))
        }
    }

    public func link(_ target: ReflectorTarget) {
        queue.async { self.linkLocked(target) }
    }

    public func unlink() {
        queue.async { self.unlinkLocked(announce: true) }
    }

    public func announceStatus() {
        queue.async { self.announceCurrentState() }
    }

    public func wireProtocol(for kind: ReflectorKind) -> WireProtocol {
        switch kind {
        case .xlx, .dcs: return .dcs
        case .ref: return .dplus
        case .xrf: return settings.xrfUseDExtra ? .dextra : .dplus
        }
    }

    public func makeTarget(name: String, module: Character, kind: ReflectorKind, host: String) -> ReflectorTarget {
        ReflectorTarget(name: name, module: module, host: host, kind: kind, wire: wireProtocol(for: kind))
    }

    // MARK: - Timers

    private func startTimers() {
        // Radio output pacing: one frame per 10 ms while the radio reports > 32 frames of space, and a status poll
        // every 21 ticks while frames are waiting (bluetoothQueueOut.emptyQueue).
        let rt = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        rt.schedule(deadline: .now() + .milliseconds(100), repeating: .milliseconds(10), leeway: .milliseconds(1))
        rt.setEventHandler { [weak self] in self?.drainRadioQueue() }
        rt.resume()
        radioTimer = rt

        // Network TX at the D-STAR frame rate, absolute deadlines (MMDVM.runNetworkTxLoop).
        let tt = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        tt.schedule(deadline: .now() + .milliseconds(20), repeating: .milliseconds(20), leeway: .milliseconds(1))
        tt.setEventHandler { [weak self] in self?.sendQueuedNetworkFrame() }
        tt.resume()
        txTimer = tt

        let hk = DispatchSource.makeTimerSource(queue: queue)
        hk.schedule(deadline: .now() + .milliseconds(100), repeating: .milliseconds(100))
        hk.setEventHandler { [weak self] in self?.housekeep() }
        hk.resume()
        housekeeping = hk
    }

    private func housekeep() {
        let now = Date()
        // QSOStatus: RX if a network frame arrived in the last 600 ms, else TX if one was sent.
        let q: QSOState = now.timeIntervalSince(lastRX) < 0.6 ? .rx : (now.timeIntervalSince(lastTX) < 0.6 ? .tx : .listening)
        if q != qso {
            qso = q
            onEvent?(.qso(q))
        }
        // Network stream stalled without an end frame: close it on the radio.
        dmrBridge.clock()
        if rxActive, now.timeIntervalSince(rxLastFrame) > 0.5 {
            log("Network stream timed out")
            endNetworkStream()
        }
    }

    // MARK: - Radio transport

    private func detachRadioLocked() {
        wantRadio = false
        statusTimer?.cancel()
        statusTimer = nil
        if let t = transport {
            t.onData = nil
            t.onState = nil
            t.close()
        }
        transport = nil
        radioUp = false
        radioQueue.removeAll()
        onEvent?(.radioState(.idle))
    }

    private func radioState(_ st: TransportState) {
        onEvent?(.radioState(st))
        switch st {
        case .connected:
            radioUp = true
            parser.reset()
            radioQueue.removeAll()
            log("Radio port open: \(transport?.displayName ?? "")")
            // mainService.myBTHandler: GET_VERSION, +200 ms SET_FREQ, +200 ms SET_CONFIG.
            write(MMDVM.getVersion)
            queue.asyncAfter(deadline: .now() + .milliseconds(200)) { [weak self] in
                guard let self, self.radioUp else { return }
                self.write(MMDVM.setFreq(self.settings.frequencyHz))
            }
            queue.asyncAfter(deadline: .now() + .milliseconds(400)) { [weak self] in
                guard let self, self.radioUp else { return }
                self.configureModem()
            }
            startStatusPoll()
        case .disconnected(let why):
            radioUp = false
            statusTimer?.cancel()
            statusTimer = nil
            log("Radio disconnected\(why.map { ": \($0)" } ?? "")")
            if wantRadio, let t = transport {
                queue.asyncAfter(deadline: .now() + 3) { [weak self] in
                    guard let self, self.wantRadio, self.transport === t, !self.radioUp else { return }
                    self.log("Reconnecting to radio…")
                    t.open()
                }
            }
        default:
            break
        }
    }

    /// D-STAR: the terminal-mode SET_CONFIG. DMR: MMDVMHost's simplex SET_CONFIG, then SET_MODE DMR (fixed mode).
    private func configureModem() {
        switch settings.mode {
        case .dstar:
            write(MMDVM.setConfigDStar)
        case .dmr:
            dmrBridge.colorCode = settings.dmr.colorCode
            write(MMDVM.setConfig(modes: .dmr, simplex: true, colorCode: settings.dmr.colorCode))
            write(MMDVM.setMode(.dmr))
        case .ysf, .p25, .nxdn, .m17:
            let m = settings.mode
            write(MMDVM.setConfig(modes: m.modemBit, simplex: true, colorCode: settings.dmr.colorCode))
            let modemMode: MMDVM.ModemMode
            switch m {
            case .ysf: modemMode = .ysf
            case .p25: modemMode = .p25
            case .nxdn: modemMode = .nxdn
            default: modemMode = .m17
            }
            write(MMDVM.setMode(modemMode))
        }
        write(MMDVM.getStatus)
    }

    private func startStatusPoll() {
        statusTimer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: queue)
        // MMDVMHost polls every 250 ms; D-STAR polls only when it has frames waiting.
        let dmr = settings.mode != .dstar
        t.schedule(deadline: .now() + (dmr ? 0.25 : 2), repeating: dmr ? 0.25 : 2)
        t.setEventHandler { [weak self] in
            guard let self, self.radioUp else { return }
            if dmr || self.radioQueue.isEmpty { self.write(MMDVM.getStatus) }
        }
        t.resume()
        statusTimer = t
    }

    private func write(_ bytes: [UInt8]) {
        guard radioUp, let t = transport else { return }
        if settings.trafficLog { log("→radio \(Text.hex(bytes))") }
        t.write(bytes)
    }

    /// productSelector.sendToRadio: through the paced queue.
    private func toRadio(_ bytes: [UInt8]) {
        guard radioUp else { return }
        if radioQueue.count >= 1000 { return }
        radioQueue.append(bytes)
    }

    private func drainRadioQueue() {
        if let engine {
            pumpEngine(engine)
            if !radioQueue.isEmpty, modeSpace > 1 {
                write(radioQueue.removeFirst())
                modeSpace -= 1
            }
            return
        }
        if settings.mode == .dmr {
            // CModem::clock: send while the modem reports DMR slot-2 space > 1, counting down locally.
            if !radioQueue.isEmpty, dmrSpace > 1 {
                write(radioQueue.removeFirst())
                dmrSpace -= 1
            }
            return
        }
        if !radioQueue.isEmpty {
            if dstarSpace > 32 {
                write(radioQueue.removeFirst())
            }
            if radioTick == 0 { write(MMDVM.getStatus) }
        }
        radioTick = (radioTick + 1) % 21
    }

    // MARK: - DMR

    /// Hotspot password for BrandMeister (kept in memory only).
    public func setDMRPassword(_ pw: String) {
        queue.async { self.dmrPassword = pw }
    }

    public func connectDMR() {
        queue.async { self.connectDMRLocked() }
    }

    public func disconnectDMR() {
        queue.async { self.disconnectDMRLocked() }
    }

    private func wireDMR() {
        dmrBridge.toModem = { [weak self] burst in
            self?.toRadio(MMDVM.frame(.dmrData2, [0x00] + burst))
        }
        dmrBridge.toNetwork = { [weak self] p in
            self?.homebrew?.write(p)
            self?.lastTX = Date()
        }
        dmrBridge.onEvent = { [weak self] ev in
            guard let self else { return }
            switch ev {
            case .call(let src, let dst, let group, let fromRadio):
                if !fromRadio { self.lastRX = Date() }
                self.onEvent?(.dmrCall(src: src, dst: dst, group: group, fromRadio: fromRadio))
            case .callEnd(let fromRadio, let frames, let lost):
                self.onEvent?(.dmrCallEnd(fromRadio: fromRadio, frames: frames, lost: lost))
            case .log(let s):
                self.log(s)
            }
        }
    }

    private func connectDMRLocked() {
        disconnectDMRLocked()
        var c = settings.dmr
        // A simplex hotspot reports one frequency for RX and TX: the one sent to the modem with SET_FREQ.
        c.rxFrequency = settings.frequencyHz
        c.txFrequency = settings.frequencyHz
        guard c.dmrId > 0, !c.host.isEmpty else {
            log("Set your DMR ID and pick a BrandMeister master first.")
            onEvent?(.dmrLink(state: .failed("not configured"), master: c.masterName))
            return
        }
        guard !dmrPassword.isEmpty else {
            log("Set your BrandMeister hotspot password first.")
            onEvent?(.dmrLink(state: .failed("no hotspot password"), master: c.masterName))
            return
        }
        let h: DMRNetworkClient = c.openTerminal
            ? OpenTerminalClient(config: c, password: dmrPassword, queue: queue)
            : HomebrewClient(config: c, password: dmrPassword, queue: queue)
        h.onEvent = { [weak self, weak h] ev in
            guard let self, let h, self.homebrew === h else { return }
            switch ev {
            case .state(let st):
                self.onEvent?(.dmrLink(state: st, master: c.masterName))
                if case .linked = st { self.log("Logged in to BrandMeister \(c.masterName) as \(c.loginId)\(c.openTerminal ? " (Open DMR Terminal)" : "")") }
            case .data(let p):
                self.dmrBridge.fromNetwork(p)
                if self.dmrBridge.isNetActive { self.lastRX = Date() }
            case .log(let s):
                self.log(s)
            case .packet(let sent, let bytes):
                if self.settings.trafficLog { self.log("\(sent ? "→BM" : "←BM") \(Text.hex(bytes))") }
            }
        }
        homebrew = h
        log("Connecting to BrandMeister \(c.masterName) (\(c.host):\(c.openTerminal ? c.openTerminalPort : c.port)) as \(c.loginId)\(c.openTerminal ? " with the Open DMR Terminal Protocol" : "")")
        h.start()
    }

    private func disconnectDMRLocked() {
        guard let h = homebrew else { return }
        h.stop()
        homebrew = nil
        dmrBridge.reset()
        onEvent?(.dmrLink(state: .unlinked, master: settings.dmr.masterName))
    }

    private func modeChanged(from old: RadioMode) {
        log("Mode: \(settings.mode.rawValue)")
        radioQueue.removeAll()
        if settings.mode != .dstar { unlinkLocked(announce: false) }
        if settings.mode != .dmr { disconnectDMRLocked() }
        unlinkModeLocked()
        rebuildEngine()
        if radioUp {
            configureModem()
            startStatusPoll()
        }
    }

    // MARK: - YSF / P25 / NXDN

    public func linkMode(_ target: ModeTarget) {
        queue.async { self.linkModeLocked(target) }
    }

    public func unlinkMode() {
        queue.async { self.unlinkModeLocked() }
    }

    private func wireModes() {}

    /// One engine per mode, rebuilt when the mode or its identity settings change (it holds the callsign/IDs).
    private func rebuildEngine() {
        engine = nil
        guard let kind = settings.mode.engineKind else { return }
        let id = kind == .nxdn ? settings.nxdnId : settings.dmr.dmrId
        let nacOrRan: UInt32
        switch kind {
        case .p25: nacOrRan = settings.p25NAC
        case .nxdn: nacOrRan = settings.nxdnRAN
        case .m17: nacOrRan = settings.m17CAN
        case .ysf: nacOrRan = 0
        }
        engine = MMDVMEngine(kind: kind, callsign: settings.callsign, id: id, nacOrRan: nacOrRan)
        engine?.onLog = { [weak self] s in self?.log("MMDVMHost: \(s)") }
        engine?.onJSON = { [weak self] topic, kv in self?.statusJSON(topic, kv) }
        if engine == nil { log("Could not start the \(settings.mode.rawValue) engine") }
    }

    private func pumpEngine(_ e: MMDVMEngine) {
        e.clock(ms: 10)
        for p in e.popNetwork() {
            if p.count > 20 { lastTX = Date() }
            modeLink?.fromEngine(p)
        }
        // MMDVM-Host.cpp: take frames from the control while the modem has room (CModem::hasXXXSpace).
        while radioQueue.count < 3, let f = e.readModem() {
            if let frame = e.modemFrame(f) {
                radioQueue.append(frame)
                lastRX = Date()
            }
        }
    }

    private func linkModeLocked(_ t: ModeTarget) {
        unlinkModeLocked()
        guard !settings.callsign.isEmpty else {
            log("Set your callsign before linking.")
            onEvent?(.modeLink(target: t, state: .failed("no callsign set")))
            return
        }
        let cs = settings.callsign
        let link: ModeLink
        switch t.network {
        case .ysf: link = YSFLink(target: t, callsign: cs, queue: queue)
        case .fcs:
            let f = FCSLink(target: t, callsign: cs, queue: queue)
            f.id = settings.dmr.dmrId
            link = f
        case .p25: link = P25Link(target: t, callsign: cs, queue: queue)
        case .nxdn: link = NXDNLink(target: t, callsign: cs, queue: queue)
        case .m17:
            let m = M17Link(target: t, callsign: cs, queue: queue)
            m.onCommand = { [weak self] cmd in self?.queue.async { self?.m17Command(cmd) } }
            link = m
        }
        link.onState = { [weak self, weak link] st in
            guard let self, let link, self.modeLink === link else { return }
            self.onEvent?(.modeLink(target: t, state: st))
            if case .linked = st { self.log("Linked to \(t.network.rawValue) \(t.label)") }
        }
        link.onLog = { [weak self] s in self?.log(s) }
        link.onPacket = { [weak self] sent, b in
            guard let self, self.settings.trafficLog else { return }
            self.log("\(sent ? "→" : "←")\(t.network.rawValue) \(Text.hex(b))")
        }
        link.toEngine = { [weak self] b in self?.engine?.pushNetwork(b) }
        modeLink = link
        log("Linking to \(t.network.rawValue) \(t.label) (\(t.host):\(t.port))")
        switch link {
        case let l as YSFLink: l.begin()
        case let l as FCSLink: l.begin()
        case let l as P25Link: l.begin()
        case let l as NXDNLink: l.begin()
        case let l as M17Link: l.begin()
        default: break
        }
    }

    private func unlinkModeLocked() {
        guard let l = modeLink else { return }
        l.onState = nil
        l.stop()
        modeLink = nil
        onEvent?(.modeLink(target: nil, state: .unlinked))
    }

    /// Resolves an M17 reflector name ("M17-USA") to its address, for links requested from the radio (M17Gateway:
    /// destination "M17-USA C" links, "UNLINK" unlinks). Set by the app from its host list.
    public var resolveM17Reflector: ((String) -> ModeTarget?)?

    private func m17Command(_ cmd: M17Link.Command) {
        switch cmd {
        case .unlink:
            log("M17: unlink requested from the radio")
            unlinkModeLocked()
        case .link(let name, let module):
            guard var t = resolveM17Reflector?(name) else {
                log("M17: \(name) is not in the host list")
                return
            }
            t.module = module
            log("M17: link to \(t.label) requested from the radio")
            linkModeLocked(t)
        }
    }

    /// MMDVMHost publishes call start/end as JSON (YSFControl/P25Control/NXDNControl::writeJSON*).
    private func statusJSON(_ topic: String, _ kv: [String: String]) {
        guard let mode = RadioMode(rawValue: topic), let action = kv["action"] else { return }
        let fromRadio = kv["source"] == "rf"
        switch action {
        case "start", "late_entry":
            let src = kv["src_callsign"].map { $0.trimmingCharacters(in: .whitespaces) } ?? kv["src_id"] ?? ""
            let dst: String
            if let d = kv["dst_id"] {
                dst = (kv["group"] == "no" ? "ID " : "TG ") + d
            } else {
                dst = kv["dst_callsign"] ?? kv["reflector"] ?? ""
            }
            onEvent?(.modeCall(mode: mode, source: src, destination: dst.trimmingCharacters(in: .whitespaces), fromRadio: fromRadio))
        case "end", "lost", "rejected":
            onEvent?(.modeCallEnd(mode: mode, fromRadio: fromRadio))
        default:
            break
        }
    }

    // MARK: - Radio → network

    private func radioData(_ bytes: [UInt8]) {
        if settings.trafficLog { log("←radio \(Text.hex(bytes))") }
        for m in parser.feed(bytes) { handleRadio(m) }
    }

    private func handleRadio(_ m: MMDVM.Message) {
        switch m {
        case .version(let v):
            log("Radio: \(v.description) (protocol v\(v.protocolVersion), modes: \(v.effectiveModes.names.joined(separator: ", ")))")
            onEvent?(.radioVersion(v))
        case .status(let s):
            dstarSpace = Int(s.dstarSpace)
            dmrSpace = Int(s.dmrSpace2)
            switch settings.mode {
            case .ysf: modeSpace = Int(s.ysfSpace)
            case .p25: modeSpace = Int(s.p25Space)
            case .nxdn: modeSpace = Int(s.nxdnSpace)
            case .m17: modeSpace = Int(s.m17Space)
            default: break
            }
            lastStatusReply = Date()
            onEvent?(.radioSpace(dstarSpace))
        case .ack:
            break
        case .nak(let cmd, let reason):
            log(String(format: "Radio NAK for command 0x%02X, reason %d", cmd, reason))
        case .dstarHeader(let h):
            radioHeader(h)
        case .dstarData(let f):
            radioVoice(f)
        case .dstarLost:
            log("Radio: transmission lost")
            if txActive, canStream { finishTX() }
            onEvent?(.talker(call: "", suffix: "", ur: "", fromRadio: true))
        case .dstarEOT:
            if settings.confirmTX { confirmBurst() }
            if canStream { finishTX() }
            onEvent?(.talker(call: "", suffix: "", ur: "", fromRadio: true))
        case .other(let cmd, let payload) where cmd == MMDVM.Cmd.dmrData2.rawValue:
            guard settings.mode == .dmr, payload.count >= 34 else { return }
            dmrBridge.fromModem(control: payload[0], burst: Array(payload[1..<34]))
        case .other(let cmd, _) where cmd == MMDVM.Cmd.dmrLost2.rawValue:
            if settings.mode == .dmr { dmrBridge.modemLost() }
        case .other(let cmd, let payload) where engine != nil && MMDVMEngine.tag(forModemCommand: cmd) != nil:
            guard let engine, let tag = MMDVMEngine.tag(forModemCommand: cmd) else { return }
            let fits: Bool
            switch engine.kind {
            case .ysf: fits = cmd == 0x20 || cmd == 0x21
            case .p25: fits = cmd >= 0x30 && cmd <= 0x32
            case .nxdn: fits = cmd == 0x40 || cmd == 0x41
            case .m17: fits = cmd >= 0x45 && cmd <= 0x49 && cmd != 0x47
            }
            if fits { engine.writeModem([tag] + payload) }
        case .other(let cmd, _) where cmd == MMDVM.Cmd.dmrData1.rawValue || cmd == MMDVM.Cmd.dmrLost1.rawValue:
            break  // slot 1: duplex only
        case .other(let cmd, _):
            log(String(format: "Radio sent unsupported frame type 0x%02X", cmd))
        case .debug(let s):
            log("Radio debug: \(s)")
        }
    }

    private func radioHeader(_ h: DStarHeader) {
        radioCall = h.my
        radioSuffix = h.suffix
        radioSlow.reset()
        let ur = Text.pad(h.ur, 8)
        let urChars = Array(ur)
        onEvent?(.talker(call: h.myTrimmed, suffix: h.suffixTrimmed, ur: ur.trimmingCharacters(in: .whitespaces), fromRadio: true))
        canStream = true
        switch urChars[7] {
        case "I":
            canStream = false
            log("Radio requested link status")
            announceCurrentState()
        case "L":
            canStream = false
            let name = String(urChars[0..<6]).trimmingCharacters(in: .whitespaces)
            let module = urChars[6] == " " ? settings.moduleChar : urChars[6]
            log("Radio requested link to \(name) \(module)")
            unlinkLocked(announce: false)
            if let found = hosts.host(for: name) {
                linkLocked(makeTarget(name: name, module: module, kind: found.kind, host: found.host))
            } else {
                log("Unknown reflector \(name)")
            }
        case "U":
            canStream = false
            log("Radio requested unlink")
            unlinkLocked(announce: true)
        default:
            if !txActive || txSawVoice { beginTX() }
        }
    }

    private func beginTX() {
        txToken += 1
        txQueue.removeAll()
        txActive = true
        txSawVoice = false
        prebuffer.removeAll()
        let isDCS = client?.target.wire == .dcs
        prebuffering = isDCS && (transport?.isBluetooth ?? false) && settings.bluetoothPrebufferMs > 0
        guard let client else { return }
        let h = DStarHeader(rpt2: client.target.destination,
                            rpt1: Text.pad(settings.callsign, 7) + String(settings.moduleChar),
                            ur: "CQCQCQ", my: radioCall, suffix: radioSuffix)
        client.beginTX(header: h)
        if !radioCall.trimmingCharacters(in: .whitespaces).isEmpty {
            onEvent?(.heard(HeardEntry(call: radioCall.trimmingCharacters(in: .whitespaces),
                                       suffix: radioSuffix.trimmingCharacters(in: .whitespaces),
                                       via: client.target.destination, date: Date(), fromRadio: true)))
        }
    }

    private func radioVoice(_ f: [UInt8]) {
        for ev in radioSlow.feed(Array(f[9..<12])) {
            switch ev {
            case .message(let m):
                onEvent?(.message(m, fromRadio: true))
            case .gps(let line, let dprs):
                log("Radio GPS: \(line)")
                if dprs, let pkt = SlowDataDecoder.dprsPacket(line) {
                    if let p = SlowDataDecoder.position(fromAPRS: pkt) {
                        onEvent?(.position(lat: p.lat, lon: p.lon, raw: pkt))
                    }
                    // Forward at most one D-PRS packet per minute.
                    if settings.aprsEnabled, Date().timeIntervalSince(lastAPRS) >= 60 {
                        lastAPRS = Date()
                        aprs?.send(packet: pkt)
                    }
                }
            }
        }
        guard canStream, txActive else { return }
        txSawVoice = true
        if prebuffering {
            prebuffer.append(f)
            if prebuffer.count >= max(1, settings.bluetoothPrebufferMs / 20) { flushPrebuffer() }
        } else {
            enqueueTX(.voice(f))
        }
    }

    private func flushPrebuffer() {
        for f in prebuffer { enqueueTX(.voice(f)) }
        prebuffer.removeAll()
        prebuffering = false
    }

    private func finishTX() {
        guard txActive else { return }
        txActive = false
        txSawVoice = false
        flushPrebuffer()
        enqueueTX(.end)
    }

    private func enqueueTX(_ t: TxTask) {
        if txQueue.count >= 4000 { txQueue.removeFirst() }
        txQueue.append((txToken, t))
    }

    private func sendQueuedNetworkFrame() {
        guard !txQueue.isEmpty else { return }
        let item = txQueue.removeFirst()
        guard item.token == txToken, let client else { return }
        switch item.task {
        case .voice(let f):
            client.sendVoice(f)
            lastTX = Date()
        case .end:
            client.endTX()
        }
    }

    // MARK: - Reflector

    private func linkLocked(_ target: ReflectorTarget) {
        guard !settings.callsign.trimmingCharacters(in: .whitespaces).isEmpty else {
            log("Set your callsign before linking.")
            onEvent?(.link(target: target, state: .failed("no callsign set")))
            return
        }
        if client != nil { unlinkLocked(announce: false) }
        let c: ReflectorClient
        switch target.wire {
        case .dplus: c = DPlusClient(target: target, callsign: settings.callsign, gatewayModule: settings.moduleChar, queue: queue)
        case .dextra: c = DExtraClient(target: target, callsign: settings.callsign, gatewayModule: settings.moduleChar, queue: queue)
        case .dcs: c = DCSClient(target: target, callsign: settings.callsign, gatewayModule: settings.moduleChar, queue: queue)
        }
        c.onEvent = { [weak self, weak c] ev in
            guard let self, let c, self.client === c else { return }
            self.reflectorEvent(ev, from: c)
        }
        client = c
        log("Linking to \(target.destination) (\(target.host), \(target.wire.rawValue) port \(target.wire.port))")
        c.link()
    }

    private func unlinkLocked(announce say: Bool) {
        guard let c = client else { return }
        c.onEvent = nil
        c.unlink()
        client = nil
        if rxActive { endNetworkStream() }
        txQueue.removeAll()
        txActive = false
        let was = linkState
        linkState = .unlinked
        onEvent?(.link(target: nil, state: .unlinked))
        if say, was.isActive { announce(script: "@", text: "Not linked") }
    }

    private func reflectorEvent(_ ev: ReflectorEvent, from c: ReflectorClient) {
        switch ev {
        case .state(let st):
            let old = linkState
            linkState = st
            onEvent?(.link(target: c.target, state: st))
            let dest = c.target.destination
            switch st {
            case .linked where old != .linked:
                log("Linked to \(dest)")
                announce(script: "!" + dest, text: "Linked to \(dest)")
            case .linking where old == .unlinked || old == .linked:
                announce(script: "#" + dest, text: "Linking to \(dest)")
            case .refused(let why), .failed(let why):
                log("\(dest): \(why)")
                dropClient(c)
                announce(script: "@", text: "Not linked")
            case .unlinked where old.isActive:
                dropClient(c)
                announce(script: "@", text: "Not linked")
            default:
                break
            }
        case .streamStart(let h, _):
            startNetworkStream(h, target: c.target)
        case .voice(let s, let frame):
            networkVoice(seq: s, frame: frame)
        case .streamEnd:
            if rxActive { endNetworkStream() }
        case .log(let s):
            log(s)
        case .packet(let sent, let bytes):
            if settings.trafficLog { log("\(sent ? "→net" : "←net") \(Text.hex(bytes))") }
        }
    }

    /// The client gave up (refused, unresolvable host, logged out by the server): stop its socket and timers.
    private func dropClient(_ c: ReflectorClient) {
        c.onEvent = nil
        c.unlink()
        client = nil
        linkState = .unlinked
        if rxActive { endNetworkStream() }
    }

    // MARK: - Network → radio

    private func startNetworkStream(_ net: DStarHeader, target: ReflectorTarget) {
        cancelAnnouncement()
        if rxActive { toRadio(MMDVM.dstarEOT) }
        rxActive = true
        rxLastFrame = Date()
        seq.reset()
        netSlow.reset()
        onEvent?(.networkErrors(0))
        // MMDVM.makeDSTARHeaderMMDVM: RPT2 = reflector, RPT1 = gateway, UR = CQCQCQ; MY and suffix from the network.
        let h = DStarHeader(flags: net.flags, rpt2: target.destination,
                            rpt1: Text.pad(settings.callsign, 7) + String(settings.moduleChar),
                            ur: "CQCQCQ", my: net.my, suffix: net.suffix)
        toRadio(MMDVM.dstarHeader(h))
        onEvent?(.talker(call: net.myTrimmed, suffix: net.suffixTrimmed, ur: net.ur.trimmingCharacters(in: .whitespaces), fromRadio: false))
        if !net.myTrimmed.isEmpty {
            onEvent?(.heard(HeardEntry(call: net.myTrimmed, suffix: net.suffixTrimmed, via: target.destination, date: Date(), fromRadio: false)))
        }
    }

    private func networkVoice(seq s: Int, frame: [UInt8]) {
        guard rxActive else { return }
        rxLastFrame = Date()
        lastRX = rxLastFrame
        let before = seq.errors
        for f in seq.process(seq: s, frame: frame, fill: settings.fillLostFrames) {
            toRadio(MMDVM.dstarData(f))
        }
        if seq.errors != before { onEvent?(.networkErrors(seq.errors)) }
        for ev in netSlow.feed(Array(frame[9..<12])) {
            switch ev {
            case .message(let m): onEvent?(.message(m, fromRadio: false))
            case .gps(let line, _):
                if let pkt = SlowDataDecoder.dprsPacket(line), let p = SlowDataDecoder.position(fromAPRS: pkt) {
                    onEvent?(.position(lat: p.lat, lon: p.lon, raw: pkt))
                }
            }
        }
    }

    private func endNetworkStream() {
        rxActive = false
        toRadio(MMDVM.dstarEOT)
        onEvent?(.talker(call: "", suffix: "", ur: "", fromRadio: false))
    }

    // MARK: - Radio feedback

    /// MMDVM.beepBack: a short header + silence to the radio after you unkey, so it shows that the host heard you.
    private func confirmBurst() {
        let call = settings.callsign
        let h = DStarHeader(flags: [0x01, 0, 0], rpt2: Text.pad(call, 7) + String(settings.moduleChar),
                            rpt1: Text.pad(call, 7) + "G", ur: "CQCQCQ", my: call, suffix: "RLNK")
        toRadio(MMDVM.dstarHeader(h))
        toRadio(MMDVM.dstarData(DStarConst.nullFrameSync))
        for _ in 0..<20 { toRadio(MMDVM.dstarData(DStarConst.nullFrame)) }
        toRadio(MMDVM.dstarEOT)
    }

    private func announceCurrentState() {
        guard let c = client else { return announce(script: "@", text: "Not linked") }
        let d = c.target.destination
        switch linkState {
        case .linked: announce(script: "!" + d, text: "Linked to \(d)")
        case .linking, .authorizing: announce(script: "#" + d, text: "Linking to \(d)")
        default: announce(script: "@", text: "Not linked")
        }
    }

    /// playAMBEfiles.playString: wait 3 s (so it follows the confirmation / radio's own beep), skip if a network
    /// stream is playing, then send header + frames every 20 ms directly to the radio.
    private func announce(script: String, text: String) {
        guard settings.announcements, let announcer, radioUp, announceTimer == nil else { return }
        announceWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self, !self.rxActive, self.radioUp else { return }
            self.announceFrames = announcer.frames(for: script, text: text)
            guard !self.announceFrames.isEmpty else { return }
            self.radioQueue.removeAll()
            self.announceHeaderSent = false
            let t = DispatchSource.makeTimerSource(flags: .strict, queue: self.queue)
            t.schedule(deadline: .now(), repeating: .milliseconds(20), leeway: .milliseconds(1))
            t.setEventHandler { [weak self] in self?.announceTick() }
            t.resume()
            self.announceTimer = t
        }
        announceWork = w
        queue.asyncAfter(deadline: .now() + 3, execute: w)
    }

    private func announceTick() {
        if rxActive { return cancelAnnouncement() }
        if !announceHeaderSent {
            announceHeaderSent = true
            let call = settings.callsign
            let h = DStarHeader(flags: [0x40, 0, 0], rpt2: Text.pad(call, 7) + String(settings.moduleChar),
                                rpt1: Text.pad(call, 7) + "G", ur: "CQCQCQ", my: call, suffix: "RLNK")
            write(MMDVM.dstarHeader(h))
        }
        if announceFrames.isEmpty {
            write(MMDVM.dstarEOT)
            announceTimer?.cancel()
            announceTimer = nil
            return
        }
        write(MMDVM.dstarData(announceFrames.removeFirst()))
    }

    private func cancelAnnouncement() {
        announceWork?.cancel()
        announceWork = nil
        if let t = announceTimer {
            t.cancel()
            announceTimer = nil
            announceFrames.removeAll()
            write(MMDVM.dstarEOT)
        }
    }

    // MARK: - APRS

    private func restartAPRS() {
        aprs?.disconnect()
        aprs = nil
        guard settings.aprsEnabled, !settings.callsign.isEmpty else { return }
        let a = APRSClient(host: settings.aprsServer, port: settings.aprsPort, callsign: settings.callsign, queue: queue)
        a.onLog = { [weak self] s in self?.log(s) }
        aprs = a
        a.connect()
    }

    private func log(_ s: String) {
        onEvent?(.log(s))
    }
}

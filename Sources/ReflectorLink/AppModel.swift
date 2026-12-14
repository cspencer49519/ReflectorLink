import DStarCore
import Foundation
import Observation

enum RadioChoice: Codable, Hashable {
    case serial(path: String)
    case bluetooth(address: String, name: String)

    var label: String {
        switch self {
        case .serial(let p): return (p as NSString).lastPathComponent
        case .bluetooth(_, let n): return n
        }
    }
}

struct LogLine: Identifiable {
    let id = UUID()
    let date: Date
    let text: String
}

struct Talker: Equatable {
    var call = ""
    var suffix = ""
    var ur = ""
    var fromRadio = false
    var since = Date()
    var isEmpty: Bool { call.isEmpty }
}

@MainActor @Observable
final class AppModel {
    // Persisted
    var settings: GatewaySettings { didSet { saveSettings(); gateway.update(settings: settings) } }
    var radioChoice: RadioChoice? { didSet { save(radioChoice, "radioChoice") } }
    var raiseDTR = true { didSet { UserDefaults.standard.set(raiseDTR, forKey: "raiseDTR") } }
    var lookupNames = true { didSet { UserDefaults.standard.set(lookupNames, forKey: "lookupNames") } }
    var favorites: [String] { didSet { save(favorites, "favorites") } }
    var selectedKind: ReflectorKind { didSet { UserDefaults.standard.set(selectedKind.rawValue, forKey: "selectedKind") } }
    var selectedName: String { didSet { UserDefaults.standard.set(selectedName, forKey: "selectedName") } }
    var selectedModule: String { didSet { UserDefaults.standard.set(selectedModule, forKey: "selectedModule") } }

    // Live state
    var serialPorts: [SerialPortInfo] = []
    var bluetoothDevices: [BluetoothDeviceInfo] = []
    var radioState: TransportState = .idle
    var radioVersion: MMDVM.VersionInfo?
    var radioSpace = 0
    var linkTarget: ReflectorTarget?
    var linkState: LinkState = .unlinked
    var talker = Talker()
    var qso: QSOState = .listening
    var message = ""
    var messageFromRadio = false
    var position: (lat: Double, lon: Double)?
    var heard: [HeardEntry] = []
    var names: [String: String] = [:]
    var networkErrors = 0
    var dmrLinkState: LinkState = .unlinked
    var modeLinkState: LinkState = .unlinked
    var modeTarget: ModeTarget?
    let modeHosts = ModeHostList(cacheURL: AppModel.supportDir.appendingPathComponent("mode_hosts.json"))
    private(set) var modeEntries: [ModeNetwork: [ModeHostEntry]] = [:]
    var refreshingModeHosts = false
    /// YSF mode links to a YSF reflector or an FCS room.
    var ysfNetwork: ModeNetwork = ModeNetwork(rawValue: UserDefaults.standard.string(forKey: "ysfNetwork") ?? "") ?? .ysf {
        didSet { UserDefaults.standard.set(ysfNetwork.rawValue, forKey: "ysfNetwork") }
    }
    var modeSelection: [String: String] = (UserDefaults.standard.dictionary(forKey: "modeSelection") as? [String: String]) ?? [:] {
        didSet { UserDefaults.standard.set(modeSelection, forKey: "modeSelection") }
    }

    /// The network the current mode links to.
    var currentModeNetwork: ModeNetwork? {
        switch settings.mode {
        case .ysf: return ysfNetwork
        case .p25: return .p25
        case .nxdn: return .nxdn
        case .m17: return .m17
        default: return nil
        }
    }

    func modemSupports(_ mode: RadioMode) -> Bool {
        radioVersion.map { $0.effectiveModes.contains(mode.modemBit) } ?? true
    }
    var bmMasters: [BMMaster] = BMMasters.cached()
    /// Hotspot password (Keychain-backed).
    var dmrPassword: String = Keychain.read("hotspot") ?? "" {
        didSet {
            Keychain.write("hotspot", dmrPassword)
            gateway.setDMRPassword(dmrPassword)
        }
    }

    var modemSupportsDMR: Bool { modemSupports(.dmr) }
    var dmrTalkerId: UInt32 = 0
    /// DMR ID → callsign (radioid.net).
    var dmrCalls: [UInt32: String] = [:]
    var log: [LogLine] = []
    var refreshingHosts = false
    var hostsUpdated: Date?
    private(set) var reflectorNames: [ReflectorKind: [String]] = [:]

    let gateway: Gateway
    let hosts: HostList
    private var radioWanted = false

    nonisolated static var supportDir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ReflectorLink", isDirectory: true)
    }

    init() {
        let d = UserDefaults.standard
        var s = GatewaySettings()
        if let data = d.data(forKey: "settings"), let saved = try? JSONDecoder().decode(GatewaySettings.self, from: data) { s = saved }
        settings = s
        radioChoice = AppModel.load("radioChoice")
        raiseDTR = d.object(forKey: "raiseDTR") as? Bool ?? true
        lookupNames = d.object(forKey: "lookupNames") as? Bool ?? true
        favorites = AppModel.load("favorites") ?? ["XLX007 B", "XLX076 B", "REF001 C"]
        selectedKind = ReflectorKind(rawValue: d.string(forKey: "selectedKind") ?? "") ?? .xlx
        selectedName = d.string(forKey: "selectedName") ?? "XLX007"
        selectedModule = d.string(forKey: "selectedModule") ?? "B"

        hosts = HostList(cacheURL: AppModel.supportDir.appendingPathComponent("hosts.json"))
        gateway = Gateway(settings: s, hosts: hosts, announcerData: AppModel.announcerData())
        gateway.onEvent = { [weak self] ev in
            Task { @MainActor in self?.handle(ev) }
        }
        gateway.setDMRPassword(dmrPassword)
        // M17Gateway-style links requested from the radio ("M17-USA C" as destination).
        let modeHosts = self.modeHosts
        gateway.resolveM17Reflector = { name in
            modeHosts.entries(.m17).first { $0.id.caseInsensitiveCompare(name) == .orderedSame }?.target(.m17)
        }
        reloadNames()
        refreshDevices()
        if bmMasters.isEmpty { Task { await refreshMasters() } }
        reloadModeEntries()
        if modeHosts.isEmpty { Task { await refreshModeHosts() } }
        if hosts.isEmpty || (hosts.updated.map { Date().timeIntervalSince($0) > 86_400 } ?? true) {
            Task { await refreshHosts() }
        }
    }

    private static func announcerData() -> Data? {
        if let u = Bundle.main.url(forResource: "en_us", withExtension: "ambe"), let d = try? Data(contentsOf: u) { return d }
        return try? Data(contentsOf: supportDir.appendingPathComponent("en_us.ambe"))
    }

    // MARK: Radio

    var radioConnected: Bool { radioState == .connected }
    var radioActive: Bool { radioWanted }

    func refreshDevices() {
        serialPorts = SerialPorts.list()
        bluetoothDevices = BluetoothDevices.paired()
        if radioChoice == nil {
            if let k = serialPorts.first(where: \.isKenwood) { radioChoice = .serial(path: k.path) }
            else if let b = bluetoothDevices.first(where: \.isKenwood) { radioChoice = .bluetooth(address: b.address, name: b.name) }
        }
    }

    func connectRadio() {
        guard let choice = radioChoice else { return }
        radioWanted = true
        radioVersion = nil
        switch choice {
        case .serial(let path): gateway.attachRadio(SerialPortTransport(path: path, assertDTR: raiseDTR))
        case .bluetooth(let a, let n): gateway.attachRadio(BluetoothTransport(address: a, name: n))
        }
    }

    func disconnectRadio() {
        radioWanted = false
        gateway.detachRadio()
    }

    // MARK: Reflector

    func reloadNames() {
        var m: [ReflectorKind: [String]] = [:]
        for k in ReflectorKind.allCases { m[k] = hosts.names(k) }
        reflectorNames = m
        hostsUpdated = hosts.updated
    }

    func refreshHosts() async {
        refreshingHosts = true
        let errors = await hosts.refresh()
        for e in errors { append("Host list: \(e)") }
        reloadNames()
        refreshingHosts = false
    }

    func linkSelected() {
        normalizeSelection()
        guard let m = selectedModule.first else { return }
        gateway.link(name: selectedName, module: m)
    }

    /// Accepts "REF001-E", "REF001 E", "ref001e" typed in the reflector field: splits off the module letter.
    func normalizeSelection() {
        var t = selectedName.uppercased().filter { $0.isLetter || $0.isNumber }
        if t.count == 7, let m = t.last, m.isLetter {
            selectedModule = String(m)
            t.removeLast()
        }
        selectedName = t
        if let k = ReflectorKind.from(name: t), k != selectedKind { selectedKind = k }
    }

    func setCallsign(_ s: String) {
        settings.callsign = String(s.uppercased().filter { $0.isLetter || $0.isNumber }.prefix(8))
    }

    /// "XLX007 B" or "XLX007B".
    func link(favorite: String) {
        let t = favorite.uppercased().replacingOccurrences(of: " ", with: "")
        guard t.count >= 7, let m = t.last else { return }
        let name = String(t.dropLast())
        if let k = ReflectorKind.from(name: name) { selectedKind = k }
        selectedName = name
        selectedModule = String(m)
        gateway.link(name: name, module: m)
    }

    func unlink() { gateway.unlink() }

    // MARK: DMR

    func refreshMasters() async {
        do { bmMasters = try await BMMasters.fetch() } catch { append("BrandMeister master list: \(error.localizedDescription)") }
    }

    func selectMaster(_ m: BMMaster) {
        settings.dmr.masterName = "BM \(m.id)"
        settings.dmr.host = m.address
        settings.dmr.port = 62031
    }

    func connectDMR() {
        if settings.dmr.callsign.isEmpty { settings.dmr.callsign = settings.callsign }
        gateway.connectDMR()
    }

    func disconnectDMR() { gateway.disconnectDMR() }

    // MARK: YSF / FCS / P25 / NXDN

    func reloadModeEntries() {
        var m: [ModeNetwork: [ModeHostEntry]] = [:]
        for n in ModeNetwork.allCases { m[n] = modeHosts.entries(n) }
        modeEntries = m
    }

    func refreshModeHosts() async {
        refreshingModeHosts = true
        for e in await modeHosts.refresh() { append("Host list: \(e)") }
        reloadModeEntries()
        refreshingModeHosts = false
    }

    func selectedEntry(_ n: ModeNetwork) -> ModeHostEntry? {
        guard let id = modeSelection[n.rawValue] else { return nil }
        return modeEntries[n]?.first { $0.id == id }
    }

    /// M17 reflector module to link to.
    var m17Module: String = UserDefaults.standard.string(forKey: "m17Module") ?? "A" {
        didSet { UserDefaults.standard.set(m17Module, forKey: "m17Module") }
    }

    func linkMode() {
        guard let n = currentModeNetwork, let e = selectedEntry(n) else { return }
        var t = e.target(n)
        if n == .m17 { t.module = m17Module }
        gateway.linkMode(t)
    }

    func unlinkMode() { gateway.unlinkMode() }

    var selectedFavoriteKey: String { Text.pad(selectedName, 7) + selectedModule }

    func toggleFavorite(_ key: String) {
        if let i = favorites.firstIndex(of: key) { favorites.remove(at: i) } else { favorites.append(key) }
    }

    // MARK: Events

    private func handle(_ ev: GatewayEvent) {
        switch ev {
        case .radioState(let s):
            radioState = s
            if case .idle = s { radioSpace = 0 }
        case .radioVersion(let v):
            radioVersion = v
        case .radioSpace(let n):
            radioSpace = n
        case .link(let t, let s):
            linkState = s
            if let t { linkTarget = t } else if case .unlinked = s { linkTarget = nil }
        case .talker(let call, let suffix, let ur, let fromRadio):
            if call.isEmpty {
                if talker.fromRadio == fromRadio { talker = Talker() }
            } else {
                talker = Talker(call: call, suffix: suffix, ur: ur, fromRadio: fromRadio, since: Date())
            }
        case .qso(let q):
            qso = q
        case .message(let m, let fromRadio):
            message = m.trimmingCharacters(in: .whitespaces)
            messageFromRadio = fromRadio
        case .position(let lat, let lon, _):
            position = (lat, lon)
        case .heard(let e):
            heard.removeAll { $0.call == e.call && $0.fromRadio == e.fromRadio }
            heard.insert(e, at: 0)
            if heard.count > 50 { heard.removeLast(heard.count - 50) }
            if lookupNames, !e.fromRadio { Task { await lookupName(e.call) } }
        case .networkErrors(let n):
            networkErrors = n
        case .log(let s):
            append(s)
        case .dmrLink(let st, _):
            dmrLinkState = st
        case .dmrCall(let src, let dst, let group, let fromRadio):
            let call = dmrCallsign(src)
            talker = Talker(call: call, suffix: "", ur: (group ? "TG " : "") + String(dst), fromRadio: fromRadio, since: Date())
            dmrTalkerId = src
            let e = HeardEntry(call: call, suffix: "", via: (group ? "TG " : "ID ") + String(dst), date: Date(), fromRadio: fromRadio)
            heard.removeAll { $0.call == e.call && $0.fromRadio == fromRadio }
            heard.insert(e, at: 0)
            if heard.count > 50 { heard.removeLast(heard.count - 50) }
            if lookupNames { Task { await lookupDMRId(src) } }
        case .dmrCallEnd(let fromRadio, _, let lost):
            if talker.fromRadio == fromRadio { talker = Talker() }
            if !fromRadio { networkErrors = lost }
        case .modeLink(let target, let st):
            modeLinkState = st
            if let target { modeTarget = target } else if case .unlinked = st { modeTarget = nil }
        case .modeCall(let mode, let source, let destination, let fromRadio):
            var call = source
            if mode != .ysf, let id = UInt32(source) {
                call = dmrCallsign(id)
                if lookupNames, mode == .p25 { Task { await lookupDMRId(id) } }
            }
            talker = Talker(call: call, suffix: "", ur: destination, fromRadio: fromRadio, since: Date())
            let via = destination.isEmpty ? (modeTarget?.label ?? mode.rawValue) : destination
            let e = HeardEntry(call: call, suffix: "", via: via, date: Date(), fromRadio: fromRadio)
            heard.removeAll { $0.call == e.call && $0.fromRadio == fromRadio }
            heard.insert(e, at: 0)
            if heard.count > 50 { heard.removeLast(heard.count - 50) }
            if lookupNames, mode == .ysf || mode == .m17, !fromRadio { Task { await lookupName(call) } }
        case .modeCallEnd(_, let fromRadio):
            if talker.fromRadio == fromRadio { talker = Talker() }
        }
    }

    func append(_ s: String) {
        log.append(LogLine(date: Date(), text: s))
        if log.count > 3000 { log.removeFirst(log.count - 3000) }
    }

    func clearLog() { log.removeAll() }

    /// radioid.net callsign lookup.
    func lookupName(_ call: String) async {
        let base = call.split(separator: "/").first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? call
        guard names[base] == nil, !base.isEmpty,
              let url = URL(string: "https://radioid.net/api/dmr/user/?callsign=\(base.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? base)")
        else { return }
        names[base] = ""
        struct R: Decodable { struct U: Decodable { var fname: String?; var surname: String?; var city: String?; var country: String? }; var results: [U]? }
        guard let (data, _) = try? await URLSession.shared.data(from: url),
              let r = try? JSONDecoder().decode(R.self, from: data), let u = r.results?.first else { return }
        let who = [u.fname, u.surname].compactMap { $0 }.joined(separator: " ")
        let whereFrom = [u.city, u.country].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
        names[base] = [who, whereFrom].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    func dmrCallsign(_ id: UInt32) -> String { dmrCalls[id].flatMap { $0.isEmpty ? nil : $0 } ?? String(id) }

    /// radioid.net lookup by DMR ID: callsign + name.
    func lookupDMRId(_ id: UInt32) async {
        guard dmrCalls[id] == nil, let url = URL(string: "https://radioid.net/api/dmr/user/?id=\(id)") else { return }
        dmrCalls[id] = ""
        struct R: Decodable { struct U: Decodable { var callsign: String?; var fname: String?; var surname: String?; var city: String?; var country: String? }; var results: [U]? }
        guard let (data, _) = try? await URLSession.shared.data(from: url),
              let r = try? JSONDecoder().decode(R.self, from: data), let u = r.results?.first, let cs = u.callsign else { return }
        dmrCalls[id] = cs
        let who = [u.fname, u.surname].compactMap { $0 }.joined(separator: " ")
        let whereFrom = [u.city, u.country].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
        names[cs] = [who, whereFrom].filter { !$0.isEmpty }.joined(separator: " · ")
        for i in heard.indices where heard[i].call == String(id) { heard[i].call = cs }
        if talker.call == String(id) { talker.call = cs }
    }

    func name(for call: String) -> String? {
        let base = call.split(separator: "/").first.map(String.init) ?? call
        let n = names[base]
        return (n?.isEmpty ?? true) ? nil : n
    }

    // MARK: Persistence

    private func saveSettings() {
        if let d = try? JSONEncoder().encode(settings) { UserDefaults.standard.set(d, forKey: "settings") }
    }

    private func save<T: Encodable>(_ v: T?, _ key: String) {
        guard let v, let d = try? JSONEncoder().encode(v) else { UserDefaults.standard.removeObject(forKey: key); return }
        UserDefaults.standard.set(d, forKey: key)
    }

    private static func load<T: Decodable>(_ key: String) -> T? {
        guard let d = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(T.self, from: d)
    }
}

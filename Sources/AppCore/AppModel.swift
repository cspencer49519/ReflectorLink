import DStarCore
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Observation

/// Paired Bluetooth devices and their SPP transport: IOBluetooth on macOS, sockets elsewhere.
package protocol BluetoothSupport {
    func paired() -> [BluetoothDeviceInfo]
    func transport(address: String, name: String) -> RadioTransport
}

#if !os(macOS)
/// BlueZ RFCOMM (Linux) or AF_BTH (Windows) sockets.
package struct SocketBluetooth: BluetoothSupport {
    package init() {}
    package func paired() -> [BluetoothDeviceInfo] { BluetoothDevices.paired() }
    package func transport(address: String, name: String) -> RadioTransport {
        BluetoothSocketTransport(address: address, name: name)
    }
}
#endif

package enum RadioChoice: Codable, Hashable {
    case serial(path: String)
    case bluetooth(address: String, name: String)

    package var label: String {
        switch self {
        case .serial(let p): return (p as NSString).lastPathComponent
        case .bluetooth(_, let n): return n
        }
    }
}

package struct LogLine: Identifiable {
    package let id = UUID()
    package let date: Date
    package let text: String
}

package struct Talker: Equatable {
    package var call = ""
    package var suffix = ""
    package var ur = ""
    package var fromRadio = false
    package var since = Date()
    package var isEmpty: Bool { call.isEmpty }
}

@MainActor @Observable
package final class AppModel {
    // Persisted
    package var settings: GatewaySettings { didSet { saveSettings(); gateway.update(settings: settings) } }
    package var radioChoice: RadioChoice? { didSet { save(radioChoice, "radioChoice") } }
    package var raiseDTR = true { didSet { UserDefaults.standard.set(raiseDTR, forKey: "raiseDTR") } }
    package var lookupNames = true { didSet { UserDefaults.standard.set(lookupNames, forKey: "lookupNames") } }
    package var favorites: [String] { didSet { save(favorites, "favorites") } }
    package var selectedKind: ReflectorKind { didSet { UserDefaults.standard.set(selectedKind.rawValue, forKey: "selectedKind") } }
    package var selectedName: String { didSet { UserDefaults.standard.set(selectedName, forKey: "selectedName") } }
    package var selectedModule: String { didSet { UserDefaults.standard.set(selectedModule, forKey: "selectedModule") } }

    // Live state
    package var serialPorts: [SerialPortInfo] = []
    package var bluetoothDevices: [BluetoothDeviceInfo] = []
    package var radioState: TransportState = .idle
    package var radioVersion: MMDVM.VersionInfo?
    package var radioSpace = 0
    package var linkTarget: ReflectorTarget?
    package var linkState: LinkState = .unlinked
    package var talker = Talker()
    package var qso: QSOState = .listening
    package var message = ""
    package var messageFromRadio = false
    package var position: (lat: Double, lon: Double)?
    package var heard: [HeardEntry] = []
    package var names: [String: String] = [:]
    package var networkErrors = 0
    package var dmrLinkState: LinkState = .unlinked
    package var modeLinkState: LinkState = .unlinked
    package var modeTarget: ModeTarget?
    package let modeHosts = ModeHostList(cacheURL: AppModel.supportDir.appendingPathComponent("mode_hosts.json"),
                                         customURL: AppModel.supportDir.appendingPathComponent("custom_hosts.json"))
    package private(set) var modeEntries: [ModeNetwork: [ModeHostEntry]] = [:]
    package var refreshingModeHosts = false
    /// YSF mode links to a YSF reflector or an FCS room.
    package var ysfNetwork: ModeNetwork = ModeNetwork(rawValue: UserDefaults.standard.string(forKey: "ysfNetwork") ?? "") ?? .ysf {
        didSet { UserDefaults.standard.set(ysfNetwork.rawValue, forKey: "ysfNetwork") }
    }
    package var modeSelection: [String: String] = (UserDefaults.standard.dictionary(forKey: "modeSelection") as? [String: String]) ?? [:] {
        didSet { UserDefaults.standard.set(modeSelection, forKey: "modeSelection") }
    }

    /// The network the current mode links to.
    package var currentModeNetwork: ModeNetwork? {
        switch settings.mode {
        case .ysf: return ysfNetwork
        case .p25: return .p25
        case .nxdn: return .nxdn
        case .m17: return .m17
        default: return nil
        }
    }

    package func modemSupports(_ mode: RadioMode) -> Bool {
        radioVersion.map { $0.effectiveModes.contains(mode.modemBit) } ?? true
    }
    package var bmMasters: [BMMaster] = BMMasters.cached()
    /// Hotspot password (Keychain-backed).
    package var dmrPassword: String = SecretStore.read("hotspot") ?? "" {
        didSet {
            SecretStore.write("hotspot", dmrPassword)
            gateway.setDMRPassword(dmrPassword)
        }
    }

    package var modemSupportsDMR: Bool { modemSupports(.dmr) }
    package var dmrTalkerId: UInt32 = 0
    /// DMR ID → callsign (radioid.net).
    package var dmrCalls: [UInt32: String] = [:]
    package var log: [LogLine] = []
    /// The log on disk (see `LogFile.defaultDirectory`).
    package let logFile = LogFile()
    package var refreshingHosts = false
    package var hostsUpdated: Date?
    package private(set) var reflectorNames: [ReflectorKind: [String]] = [:]

    package let gateway: Gateway
    package let hosts: HostList
    private var radioWanted = false
    private let bluetooth: BluetoothSupport?

    package nonisolated static var supportDir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ReflectorLink", isDirectory: true)
    }

    package init(bluetooth: BluetoothSupport?) {
        self.bluetooth = bluetooth
        logFile.write(LogFile.sessionBanner)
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
        // Linux and Windows: next to the executable, or in ../share/reflectorlink (an installed Linux tree).
        if let exe = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent() {
            for u in [exe.appendingPathComponent("en_us.ambe"),
                      exe.deletingLastPathComponent().appendingPathComponent("share/reflectorlink/en_us.ambe")] {
                if let d = try? Data(contentsOf: u) { return d }
            }
        }
        return try? Data(contentsOf: supportDir.appendingPathComponent("en_us.ambe"))
    }

    // MARK: Radio

    package var radioConnected: Bool { radioState == .connected }
    package var radioActive: Bool { radioWanted }

    package func refreshDevices() {
        serialPorts = SerialPorts.list()
        bluetoothDevices = bluetooth?.paired() ?? []
        if radioChoice == nil {
            if let k = serialPorts.first(where: \.isKenwood) { radioChoice = .serial(path: k.path) }
            else if let b = bluetoothDevices.first(where: \.isKenwood) { radioChoice = .bluetooth(address: b.address, name: b.name) }
        }
    }

    package func connectRadio() {
        guard let choice = radioChoice else { return }
        radioWanted = true
        radioVersion = nil
        switch choice {
        case .serial(let path):
            let bt = serialPorts.first { $0.path == path }.map(\.isBluetooth)
            gateway.attachRadio(SerialPortTransport(path: path, assertDTR: raiseDTR, bluetooth: bt == true ? true : nil))
        case .bluetooth(let a, let n):
            guard let bluetooth else { radioWanted = false; return }
            gateway.attachRadio(bluetooth.transport(address: a, name: n))
        }
    }

    package func disconnectRadio() {
        radioWanted = false
        gateway.detachRadio()
    }

    // MARK: Reflector

    package func reloadNames() {
        var m: [ReflectorKind: [String]] = [:]
        for k in ReflectorKind.allCases { m[k] = hosts.names(k) }
        reflectorNames = m
        hostsUpdated = hosts.updated
    }

    package func refreshHosts() async {
        refreshingHosts = true
        let errors = await hosts.refresh()
        for e in errors { append("Host list: \(e)") }
        reloadNames()
        refreshingHosts = false
    }

    package func linkSelected() {
        normalizeSelection()
        guard let m = selectedModule.first else { return }
        gateway.link(name: selectedName, module: m)
    }

    /// Accepts "REF001-E", "REF001 E", "ref001e" typed in the reflector field: splits off the module letter.
    package func normalizeSelection() {
        var t = selectedName.uppercased().filter { $0.isLetter || $0.isNumber }
        if t.count == 7, let m = t.last, m.isLetter {
            selectedModule = String(m)
            t.removeLast()
        }
        selectedName = t
        if let k = ReflectorKind.from(name: t), k != selectedKind { selectedKind = k }
    }

    package func setCallsign(_ s: String) {
        settings.callsign = String(s.uppercased().filter { $0.isLetter || $0.isNumber }.prefix(8))
    }

    /// "XLX007 B" or "XLX007B".
    package func link(favorite: String) {
        let t = favorite.uppercased().replacingOccurrences(of: " ", with: "")
        guard t.count >= 7, let m = t.last else { return }
        let name = String(t.dropLast())
        if let k = ReflectorKind.from(name: name) { selectedKind = k }
        selectedName = name
        selectedModule = String(m)
        gateway.link(name: name, module: m)
    }

    package func unlink() { gateway.unlink() }

    // MARK: DMR

    package func refreshMasters() async {
        do { bmMasters = try await BMMasters.fetch() } catch { append("BrandMeister master list: \(error.localizedDescription)") }
    }

    package func selectMaster(_ m: BMMaster) {
        settings.dmr.masterName = "BM \(m.id)"
        settings.dmr.host = m.address
        settings.dmr.port = 62031
    }

    package func connectDMR() {
        if settings.dmr.callsign.isEmpty { settings.dmr.callsign = settings.callsign }
        gateway.connectDMR()
    }

    package func disconnectDMR() { gateway.disconnectDMR() }

    // MARK: YSF / FCS / P25 / NXDN

    package func reloadModeEntries() {
        var m: [ModeNetwork: [ModeHostEntry]] = [:]
        for n in ModeNetwork.allCases { m[n] = modeHosts.entries(n) }
        modeEntries = m
    }

    package func refreshModeHosts() async {
        refreshingModeHosts = true
        for e in await modeHosts.refresh() { append("Host list: \(e)") }
        reloadModeEntries()
        refreshingModeHosts = false
    }

    /// Adds a host typed as "ID host port [name]" to the current network and selects it; returns an error to show.
    @discardableResult
    package func addCustomHost(_ line: String) -> String? {
        guard let n = currentModeNetwork else { return "Pick YSF, P25, NXDN or M17 first" }
        do {
            let e = try ModeHostList.parseCustom(line, network: n)
            modeHosts.addCustom(e, n)
            reloadModeEntries()
            modeSelection[n.rawValue] = e.id
            append("Custom \(n.rawValue) host \(e.label): \(e.host):\(e.port)")
            return nil
        } catch {
            return "\(error)"
        }
    }

    /// The selected entry when it is a custom host (so it can be removed).
    package var selectedCustomHost: ModeHostEntry? {
        guard let n = currentModeNetwork, let e = selectedEntry(n), modeHosts.isCustom(id: e.id, n) else { return nil }
        return e
    }

    package func removeSelectedCustomHost() {
        guard let n = currentModeNetwork, let e = selectedCustomHost else { return }
        modeHosts.removeCustom(id: e.id, n)
        reloadModeEntries()
        if selectedEntry(n) == nil { modeSelection[n.rawValue] = nil }
        append("Removed custom \(n.rawValue) host \(e.label)")
    }

    package func selectedEntry(_ n: ModeNetwork) -> ModeHostEntry? {
        guard let id = modeSelection[n.rawValue] else { return nil }
        return modeEntries[n]?.first { $0.id == id }
    }

    /// M17 reflector module to link to.
    package var m17Module: String = UserDefaults.standard.string(forKey: "m17Module") ?? "A" {
        didSet { UserDefaults.standard.set(m17Module, forKey: "m17Module") }
    }

    package func linkMode() {
        guard let n = currentModeNetwork, let e = selectedEntry(n) else { return }
        var t = e.target(n)
        if n == .m17 { t.module = m17Module }
        gateway.linkMode(t)
    }

    package func unlinkMode() { gateway.unlinkMode() }

    package var selectedFavoriteKey: String { Text.pad(selectedName, 7) + selectedModule }

    package func toggleFavorite(_ key: String) {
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

    package func append(_ s: String) {
        let line = LogLine(date: Date(), text: s)
        log.append(line)
        logFile.write(s, at: line.date)
        if log.count > 3000 { log.removeFirst(log.count - 3000) }
    }

    /// Clears the Log tab; the file on disk keeps everything.
    package func clearLog() { log.removeAll() }

    /// The log folder as the OS writes paths ("C:\Users\…" on Windows).
    package var logFolderText: String {
        logFile.directory.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? logFile.directory.path
    }

    /// radioid.net callsign lookup.
    package func lookupName(_ call: String) async {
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

    package func dmrCallsign(_ id: UInt32) -> String { dmrCalls[id].flatMap { $0.isEmpty ? nil : $0 } ?? String(id) }

    /// radioid.net lookup by DMR ID: callsign + name.
    package func lookupDMRId(_ id: UInt32) async {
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

    package func name(for call: String) -> String? {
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

extension TransportState {
    package var label: String {
        switch self {
        case .idle: return "Not connected"
        case .connecting: return "Connecting…"
        case .connected: return "Connected"
        case .disconnected(let why): return why.map { "Disconnected: \($0)" } ?? "Disconnected"
        }
    }
}

import DStarCore
import Foundation

/// How a state is coloured in every front end: green, orange, red or neutral.
package enum Tone: Sendable, Equatable {
    case on, busy, alert, off
}

extension LinkState {
    package var tone: Tone { self == .linked ? .on : (isActive ? .busy : .off) }
}

/// Shared texts and derived values for the GTK and Win32 front ends (the SwiftUI views compute their own).
extension AppModel {
    /// Header pills: radio, link, QSO state.
    package var statusPills: [(text: String, tone: Tone)] {
        var p: [(text: String, tone: Tone)] = [(radioConnected ? "Radio" : "No radio", radioConnected ? .on : .off)]
        switch settings.mode {
        case .dmr:
            p.append((dmrLinkState == .linked ? settings.dmr.masterName : "BrandMeister off", dmrLinkState.tone))
        case .dstar:
            p.append((linkTarget?.destination.trimmingCharacters(in: .whitespaces) ?? "Unlinked", linkState.tone))
        case .ysf, .p25, .nxdn, .m17:
            p.append((modeTarget.map { "\($0.network.rawValue) \($0.label)" } ?? "Unlinked", modeLinkState.tone))
        }
        p.append((qso.rawValue.uppercased(), qso == .rx ? .on : (qso == .tx ? .alert : .off)))
        return p
    }

    /// The link state of the current mode.
    package var currentLinkState: LinkState {
        switch settings.mode {
        case .dstar: return linkState
        case .dmr: return dmrLinkState
        case .ysf, .p25, .nxdn, .m17: return modeLinkState
        }
    }

    package var modemWarning: String? {
        modemSupports(settings.mode) ? nil
            : "This modem doesn't report \(settings.mode.rawValue), so this traffic can't reach the radio yet."
    }

    package static let modemHelp = "Waiting for the modem to answer. On the TH-D74 (OpenD74) set menu 997 to MMDVM Terminal; on the TH-D75 turn on Reflector TERM mode."

    package var modeCardTitle: String {
        switch settings.mode {
        case .dstar: return "Reflector"
        case .dmr: return "BrandMeister"
        case .ysf: return "System Fusion"
        case .p25: return "P25"
        case .nxdn: return "NXDN"
        case .m17: return "M17"
        }
    }

    // MARK: Now playing

    package var nowPlayingTitle: String { talker.isEmpty ? (currentLinkState == .linked ? "Listening" : "Idle") : talker.call }

    package var nowPlayingDetail: String {
        var parts: [String] = []
        if !talker.isEmpty {
            parts.append(talker.fromRadio ? "↑ Transmitting" : "↓ Receiving")
            if !talker.ur.isEmpty && talker.fromRadio { parts.append("UR \(talker.ur)") }
        }
        if networkErrors > 0 { parts.append("⚠ \(networkErrors) lost frames") }
        return parts.joined(separator: "   ")
    }

    package var nowPlayingExtras: String {
        var parts: [String] = []
        if !message.isEmpty { parts.append(message) }
        if let p = position { parts.append(String(format: "%.4f, %.4f", p.lat, p.lon)) }
        return parts.joined(separator: "\n")
    }

    // MARK: Radio

    /// The port picker: "Choose…", serial ports, then paired Bluetooth devices.
    package var radioChoices: [(label: String, choice: RadioChoice?)] {
        var out: [(label: String, choice: RadioChoice?)] = [("Choose…", nil)]
        for p in serialPorts { out.append((p.label, .serial(path: p.path))) }
        for d in bluetoothDevices { out.append(("Bluetooth: \(d.name)", .bluetooth(address: d.address, name: d.name))) }
        if let c = radioChoice, !out.contains(where: { $0.choice == c }) { out.append(("\(c.label) (not present)", c)) }
        return out
    }

    /// The modes the modem reports, the one in use in brackets: "D-STAR  [DMR]  YSF".
    package var modemModesText: String {
        (radioVersion?.effectiveModes.names ?? []).map { $0 == settings.mode.rawValue ? "[\($0)]" : $0 }.joined(separator: "  ")
    }

    package var radioDotTone: Tone { radioConnected ? .on : (radioActive ? .busy : .off) }

    // MARK: Reflector (D-STAR)

    package var reflectorDetail: String? {
        linkTarget.map { "\($0.destination) · \($0.host) · \($0.wire.rawValue) \($0.wire.port)" }
    }

    package var hostsUpdatedText: String {
        hostsUpdated.map { "Lists updated \(AppModel.relative($0))" } ?? "No reflector lists yet"
    }

    package static func relative(_ d: Date) -> String {
        let s = Int(Date().timeIntervalSince(d))
        switch s {
        case ..<60: return "just now"
        case ..<3600: return "\(s / 60) min ago"
        case ..<86_400: return "\(s / 3600) h ago"
        default: return s < 172_800 ? "yesterday" : "\(s / 86_400) days ago"
        }
    }

    package static let modules = (65...90).map { String(UnicodeScalar(UInt8($0))) }

    /// Picking a reflector type selects its first reflector unless the name already fits.
    package func selectKind(_ k: ReflectorKind) {
        selectedKind = k
        if !selectedName.uppercased().hasPrefix(k.rawValue) {
            selectedName = reflectorNames[k]?.first ?? k.rawValue + "001"
        }
    }

    // MARK: BrandMeister

    package var dmrNeedsSetup: Bool { settings.dmr.dmrId == 0 || dmrPassword.isEmpty }

    package var dmrInfo: String? {
        let d = settings.dmr
        guard d.dmrId > 0 else { return nil }
        let listen = d.talkgroup > 0 ? " · listening to TG \(d.talkgroup)" : ""
        return d.openTerminal ? "DMR ID \(d.dmrId) · Open DMR Terminal\(listen)"
            : "Hotspot ID \(d.repeaterId) · colour code \(d.colorCode) · simplex, TS2"
    }

    package static let dmrHelp = "Pick the talkgroup on the radio; keying up on it subscribes you to it on BrandMeister (TG 9990 is the parrot)."

    // MARK: YSF / FCS / P25 / NXDN / M17

    package func modeEntries(matching search: String) -> [ModeHostEntry] {
        let n = currentModeNetwork ?? .ysf
        let all = modeEntries[n] ?? []
        guard !search.isEmpty else { return all }
        return all.filter { $0.id.localizedCaseInsensitiveContains(search) || $0.name.localizedCaseInsensitiveContains(search) }
    }

    /// List text for an entry; custom hosts are marked.
    package func entryLabel(_ e: ModeHostEntry) -> String {
        guard let n = currentModeNetwork, modeHosts.isCustom(id: e.id, n) else { return e.label }
        return "\(e.label)  ·  custom \(e.host):\(e.port)"
    }

    /// Custom hosts apply to every list but FCS rooms.
    package var canAddCustomHost: Bool { currentModeNetwork.map { $0 != .fcs } ?? false }

    package var customHostPlaceholder: String {
        "Add host: " + ModeHostList.customExample(currentModeNetwork ?? .ysf)
    }

    package static let customHostHelp = "Add a host that isn't in the downloaded list (a private reflector or a local parrot): ID, host and port, then an optional name, as in the host files."

    package var modeTargetDetail: String? {
        modeTarget.map { "\($0.network.rawValue) \($0.label) · \($0.host):\($0.port)" }
    }

    package var modeEntriesCountText: String {
        let n = currentModeNetwork ?? .ysf
        return "\((modeEntries[n] ?? []).count) \(n.rawValue) entries"
    }

    // MARK: Favorites

    package func isLinked(favorite f: String) -> Bool {
        linkState == .linked && linkTarget?.destination == Text.pad(String(f.dropLast()), 7) + String(f.last ?? " ")
    }

    /// "XLX007 B", "REF001C" → the 8-character key; nil when too short.
    package func addFavorite(_ entry: String) -> Bool {
        let t = entry.uppercased().replacingOccurrences(of: " ", with: "")
        guard t.count >= 7, let m = t.last else { return false }
        let key = Text.pad(String(t.dropLast()), 7) + String(m)
        if !favorites.contains(key) { favorites.append(key) }
        return true
    }

    // MARK: Log

    package static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    package var logText: String {
        let iso = ISO8601DateFormatter()
        return log.map { "\(iso.string(from: $0.date)) \($0.text)" }.joined(separator: "\n")
    }

    package var callsignHelp: String {
        "Your callsign identifies the link (RPT1 \"\(Text.pad(settings.callsign, 7))\(settings.module)\"); the MY call of each transmission comes from the radio."
    }
}

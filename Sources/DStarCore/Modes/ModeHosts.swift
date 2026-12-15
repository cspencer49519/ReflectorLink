import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct ModeHostEntry: Codable, Hashable, Identifiable, Sendable {
    /// YSF designator (5 digits), FCS room ("FCS00290"), or P25/NXDN talkgroup.
    public var id: String
    public var name: String
    public var host: String
    public var port: UInt16

    public func target(_ network: ModeNetwork) -> ModeTarget {
        switch network {
        case .fcs: return ModeTarget.fcs(room: id)
        case .ysf: return ModeTarget(network: .ysf, name: name, host: host, port: port)
        case .p25, .nxdn: return ModeTarget(network: network, name: id, host: host, port: port, tg: UInt32(id) ?? 0)
        case .m17: return ModeTarget(network: .m17, name: id, host: host, port: port, module: "A")
        }
    }

    public var label: String {
        name.isEmpty || name == id ? id : "\(id) — \(name)"
    }
}

/// Pi-Star host files for YSF, FCS, P25 and NXDN (the lists MMDVM gateways use), cached on disk.
public final class ModeHostList: @unchecked Sendable {
    public static let sources: [ModeNetwork: URL] = [
        .ysf: URL(string: "https://www.pistar.uk/downloads/YSF_Hosts.txt")!,
        .fcs: URL(string: "https://www.pistar.uk/downloads/FCS_Hosts.txt")!,
        .p25: URL(string: "https://www.pistar.uk/downloads/P25_Hosts.txt")!,
        .nxdn: URL(string: "https://www.pistar.uk/downloads/NXDN_Hosts.txt")!,
        .m17: URL(string: "https://www.pistar.uk/downloads/M17_Hosts.txt")!,
    ]

    private let lock = NSLock()
    private var lists: [ModeNetwork: [ModeHostEntry]] = [:]
    /// Hosts the user added (a private reflector, a local parrot); listed first, and they win over a downloaded
    /// entry with the same ID. Kept in their own file, so refreshing the lists never drops them.
    private var custom: [ModeNetwork: [ModeHostEntry]] = [:]
    private let cacheURL: URL?
    private let customURL: URL?

    public init(cacheURL: URL?, customURL: URL? = nil) {
        self.cacheURL = cacheURL
        self.customURL = customURL
        lists = Self.load(cacheURL)
        custom = Self.load(customURL)
    }

    private static func load(_ url: URL?) -> [ModeNetwork: [ModeHostEntry]] {
        guard let url, let d = try? Data(contentsOf: url),
              let c = try? JSONDecoder().decode([String: [ModeHostEntry]].self, from: d) else { return [:] }
        var out: [ModeNetwork: [ModeHostEntry]] = [:]
        for (k, v) in c { if let n = ModeNetwork(rawValue: k) { out[n] = v } }
        return out
    }

    private static func save(_ lists: [ModeNetwork: [ModeHostEntry]], to url: URL?) {
        guard let url else { return }
        let snapshot = Dictionary(uniqueKeysWithValues: lists.map { ($0.key.rawValue, $0.value) })
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(snapshot) { try? d.write(to: url, options: .atomic) }
    }

    /// Custom hosts first, then the downloaded list without the IDs a custom host replaces.
    public func entries(_ n: ModeNetwork) -> [ModeHostEntry] {
        lock.withLock {
            let c = custom[n] ?? []
            let ids = Set(c.map(\.id))
            return c + (lists[n] ?? []).filter { !ids.contains($0.id) }
        }
    }

    /// True when no downloaded list is cached (custom hosts don't count).
    public var isEmpty: Bool { lock.withLock { lists.values.allSatisfy { $0.isEmpty } } }

    public func customEntries(_ n: ModeNetwork) -> [ModeHostEntry] { lock.withLock { custom[n] ?? [] } }

    public func isCustom(id: String, _ n: ModeNetwork) -> Bool {
        lock.withLock { custom[n]?.contains { $0.id == id } ?? false }
    }

    /// Adds a custom host, replacing one with the same ID.
    public func addCustom(_ e: ModeHostEntry, _ n: ModeNetwork) {
        let snapshot = lock.withLock {
            var c = custom[n] ?? []
            if let i = c.firstIndex(where: { $0.id == e.id }) { c[i] = e } else { c.append(e) }
            custom[n] = c
            return custom
        }
        Self.save(snapshot, to: customURL)
    }

    public func removeCustom(id: String, _ n: ModeNetwork) {
        let snapshot = lock.withLock {
            custom[n]?.removeAll { $0.id == id }
            if custom[n]?.isEmpty == true { custom[n] = nil }
            return custom
        }
        Self.save(snapshot, to: customURL)
    }

    public struct CustomHostError: Error, CustomStringConvertible {
        public let description: String
    }

    /// Example of a custom host line for a network, in the host-file layout.
    public static func customExample(_ n: ModeNetwork) -> String {
        switch n {
        case .p25: return "10  192.168.0.10  42011  Parrot"
        case .nxdn: return "10  192.168.0.10  42021  Parrot"
        case .m17: return "M17-ABC  192.168.0.10  17000"
        case .ysf, .fcs: return "12345  192.168.0.10  42000  My reflector"
        }
    }

    /// One custom host typed as "ID host port [name…]" (spaces or tabs, as in the P25/NXDN/M17 host files), or as a
    /// YSF host-file line "ID;name;description;host;port".
    public static func parseCustom(_ line: String, network: ModeNetwork) throws -> ModeHostEntry {
        if network == .fcs {
            throw CustomHostError(description: "FCS rooms are reached by room number; switch to YSF reflectors to add a host")
        }
        let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw CustomHostError(description: "Type an ID, a host and a port, for example \(customExample(network))") }
        var id: String, name: String, host: String, portText: String
        if text.contains(";") {
            let f = text.split(separator: ";", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard f.count >= 5 else { throw CustomHostError(description: "Expected ID;name;description;host;port") }
            (id, name, host, portText) = (f[0], f[1], f[3], f[4])
        } else {
            let f = text.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard f.count >= 3 else { throw CustomHostError(description: "Expected ID, host and port, for example \(customExample(network))") }
            (id, host, portText) = (f[0], f[1], f[2])
            name = f.dropFirst(3).joined(separator: " ")
        }
        guard !id.isEmpty else { throw CustomHostError(description: "The ID is missing") }
        guard !host.isEmpty, !host.contains(where: \.isWhitespace) else { throw CustomHostError(description: "The host is missing") }
        guard let port = UInt16(portText), port > 0 else { throw CustomHostError(description: "\"\(portText)\" is not a port (1–65535)") }
        switch network {
        case .p25, .nxdn:
            guard let tg = UInt32(id), tg > 0, tg <= 65535 else {
                throw CustomHostError(description: "\"\(id)\" is not a \(network.rawValue) talkgroup (1–65535)")
            }
            id = String(tg)
        case .m17:
            id = id.uppercased()
        case .ysf, .fcs:
            break
        }
        return ModeHostEntry(id: id, name: name.isEmpty ? id : name, host: host, port: port)
    }

    /// "designator;name;description;host;port;…" (YSF) or "FCS00100;name;description;;;" (FCS).
    public static func parseSemicolon(_ text: String, network: ModeNetwork) -> [ModeHostEntry] {
        var out: [ModeHostEntry] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = String(raw).trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let f = line.split(separator: ";", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard f.count >= 2, !f[0].isEmpty else { continue }
            if network == .fcs {
                guard f[0].count == 8 else { continue }
                out.append(ModeHostEntry(id: f[0].uppercased(), name: f[1], host: "", port: 62500))
            } else {
                guard f.count >= 5, !f[3].isEmpty, let port = UInt16(f[4]) else { continue }
                out.append(ModeHostEntry(id: f[0], name: f[1], host: f[3], port: port))
            }
        }
        return out
    }

    /// "talkgroup<TAB>host<TAB>port" (P25 / NXDN) or "M17-XXX<TAB>host<TAB>port" (M17, `numeric` false).
    public static func parseTabbed(_ text: String, numeric: Bool = true) -> [ModeHostEntry] {
        var out: [ModeHostEntry] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = String(raw).trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let f = line.split(whereSeparator: { $0 == "\t" || $0 == " " })
            guard f.count >= 3, !numeric || UInt32(f[0]) != nil, let port = UInt16(f[2]) else { continue }
            out.append(ModeHostEntry(id: String(f[0]), name: String(f[0]), host: String(f[1]), port: port))
        }
        if !numeric { return out.sorted { $0.id < $1.id } }
        return out.sorted { (UInt32($0.id) ?? 0) < (UInt32($1.id) ?? 0) }
    }

    public func refresh() async -> [String] {
        var errors: [String] = []
        await withTaskGroup(of: (ModeNetwork, [ModeHostEntry]?, String?).self) { g in
            for (n, url) in ModeHostList.sources {
                g.addTask {
                    do {
                        var req = URLRequest(url: url, timeoutInterval: 20)
                        req.setValue("ReflectorLink", forHTTPHeaderField: "User-Agent")
                        let (d, r) = try await URLSession.shared.data(for: req)
                        guard (r as? HTTPURLResponse)?.statusCode == 200 else { return (n, nil, "\(n.rawValue): HTTP error") }
                        let text = String(decoding: d, as: UTF8.self)
                        let list = (n == .ysf || n == .fcs) ? ModeHostList.parseSemicolon(text, network: n)
                            : ModeHostList.parseTabbed(text, numeric: n != .m17)
                        return (n, list.isEmpty ? nil : list, list.isEmpty ? "\(n.rawValue): empty list" : nil)
                    } catch {
                        return (n, nil, "\(n.rawValue): \(error.localizedDescription)")
                    }
                }
            }
            for await (n, list, err) in g {
                if let list { lock.withLock { lists[n] = list } }
                if let err { errors.append(err) }
            }
        }
        Self.save(lock.withLock { lists }, to: cacheURL)
        return errors
    }
}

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
    private let cacheURL: URL?

    public init(cacheURL: URL?) {
        self.cacheURL = cacheURL
        if let cacheURL, let d = try? Data(contentsOf: cacheURL),
           let c = try? JSONDecoder().decode([String: [ModeHostEntry]].self, from: d) {
            for (k, v) in c { if let n = ModeNetwork(rawValue: k) { lists[n] = v } }
        }
    }

    public func entries(_ n: ModeNetwork) -> [ModeHostEntry] { lock.withLock { lists[n] ?? [] } }
    public var isEmpty: Bool { lock.withLock { lists.values.allSatisfy { $0.isEmpty } } }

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
        if let cacheURL {
            let snapshot = lock.withLock { Dictionary(uniqueKeysWithValues: lists.map { ($0.key.rawValue, $0.value) }) }
            try? FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let d = try? JSONEncoder().encode(snapshot) { try? d.write(to: cacheURL, options: .atomic) }
        }
        return errors
    }
}

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Reflector name → host for XLX, REF, XRF and DCS, from public host lists, cached on disk.
public final class HostList: @unchecked Sendable {
    public static let sources: [ReflectorKind: URL] = [
        .xlx: URL(string: "http://xlxapi.rlx.lu/api.php?do=GetReflectors")!,
        .ref: URL(string: "http://hosts.pa7lim.nl/hosts/DPlus_Hosts.txt")!,
        .xrf: URL(string: "http://hosts.pa7lim.nl/hosts/DExtra_Hosts.txt")!,
        .dcs: URL(string: "http://hosts.pa7lim.nl/hosts/DCS_Hosts.txt")!,
    ]

    private let lock = NSLock()
    private var hosts: [ReflectorKind: [String: String]] = [:]
    private let cacheURL: URL?
    public private(set) var updated: Date?

    public init(cacheURL: URL?) {
        self.cacheURL = cacheURL
        loadCache()
    }

    public func names(_ kind: ReflectorKind) -> [String] {
        lock.withLock { (hosts[kind] ?? [:]).keys.sorted() }
    }

    public var isEmpty: Bool { lock.withLock { hosts.values.allSatisfy { $0.isEmpty } } }

    /// Looks a reflector up by name ("XLX007", "REF001"). The prefix picks the list, so an
    /// empty XLX list doesn't disable every lookup.
    public func host(for name: String) -> (kind: ReflectorKind, host: String)? {
        let n = name.uppercased().trimmingCharacters(in: .whitespaces)
        return lock.withLock {
            if let k = ReflectorKind.from(name: n), let h = hosts[k]?[n] { return (k, h) }
            for k in [ReflectorKind.xlx, .ref, .xrf, .dcs] {
                if let h = hosts[k]?[n] { return (k, h) }
            }
            return nil
        }
    }

    public func set(_ kind: ReflectorKind, _ map: [String: String]) {
        lock.withLock { hosts[kind] = map }
    }

    // MARK: Parsing

    /// DPlus/DExtra/DCS host files: "NAME<whitespace>HOST", '#' comments.
    public static func parsePlain(_ text: String) -> [String: String] {
        var m: [String: String] = [:]
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = String(raw)
            if line.hasPrefix("#") || line.hasPrefix(" ") || line.hasPrefix("\t") { continue }
            let f = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard f.count >= 2 else { continue }
            m[String(f[0]).uppercased()] = String(f[1])
        }
        return m
    }

    /// xlxapi GetReflectors: "XLX000@ip@dashboard@…".
    public static func parseXLX(_ text: String) -> [String: String] {
        var m: [String: String] = [:]
        for raw in text.split(whereSeparator: \.isNewline) {
            let f = raw.split(separator: "@", omittingEmptySubsequences: false)
            guard f.count >= 2, f[0].hasPrefix("XLX"), !f[1].isEmpty else { continue }
            m[String(f[0]).uppercased()] = String(f[1])
        }
        return m
    }

    // MARK: Download / cache

    public func refresh() async -> [String] {
        var errors: [String] = []
        await withTaskGroup(of: (ReflectorKind, [String: String]?, String?).self) { group in
            for (kind, url) in HostList.sources {
                group.addTask {
                    do {
                        var req = URLRequest(url: url, timeoutInterval: 20)
                        req.setValue("ReflectorLink", forHTTPHeaderField: "User-Agent")
                        let (data, resp) = try await URLSession.shared.data(for: req)
                        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { return (kind, nil, "\(kind.rawValue): HTTP error") }
                        let text = String(decoding: data, as: UTF8.self)
                        let map = kind == .xlx ? HostList.parseXLX(text) : HostList.parsePlain(text)
                        return (kind, map.isEmpty ? nil : map, map.isEmpty ? "\(kind.rawValue): empty list" : nil)
                    } catch {
                        return (kind, nil, "\(kind.rawValue): \(error.localizedDescription)")
                    }
                }
            }
            for await (kind, map, err) in group {
                if let map { set(kind, map) }
                if let err { errors.append(err) }
            }
        }
        lock.withLock { updated = Date() }
        saveCache()
        return errors
    }

    private struct Cache: Codable {
        var hosts: [String: [String: String]]
        var updated: Date?
    }

    private func loadCache() {
        guard let cacheURL, let data = try? Data(contentsOf: cacheURL),
              let c = try? JSONDecoder().decode(Cache.self, from: data) else { return }
        lock.withLock {
            for (k, v) in c.hosts { if let kind = ReflectorKind(rawValue: k) { hosts[kind] = v } }
            updated = c.updated
        }
    }

    private func saveCache() {
        guard let cacheURL else { return }
        let c: Cache = lock.withLock {
            Cache(hosts: Dictionary(uniqueKeysWithValues: hosts.map { ($0.key.rawValue, $0.value) }), updated: updated)
        }
        try? FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(c) { try? d.write(to: cacheURL, options: .atomic) }
    }
}

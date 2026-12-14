import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Security)
import Security
#endif
import PlatformIO

/// The BrandMeister hotspot password lives outside the preferences: in the login Keychain on macOS, the Credential
/// Manager on Windows, and a file readable only by you (mode 0600) under ~/.config/ReflectorLink on Linux.
package enum SecretStore {
    private static let service = "ReflectorLink.BrandMeister"

    package static func read(_ account: String) -> String? {
        #if canImport(Security)
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
        #elseif os(Windows)
        var buf = [CChar](repeating: 0, count: 512)
        let n = rl_secret_read("\(service)/\(account)", &buf, 512)
        guard n >= 0 else { return nil }
        return String(decoding: buf[0..<Int(n)].map { UInt8(bitPattern: $0) }, as: UTF8.self)
        #else
        guard let d = try? Data(contentsOf: fileURL),
              let m = try? JSONDecoder().decode([String: String].self, from: d) else { return nil }
        return m[account]
        #endif
    }

    package static func write(_ account: String, _ value: String) {
        #if canImport(Security)
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                   kSecAttrAccount as String: account]
        if value.isEmpty {
            SecItemDelete(base as CFDictionary)
            return
        }
        let data = Data(value.utf8)
        if SecItemUpdate(base as CFDictionary, [kSecValueData as String: data] as CFDictionary) == errSecItemNotFound {
            var add = base
            add[kSecValueData as String] = data
            SecItemAdd(add as CFDictionary, nil)
        }
        #elseif os(Windows)
        _ = rl_secret_write("\(service)/\(account)", value)
        #else
        var m = (try? Data(contentsOf: fileURL)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
        m[account] = value.isEmpty ? nil : value
        let fm = FileManager.default
        try? fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                                attributes: [.posixPermissions: 0o700])
        if !fm.fileExists(atPath: fileURL.path) {
            fm.createFile(atPath: fileURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        if let d = try? JSONEncoder().encode(m) {
            // Write in place (not atomically) so the file keeps its 0600 mode.
            if let h = try? FileHandle(forWritingTo: fileURL) {
                h.truncateFile(atOffset: 0)
                h.write(d)
                try? h.close()
            }
        }
        #endif
    }

    #if !canImport(Security) && !os(Windows)
    private static var fileURL: URL {
        let base = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config")
        return base.appendingPathComponent("ReflectorLink/secrets.json")
    }
    #endif
}

package struct BMMaster: Codable, Identifiable, Hashable {
    package var id: Int
    package var country: String
    package var address: String
    package var label: String { "\(id) — \(country.uppercased())" }
}

/// BrandMeister master list (api.brandmeister.network/v2/master), cached on disk.
package enum BMMasters {
    package static let url = URL(string: "https://api.brandmeister.network/v2/master")!
    package static var cache: URL { AppModel.supportDir.appendingPathComponent("bm_masters.json") }

    package static func cached() -> [BMMaster] {
        guard let d = try? Data(contentsOf: cache), let m = try? JSONDecoder().decode([BMMaster].self, from: d) else { return [] }
        return m
    }

    package static func fetch() async throws -> [BMMaster] {
        let (d, _) = try await URLSession.shared.data(from: url)
        let m = try JSONDecoder().decode([BMMaster].self, from: d).sorted { ($0.country, $0.id) < ($1.country, $1.id) }
        try? FileManager.default.createDirectory(at: cache.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(m).write(to: cache)
        return m
    }
}

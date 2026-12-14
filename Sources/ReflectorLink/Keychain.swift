import Foundation
import Security

/// The BrandMeister hotspot password lives in the login Keychain, not in preferences.
enum Keychain {
    private static let service = "ReflectorLink.BrandMeister"

    static func read(_ account: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    static func write(_ account: String, _ value: String) {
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
    }
}

struct BMMaster: Codable, Identifiable, Hashable {
    var id: Int
    var country: String
    var address: String
    var label: String { "\(id) — \(country.uppercased())" }
}

/// BrandMeister master list (api.brandmeister.network/v2/master), cached on disk.
enum BMMasters {
    static let url = URL(string: "https://api.brandmeister.network/v2/master")!
    static var cache: URL { AppModel.supportDir.appendingPathComponent("bm_masters.json") }

    static func cached() -> [BMMaster] {
        guard let d = try? Data(contentsOf: cache), let m = try? JSONDecoder().decode([BMMaster].self, from: d) else { return [] }
        return m
    }

    static func fetch() async throws -> [BMMaster] {
        let (d, _) = try await URLSession.shared.data(from: url)
        let m = try JSONDecoder().decode([BMMaster].self, from: d).sorted { ($0.country, $0.id) < ($1.country, $1.id) }
        try? FileManager.default.createDirectory(at: cache.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(m).write(to: cache)
        return m
    }
}

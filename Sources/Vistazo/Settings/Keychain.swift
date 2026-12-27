import Foundation
import Security

/// API keys live in the login keychain, never in the preferences file.
enum Keychain {
    private static func query(_ p: Provider) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "io.github.francisco-cor.vistazo.apikey",
         kSecAttrAccount: p.rawValue]
    }

    static func read(_ p: Provider) -> String? {
        var q = query(p)
        q[kSecReturnData] = true
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func write(_ key: String, for p: Provider) throws {
        let data = Data(key.utf8)
        var status = SecItemUpdate(query(p) as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            var q = query(p)
            q[kSecValueData] = data
            q[kSecAttrLabel] = "Vistazo – \(p.name)"
            status = SecItemAdd(q as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw failure(status) }
    }

    static func delete(_ p: Provider) throws {
        let status = SecItemDelete(query(p) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw failure(status) }
    }

    private static func failure(_ s: OSStatus) -> Error {
        NSError(domain: NSOSStatusErrorDomain, code: Int(s), userInfo: [
            NSLocalizedDescriptionKey: SecCopyErrorMessageString(s, nil) as String? ?? "Keychain error \(s)",
        ])
    }
}

import Foundation
import Security

/// API keys and sign-in tokens live in the login keychain, never in the preferences file.
enum Keychain {
    private static func query(_ account: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "io.github.francisco-cor.vistazo.apikey",
         kSecAttrAccount: account]
    }

    static func read(_ account: String) -> String? {
        var q = query(account)
        q[kSecReturnData] = true
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func write(_ secret: String, for account: String) throws {
        let data = Data(secret.utf8)
        var status = SecItemUpdate(query(account) as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            var q = query(account)
            q[kSecValueData] = data
            q[kSecAttrLabel] = "Vistazo – \(account)"
            status = SecItemAdd(q as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw failure(status) }
    }

    static func delete(_ account: String) throws {
        let status = SecItemDelete(query(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw failure(status) }
    }

    /// What goes in the request: the saved API key, or a fresh token of the ChatGPT account.
    static func credential(_ p: Provider) async throws -> String {
        if p == .chatgpt { return try await ChatGPTAccount.shared.accessToken() }
        if p == .local { return "" }
        var q = query(p.rawValue)
        q[kSecReturnData] = true
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if let problem = problem(status, p, replaced: wasReplaced) { throw problem }
        guard let data = out as? Data, let key = String(data: data, encoding: .utf8), !key.isEmpty else { throw AIError.missingKey(p) }
        return key
    }

    /// "There is no key" only when there is none; a key that macOS withholds has another remedy.
    static func problem(_ status: OSStatus, _ p: Provider, replaced: @autoclosure () -> Bool) -> Error? {
        switch status {
        case errSecSuccess: nil
        case errSecItemNotFound: AIError.missingKey(p)
        default: replaced() ? AIError.appReplaced : failure(status)
        }
    }

    /// The app on disk is no longer the one running, so macOS does not trust this process.
    private static var wasReplaced: Bool {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return false }
        return SecCodeCheckValidity(code, [], nil) != errSecSuccess
    }

    private static func failure(_ s: OSStatus) -> Error {
        NSError(domain: NSOSStatusErrorDomain, code: Int(s), userInfo: [
            NSLocalizedDescriptionKey: SecCopyErrorMessageString(s, nil) as String? ?? "Keychain error \(s)",
        ])
    }
}

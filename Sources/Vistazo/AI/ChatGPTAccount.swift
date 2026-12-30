import CryptoKit
import Foundation
import Security

/// "Sign in with ChatGPT" for open-source apps that run on the user's computer: requests use the
/// allowance of their ChatGPT plan. https://developers.openai.com/siwc/token-sharing-open-source
actor ChatGPTAccount {
    static let shared = ChatGPTAccount()
    static let usagePage = URL(string: "https://chatgpt.com/settings/usage")!

    struct Record: Codable, Equatable {
        /// Identifies this Mac to OpenAI; random and permanent.
        var hostID = "urn:uuid:" + UUID().uuidString.lowercased()
        /// Issued by OpenAI the first time, and used again on later sign-ins.
        var clientID: String?
        var subject: String?
        var email: String?
        var tokens: Tokens?
    }
    struct Tokens: Codable, Equatable {
        var id, access: String
        var refresh: String?
        var expires: Date
    }

    enum Failure: LocalizedError, Equatable {
        case declined, planNotAllowed, timedOut, invalid(String)
        var errorDescription: String? {
            switch self {
            case .declined: String(localized: "The sign-in was cancelled.")
            case .planNotAllowed: String(localized: "You signed in, but did not allow the use of your ChatGPT plan.")
            case .timedOut: String(localized: "The sign-in took too long. Try again.")
            case .invalid(let detail): String(localized: "OpenAI's answer could not be verified.") + " (\(detail))"
            }
        }
    }

    private static let issuer = "https://auth.openai.com"
    private static let authorizeURL = URL(string: "https://auth.openai.com/api/accounts/authorize")!
    private static let tokenURL = URL(string: "https://auth.openai.com/api/accounts/oauth/token")!
    private static let resource = "https://api.openai.com/v1"
    private static let planScope = "chatgpt.tokens.use.direct"
    private static let callbackPath = "/auth/callback"
    private static let keychainAccount = "chatgpt"

    private let session: URLSession
    private let load: () throws -> String?
    private let store: (String) throws -> Void
    private var cached: Record?
    private var refreshing: Task<String, Error>?

    init(session: URLSession = .init(configuration: .ephemeral),
         load: @escaping () throws -> String? = { try Keychain.find(keychainAccount) },
         store: @escaping (String) throws -> Void = { try Keychain.write($0, for: keychainAccount) }) {
        self.session = session
        self.load = load
        self.store = store
    }

    var record: Record { (try? saved()) ?? Record() }

    /// Fails, and tries again the next time, if the keychain does not answer. That is not being signed out.
    private func saved() throws -> Record {
        if let cached { return cached }
        let found = try load().flatMap { try? JSONDecoder().decode(Record.self, from: Data($0.utf8)) } ?? Record()
        cached = found
        return found
    }

    private func save(_ r: Record) throws {
        try store(String(decoding: JSONEncoder().encode(r), as: UTF8.self))
        cached = r
    }

    // MARK: Sign in and out

    /// Opens the browser through `open` and waits for the answer. With `newAccount` the user can
    /// register an account other than the last one.
    func signIn(newAccount: Bool = false, timeout: Duration = .seconds(180), open: @escaping @Sendable (URL) -> Void) async throws {
        let current = try saved()
        let knownClient = newAccount ? nil : current.clientID
        // Keep the host ID even if this attempt does not finish.
        try save(current)

        let server = try LoopbackServer(path: Self.callbackPath)
        defer { server.stop() }
        let redirect = "http://127.0.0.1:\(try await server.start())\(Self.callbackPath)"
        let state = Self.random(), nonce = Self.random(), verifier = Self.random()

        var items = [
            "client_id": knownClient ?? "dynamic_agent_client", "response_type": "code", "redirect_uri": redirect,
            "scope": "openid profile email offline_access resource.invoke \(Self.planScope)", "resource": Self.resource,
            "state": state, "nonce": nonce, "code_challenge_method": "S256",
            "code_challenge": Data(SHA256.hash(data: Data(verifier.utf8))).base64URL, "ext_agent_host_id": current.hostID,
        ]
        if knownClient == nil { items["agent_name_hint"] = "Vistazo" } else { items["login_hint"] = current.email }
        open(Self.authorizeURL.appending(queryItems: items.map { URLQueryItem(name: $0.key, value: $0.value) }))

        let callback = try await server.callback(timeout: timeout)
        do {
            let q = callback.query
            guard q["state"] == state else { throw Failure.invalid("state") }
            if let error = q["error"] { throw error == "access_denied" ? Failure.declined : Failure.invalid(error) }
            if let knownClient, let returned = q["client_id"], returned != knownClient { throw Failure.invalid("client_id") }
            guard let client = knownClient ?? q["client_id"], !client.isEmpty, client != "dynamic_agent_client" else { throw Failure.invalid("client_id") }
            guard let code = q["code"], !code.isEmpty else { throw Failure.invalid("code") }

            let reply = try await token([
                "grant_type": "authorization_code", "client_id": client, "code": code, "code_verifier": verifier,
                "redirect_uri": redirect, "resource": Self.resource,
            ])
            guard let id = reply.id_token else { throw Failure.invalid("id_token") }
            let claims = try JWT.verify(id, keys: try await signingKeys(), issuer: Self.issuer, audience: client, nonce: nonce)
            if knownClient != nil, let subject = current.subject, subject != claims.sub { throw Failure.invalid("sub") }

            var new = current
            new.clientID = client
            new.subject = claims.sub
            new.email = claims.email
            let allowed = reply.scope?.split(separator: " ").contains(Substring(Self.planScope)) == true
            new.tokens = allowed ? Tokens(id: id, access: reply.access_token, refresh: reply.refresh_token, expires: reply.expires) : nil
            try save(new)
            guard allowed else { throw Failure.planNotAllowed }
            callback.respond(ok: true)
        } catch {
            callback.respond(ok: false)
            throw error
        }
    }

    /// Returns false if OpenAI could not be told; the tokens are erased from this Mac in any case.
    func signOut() async throws -> Bool {
        var r = try saved()
        guard let tokens = r.tokens else { return true }
        r.tokens = nil
        try save(r)
        guard let refresh = tokens.refresh, let client = r.clientID else { return true }
        guard let endpoint = try? await discover().revocation_endpoint, Self.isOpenAI(endpoint) else { return false }
        let response = try? await session.data(for: Self.form(endpoint, [
            "token": refresh, "token_type_hint": "refresh_token", "client_id": client,
        ]))
        return (response?.1 as? HTTPURLResponse)?.statusCode == 200
    }

    // MARK: Tokens

    /// A token that is valid for the next request. The refresh token works only once, so
    /// simultaneous callers share the same renewal.
    func accessToken() async throws -> String {
        guard let tokens = try saved().tokens else { throw AIError.signedOut }
        if tokens.expires > .now.addingTimeInterval(120) { return tokens.access }
        if let refreshing { return try await refreshing.value }
        let task = Task { try await refresh(tokens) }
        refreshing = task
        defer { refreshing = nil }
        return try await task.value
    }

    private func refresh(_ old: Tokens) async throws -> String {
        guard let refresh = old.refresh, let client = record.clientID else { throw AIError.signedOut }
        do {
            let reply = try await token([
                "grant_type": "refresh_token", "client_id": client, "refresh_token": refresh, "resource": Self.resource,
            ])
            var r = record
            // Signed out, or signed in again, while the request was on its way.
            guard r.tokens == old else { throw AIError.signedOut }
            r.tokens = Tokens(id: reply.id_token ?? old.id, access: reply.access_token,
                              refresh: reply.refresh_token ?? refresh, expires: reply.expires)
            try save(r)
            return reply.access_token
        } catch let error as OAuthError where error.isFinal {
            var r = record
            if r.tokens == old {
                r.tokens = nil
                try save(r)
            }
            throw AIError.signedOut
        }
    }

    private struct TokenReply: Decodable {
        var access_token: String
        var refresh_token, id_token, scope: String?
        var expires_in: Double?
        var expires: Date { .now.addingTimeInterval(expires_in ?? 3600) }
    }

    private struct OAuthError: LocalizedError {
        var status: Int
        var code: String
        /// The session is over; anything else may be a temporary fault.
        var isFinal: Bool {
            ["invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired",
             "refresh_token_invalidated", "refresh_token_reused"].contains(code)
        }
        var errorDescription: String? { "OpenAI: \(code.isEmpty ? "HTTP \(status)" : code)" }
    }

    private func token(_ fields: [String: String]) async throws -> TokenReply {
        let (data, response) = try await session.data(for: Self.form(Self.tokenURL, fields))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            let code = json?["error"] as? String ?? (json?["error"] as? [String: Any])?["code"] as? String ?? ""
            throw OAuthError(status: status, code: code)
        }
        return try JSONDecoder().decode(TokenReply.self, from: data)
    }

    private struct Discovery: Decodable { var jwks_uri: URL; var revocation_endpoint: URL? }

    private func discover() async throws -> Discovery {
        let (data, _) = try await session.data(from: URL(string: Self.issuer + "/.well-known/openid-configuration")!)
        return try JSONDecoder().decode(Discovery.self, from: data)
    }

    private func signingKeys() async throws -> [JWT.Key] {
        struct KeySet: Decodable { var keys: [JWT.Key] }
        let url = try await discover().jwks_uri
        guard Self.isOpenAI(url) else { throw Failure.invalid("jwks_uri") }
        return try JSONDecoder().decode(KeySet.self, from: try await session.data(from: url).0).keys
    }

    // MARK: Helpers

    private static func isOpenAI(_ url: URL) -> Bool { url.scheme == "https" && url.host() == "auth.openai.com" }

    private static func form(_ url: URL, _ fields: [String: String]) -> URLRequest {
        var safe = CharacterSet.alphanumerics
        safe.insert(charactersIn: "-._~")
        func escape(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: safe) ?? "" }
        var r = URLRequest(url: url, timeoutInterval: 30)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        r.httpBody = Data(fields.map { "\($0.key)=\(escape($0.value))" }.joined(separator: "&").utf8)
        return r
    }

    private static func random() -> String {
        var g = SystemRandomNumberGenerator()
        return Data((0..<32).map { _ in UInt8.random(in: .min ... .max, using: &g) }).base64URL
    }
}

/// Checks an OpenID Connect identity token signed with RS256.
enum JWT {
    struct Key: Codable { var kid: String?; var kty: String; var n, e: String? }
    struct Claims: Decodable { var sub: String; var email: String? }

    static func verify(_ token: String, keys: [Key], issuer: String, audience: String, nonce: String, now: Date = .now) throws -> Claims {
        func fail(_ what: String) -> Error { ChatGPTAccount.Failure.invalid(what) }
        let parts = token.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, let head = Data(base64URL: parts[0]), let body = Data(base64URL: parts[1]), let signature = Data(base64URL: parts[2]),
              let header = try? JSONSerialization.jsonObject(with: head) as? [String: Any],
              let claims = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { throw fail("format") }
        guard header["alg"] as? String == "RS256", let kid = header["kid"] as? String,
              let jwk = keys.first(where: { $0.kid == kid && $0.kty == "RSA" }), let key = rsaKey(jwk) else { throw fail("key") }
        guard SecKeyVerifySignature(key, .rsaSignatureMessagePKCS1v15SHA256, Data("\(parts[0]).\(parts[1])".utf8) as CFData,
                                    signature as CFData, nil) else { throw fail("signature") }
        guard claims["iss"] as? String == issuer else { throw fail("iss") }
        guard (claims["aud"] as? String).map({ [$0] }) ?? claims["aud"] as? [String] ?? [] == [audience] else { throw fail("aud") }
        guard let exp = claims["exp"] as? Double, Date(timeIntervalSince1970: exp) > now.addingTimeInterval(-60) else { throw fail("exp") }
        guard claims["nonce"] as? String == nonce else { throw fail("nonce") }
        guard let result = try? JSONDecoder().decode(Claims.self, from: body), !result.sub.isEmpty else { throw fail("sub") }
        return result
    }

    /// Security wants the modulus and the exponent as a DER sequence.
    private static func rsaKey(_ k: Key) -> SecKey? {
        guard let n = k.n.flatMap(Data.init(base64URL:)), let e = k.e.flatMap(Data.init(base64URL:)) else { return nil }
        func tlv(_ tag: UInt8, _ body: Data) -> Data {
            var size = Data()
            if body.count < 128 { size.append(UInt8(body.count)) } else {
                let bytes = withUnsafeBytes(of: UInt32(body.count).bigEndian) { Data($0.drop { $0 == 0 }) }
                size = Data([0x80 | UInt8(bytes.count)]) + bytes
            }
            return Data([tag]) + size + body
        }
        func integer(_ d: Data) -> Data { tlv(0x02, (d.first ?? 0) & 0x80 == 0 ? d : Data([0]) + d) }
        return SecKeyCreateWithData(tlv(0x30, integer(n) + integer(e)) as CFData, [
            kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic,
        ] as CFDictionary, nil)
    }
}

extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
    init?(base64URL s: String) {
        let plain = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        self.init(base64Encoded: plain + String(repeating: "=", count: (4 - plain.count % 4) % 4))
    }
}

import Foundation
import Security
import Testing
@testable import Vistazo

/// Stands in for auth.openai.com, with real signatures.
private final class FakeOpenAI: @unchecked Sendable {
    let key: SecKey
    let jwk: JWT.Key
    var nonce = "", subject = "user-1", scope = "openid chatgpt.tokens.use.direct"
    var refreshError: String?
    var requests: [String] = []
    private let lock = NSLock()

    init() throws {
        key = try #require(SecKeyCreateRandomKey([kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048] as CFDictionary, nil))
        let der = try #require(SecKeyCopyExternalRepresentation(SecKeyCopyPublicKey(key)!, nil) as Data?)
        // SEQUENCE header (4), INTEGER header (4), a zero, 256 bytes of modulus, and the exponent.
        jwk = JWT.Key(kid: "k1", kty: "RSA", n: Data(der[9..<265]).base64URL, e: Data(der.suffix(3)).base64URL)
    }

    func token(_ changes: [String: Any] = [:], header: [String: Any] = ["alg": "RS256", "kid": "k1"]) throws -> String {
        var claims: [String: Any] = ["iss": "https://auth.openai.com", "aud": "oaiapp_1", "sub": subject, "email": "a@example.com",
                                     "nonce": nonce, "exp": Date.now.timeIntervalSince1970 + 3600]
        claims.merge(changes) { $1 }
        let signed = try [header, claims].map { try JSONSerialization.data(withJSONObject: $0).base64URL }.joined(separator: ".")
        let signature = try #require(SecKeyCreateSignature(key, .rsaSignatureMessagePKCS1v15SHA256, Data(signed.utf8) as CFData, nil) as Data?)
        return signed + "." + signature.base64URL
    }

    func reply(_ r: URLRequest) -> (Int, String) {
        lock.withLock {
            func json(_ o: Any) -> String { String(decoding: try! JSONSerialization.data(withJSONObject: o), as: UTF8.self) }
            switch r.url!.path {
            case "/.well-known/openid-configuration":
                return (200, json(["jwks_uri": "https://auth.openai.com/jwks", "revocation_endpoint": "https://auth.openai.com/revoke"]))
            case "/jwks": return (200, json(["keys": [["kid": jwk.kid!, "kty": "RSA", "n": jwk.n!, "e": jwk.e!]]]))
            case "/revoke": requests.append("revoke"); return (200, "")
            default:
                let body = r.httpBodyStream.map(Self.read) ?? ""
                requests.append(body)
                if body.contains("grant_type=refresh_token") {
                    if let refreshError { return (400, json(["error": refreshError])) }
                    return (200, json(["access_token": "fresh", "refresh_token": "r2", "expires_in": 3600]))
                }
                return (200, json(["access_token": "first", "refresh_token": "r1", "id_token": try! token(), "scope": scope, "expires_in": 3600]))
            }
        }
    }

    private static func read(_ s: InputStream) -> String {
        s.open(); defer { s.close() }
        var out = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        while case let n = s.read(&buffer, maxLength: 4096), n > 0 { out.append(contentsOf: buffer[..<n]) }
        return String(decoding: out, as: UTF8.self)
    }
}

private final class Box: @unchecked Sendable { var value: String?; var opened: [URL] = [] }

extension NetworkTests {
@Suite(.serialized) struct ChatGPTTests {
    private let openAI: FakeOpenAI
    private let saved = Box()

    init() throws {
        let fake = try FakeOpenAI()
        openAI = fake
        FakeServer.reply = { fake.reply($0) }
    }

    private func account() -> ChatGPTAccount {
        ChatGPTAccount(session: FakeServer.client.session, load: { [saved] in saved.value }, store: { [saved] in saved.value = $0 })
    }

    /// Plays the browser: reads the address and calls back the app, as OpenAI would.
    private func signIn(_ a: ChatGPTAccount, newAccount: Bool = false, answer: [String: String] = [:]) async throws {
        try await a.signIn(newAccount: newAccount, timeout: .seconds(10)) { [openAI, saved] url in
            saved.opened.append(url)
            let q = Self.query(url)
            openAI.nonce = q["nonce"]!
            var back = ["code": "c1", "state": q["state"]!]
            if q["client_id"] == "dynamic_agent_client" { back["client_id"] = "oaiapp_1" }
            back.merge(answer) { $1 }
            let callback = URL(string: q["redirect_uri"]!)!.appending(queryItems: back.map { URLQueryItem(name: $0.key, value: $0.value) })
            Task { _ = try? await URLSession(configuration: .ephemeral).data(from: callback) }
        }
    }
    private static func query(_ url: URL) -> [String: String] {
        Dictionary(uniqueKeysWithValues: URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value ?? "") })
    }
    private func expire() throws {
        var r = try JSONDecoder().decode(ChatGPTAccount.Record.self, from: Data(saved.value!.utf8))
        r.tokens?.expires = .now
        saved.value = String(decoding: try JSONEncoder().encode(r), as: UTF8.self)
    }

    @Test func aKeychainThatDoesNotAnswerIsNotASignOut() async throws {
        try await signIn(account())
        let isLocked = Box()
        isLocked.value = "yes"
        let a = ChatGPTAccount(session: FakeServer.client.session, load: { [saved] in
            if isLocked.value != nil { throw AIError.appReplaced }
            return saved.value
        }, store: { [saved] in saved.value = $0 })
        await #expect(throws: AIError.appReplaced) { try await a.accessToken() }
        // And it is not remembered.
        isLocked.value = nil
        #expect(try await a.accessToken() == "first")
    }

    @Test func signInFollowsTheProtocol() async throws {
        let a = account()
        try await signIn(a)
        let q = Self.query(saved.opened[0])
        #expect(saved.opened[0].absoluteString.hasPrefix("https://auth.openai.com/api/accounts/authorize?"))
        #expect(q["client_id"] == "dynamic_agent_client" && q["agent_name_hint"] == "Vistazo")
        #expect(q["redirect_uri"]?.hasPrefix("http://127.0.0.1:") == true)
        #expect(openAI.requests[0].contains("client_id=oaiapp_1") && openAI.requests[0].contains("code_verifier="))
        #expect(try await a.accessToken() == "first")
        let record = await account().record
        #expect(record.email == "a@example.com" && record.clientID == "oaiapp_1")
        #expect(q["ext_agent_host_id"] == record.hostID)
    }

    @Test func returningKeepsTheRegistration() async throws {
        let a = account()
        try await signIn(a)
        #expect(try await a.signOut())
        #expect(openAI.requests.last == "revoke")
        await #expect(throws: AIError.signedOut) { try await a.accessToken() }
        try await signIn(a)
        let first = Self.query(saved.opened[0]), second = Self.query(saved.opened[1])
        #expect(second["client_id"] == "oaiapp_1" && second["agent_name_hint"] == nil)
        #expect(second["ext_agent_host_id"] == first["ext_agent_host_id"])
        // Another person's identity must not take over this registration.
        openAI.subject = "user-2"
        await #expect(throws: ChatGPTAccount.Failure.invalid("sub")) { try await signIn(a) }
        try await signIn(a, newAccount: true)
        #expect(await a.record.subject == "user-2")
    }

    @Test func badAnswersAreRejected() async throws {
        let a = account()
        await #expect(throws: ChatGPTAccount.Failure.invalid("state")) { try await signIn(a, answer: ["state": "other"]) }
        await #expect(throws: ChatGPTAccount.Failure.declined) { try await signIn(a, answer: ["error": "access_denied"]) }
        #expect(openAI.requests.isEmpty)
        openAI.scope = "openid"
        await #expect(throws: ChatGPTAccount.Failure.planNotAllowed) { try await signIn(a) }
        await #expect(throws: AIError.signedOut) { try await a.accessToken() }
    }

    @Test func simultaneousRequestsRenewOnce() async throws {
        try await signIn(account())
        try expire()
        let a = account()
        async let x = a.accessToken(), y = a.accessToken(), z = a.accessToken()
        #expect(try await [x, y, z] == ["fresh", "fresh", "fresh"])
        #expect(openAI.requests.filter { $0.contains("grant_type=refresh_token") }.count == 1)
        #expect(await account().record.tokens?.refresh == "r2")
    }

    @Test func onlyAFinalErrorEndsTheSession() async throws {
        try await signIn(account())
        try expire()
        openAI.refreshError = "temporarily_unavailable"
        await #expect(throws: (any Error).self) { try await account().accessToken() }
        #expect(await account().record.tokens != nil)
        openAI.refreshError = "invalid_grant"
        await #expect(throws: AIError.signedOut) { try await account().accessToken() }
        #expect(await account().record.tokens == nil)
        #expect(await account().record.clientID == "oaiapp_1")
    }

    @Test func waitingHasALimitAndCanBeCancelled() async throws {
        await #expect(throws: ChatGPTAccount.Failure.timedOut) { try await account().signIn(timeout: .milliseconds(100)) { _ in } }
        let task = Task { try await account().signIn(timeout: .seconds(30)) { _ in } }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func identityTokensAreVerified() throws {
        openAI.nonce = "n"
        func check(_ token: String) throws -> JWT.Claims {
            try JWT.verify(token, keys: [openAI.jwk], issuer: "https://auth.openai.com", audience: "oaiapp_1", nonce: "n")
        }
        #expect(try check(openAI.token()).sub == "user-1")
        for bad in [["iss": "https://evil.example"], ["aud": "other"], ["nonce": "x"], ["exp": 1.0]] as [[String: Any]] {
            #expect(throws: (any Error).self, "\(bad)") { try check(openAI.token(bad)) }
        }
        #expect(throws: (any Error).self) { try check(openAI.token(header: ["alg": "none", "kid": "k1"])) }
        var parts = try openAI.token().split(separator: ".").map(String.init)
        parts[1] = try openAI.token(["sub": "admin"]).split(separator: ".").map(String.init)[1]
        #expect(throws: ChatGPTAccount.Failure.invalid("signature")) { try check(parts.joined(separator: ".")) }
    }
}
}

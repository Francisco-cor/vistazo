import Foundation
import Testing
@testable import Vistazo

private let image = ImageAttachment(mimeType: "image/png", data: Data("PIXELS".utf8))
private let base64 = Data("PIXELS".utf8).base64EncodedString()
private func model(_ p: Provider) -> AIModel { p.suggestedModels[0] }

@Suite struct RequestTests {
    private let talk = [ChatMessage(role: .user, text: "What is this?"), ChatMessage(role: .assistant, text: "A door."), ChatMessage(role: .user, text: "Which color?")]

    private func body(_ p: Provider) throws -> (URLRequest, [String: Any]) {
        let r = try WireFormat.chat(model(p), key: "KEY", messages: talk, image: image)
        return (r, try #require(JSONSerialization.jsonObject(with: r.httpBody!) as? [String: Any]))
    }

    @Test func openAI() throws {
        let (r, b) = try body(.openai)
        #expect(r.url?.absoluteString == "https://api.openai.com/v1/responses")
        #expect(r.value(forHTTPHeaderField: "Authorization") == "Bearer KEY")
        #expect(b["store"] as? Bool == false)
        let input = try #require(b["input"] as? [[String: Any]])
        let content = try #require(input.map { $0["content"] } as? [[[String: Any]]])
        #expect(content.map { $0.map { $0["type"] as! String } } == [["input_image", "input_text"], ["output_text"], ["input_text"]])
        #expect(content[0][0]["image_url"] as? String == "data:image/png;base64,\(base64)")
    }

    @Test func chatGPTPlan() throws {
        let (r, b) = try body(.chatgpt)
        #expect(r.url?.absoluteString == "https://api.openai.com/v1/responses")
        // OpenAI rejects any other field on this route.
        #expect(Set(b.keys) == ["model", "instructions", "stream", "store", "input"])
        #expect(b["store"] as? Bool == false && b["stream"] as? Bool == true)
    }

    @Test(arguments: [(Provider.deepseek, "https://api.deepseek.com/chat/completions"),
                      (.opencodeGo, "https://opencode.ai/inference/go/openai/v1/chat/completions")])
    func chatCompletions(provider: Provider, url: String) throws {
        let (r, b) = try body(provider)
        #expect(r.url?.absoluteString == url)
        #expect(r.value(forHTTPHeaderField: "Authorization") == "Bearer KEY")
        #expect(r.value(forHTTPHeaderField: "User-Agent")?.hasPrefix("Vistazo/") == true)
        #expect((r.value(forHTTPHeaderField: "x-opencode-session") != nil) == (provider == .opencodeGo))
        let messages = try #require(b["messages"] as? [[String: Any]])
        #expect(messages.map { $0["role"] as! String } == ["system", "user", "assistant", "user"])
        let parts = try #require(messages[1]["content"] as? [[String: Any]])
        #expect((parts[0]["image_url"] as? [String: String]) == ["url": "data:image/png;base64,\(base64)"])
        #expect(messages[2]["content"] as? String == "A door.")
    }

    @Test(arguments: [Provider.openai, .anthropic, .google, .deepseek, .opencodeGo, .local])
    func laterPicturesGoWithTheirQuestion(p: Provider) throws {
        let messages = [ChatMessage(role: .user, text: "One"), ChatMessage(role: .assistant, text: "1"), ChatMessage(role: .user, text: "Two")]
        let added = [messages[2].id: ["B", "C"].map { ImageAttachment(mimeType: "image/png", data: Data($0.utf8)) }]
        let first = ImageAttachment(mimeType: "image/png", data: Data("A".utf8))
        let r = p == .local
            ? try WireFormat.local("m", key: "K", messages: messages, image: first, added: added, base: URL(string: "http://x")!)
            : try WireFormat.chat(model(p), key: "K", messages: messages, image: first, added: added)
        let json = try #require(JSONSerialization.jsonObject(with: r.httpBody!) as? [String: Any])
        let turns = try #require((json["messages"] ?? json["input"] ?? json["contents"]) as? [[String: Any]]).filter { $0["role"] as? String != "system" }
        // The base64 of A, B and C, wherever each provider wants it.
        let found = turns.map { t in
            let text = String(decoding: try! JSONSerialization.data(withJSONObject: t, options: .withoutEscapingSlashes), as: UTF8.self)
            return ["QQ==", "Qg==", "Qw=="].filter(text.contains)
        }
        #expect(found == [["QQ=="], [], ["Qg==", "Qw=="]])
    }

    @Test func anthropic() throws {
        let (r, b) = try body(.anthropic)
        #expect(r.url?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(r.value(forHTTPHeaderField: "x-api-key") == "KEY")
        #expect(r.value(forHTTPHeaderField: "anthropic-version") != nil)
        let messages = try #require(b["messages"] as? [[String: Any]])
        #expect(messages.map { $0["role"] as! String } == ["user", "assistant", "user"])
        let first = try #require(messages[0]["content"] as? [[String: Any]])
        #expect((first[0]["source"] as? [String: String]) == ["type": "base64", "media_type": "image/png", "data": base64])
        #expect((messages[2]["content"] as? [[String: Any]])?.count == 1)
    }

    @Test func google() throws {
        let (r, b) = try body(.google)
        #expect(r.url?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/models/\(model(.google).model):streamGenerateContent?alt=sse")
        #expect(r.value(forHTTPHeaderField: "x-goog-api-key") == "KEY")
        let contents = try #require(b["contents"] as? [[String: Any]])
        #expect(contents.map { $0["role"] as! String } == ["user", "model", "user"])
        let parts = try #require(contents[0]["parts"] as? [[String: Any]])
        #expect((parts[0]["inlineData"] as? [String: String]) == ["mimeType": "image/png", "data": base64])
    }
}

@Suite struct EventTests {
    private func read(_ p: Provider, _ json: String) throws -> [WireFormat.Event] { try WireFormat.events(p, line: "data: " + json) }

    @Test func text() throws {
        #expect(try read(.openai, #"{"type":"response.output_text.delta","delta":"Hi"}"#) == [.text("Hi")])
        #expect(try read(.anthropic, #"{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"Hi"}}"#) == [.text("Hi")])
        #expect(try read(.google, #"{"candidates":[{"content":{"parts":[{"text":"plan","thought":true},{"text":"Hi"}]},"finishReason":"STOP"}]}"#) == [.text("Hi"), .end(nil)])
    }

    @Test(arguments: [Provider.deepseek, .opencodeGo]) func chatCompletions(p: Provider) throws {
        #expect(try read(p, #"{"choices":[{"delta":{"role":"assistant","content":null,"reasoning_content":"hmm"},"finish_reason":null}]}"#).isEmpty)
        #expect(try read(p, #"{"choices":[{"delta":{"content":"Hi"},"finish_reason":null}]}"#) == [.text("Hi")])
        #expect(try read(p, #"{"choices":[{"delta":{"content":""},"finish_reason":"stop"}]}"#) == [.end(nil)])
        #expect(try read(p, #"{"choices":[{"delta":{},"finish_reason":"length"}]}"#) == [.end(.truncated)])
        #expect(try read(p, #"{"choices":[],"usage":{"total_tokens":3}}"#).isEmpty)
        #expect(try WireFormat.events(p, line: ": keep-alive").isEmpty)
    }

    @Test func reasoningIsNotShown() throws {
        #expect(try read(.anthropic, #"{"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"hmm"}}"#).isEmpty)
        #expect(try read(.openai, #"{"type":"response.reasoning_summary_text.delta","delta":"hmm"}"#).isEmpty)
    }

    @Test func endings() throws {
        #expect(try read(.openai, #"{"type":"response.completed","response":{}}"#) == [.end(nil)])
        #expect(try read(.openai, #"{"type":"response.incomplete","response":{"incomplete_details":{"reason":"max_output_tokens"}}}"#) == [.end(.truncated)])
        #expect(try read(.anthropic, #"{"type":"message_delta","delta":{"stop_reason":"refusal"}}"#) == [.end(.refused)])
        #expect(try read(.anthropic, #"{"type":"message_delta","delta":{"stop_reason":"max_tokens"}}"#) == [.end(.truncated)])
        #expect(try read(.google, #"{"promptFeedback":{"blockReason":"SAFETY"}}"#) == [.end(.refused)])
    }

    @Test func errorsAndNoise() throws {
        #expect(throws: AIError.provider("Overloaded")) { try read(.anthropic, #"{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#) }
        #expect(throws: AIError.provider("Bad")) { try read(.openai, #"{"type":"response.failed","response":{"error":{"message":"Bad"}}}"#) }
        #expect(throws: AIError.badResponse) { try read(.google, "{oops") }
        #expect(try WireFormat.events(.openai, line: "event: ping").isEmpty)
        #expect(try read(.openai, "[DONE]").isEmpty)
    }
}

@Suite struct ModelListTests {
    @Test func openAI() throws {
        let json = #"{"data":[{"id":"gpt-6-luna","created":1},{"id":"gpt-6.3-astra","created":9},{"id":"gpt-6.3-astra-2026-12-01","created":8},{"id":"gpt-realtime","created":7},{"id":"gpt-4o-audio-preview","created":6},{"id":"text-embedding-3-small","created":5},{"id":"gpt-3.5-turbo","created":0}]}"#
        let models = try WireFormat.parseModels(.openai, data: Data(json.utf8))
        #expect(models.map(\.name) == ["GPT-6.3 Astra", "GPT-6 Luna"])
    }
    @Test func anthropic() throws {
        let json = #"{"data":[{"id":"claude-opus-5-6","display_name":"Claude Opus 5.6","capabilities":{"image_input":{"supported":true}}},{"id":"x","display_name":"X","capabilities":{"image_input":{"supported":false}}}]}"#
        #expect(try WireFormat.parseModels(.anthropic, data: Data(json.utf8)).map(\.name) == ["Claude Opus 5.6"])
    }
    @Test func google() throws {
        let json = #"{"models":[{"name":"models/gemini-3.8-flash","displayName":"Gemini 3.8 Flash","supportedGenerationMethods":["generateContent"]},{"name":"models/gemini-embedding-1","supportedGenerationMethods":["embedContent"]},{"name":"models/gemini-3.8-flash-tts","supportedGenerationMethods":["generateContent"]}]}"#
        #expect(try WireFormat.parseModels(.google, data: Data(json.utf8)).map(\.model) == ["gemini-3.8-flash"])
    }
    @Test func chatGPT() throws {
        let json = #"{"models":[{"slug":"gpt-6.2-sol","display_name":"GPT-6.2 Sol","visibility":"list"},{"slug":"internal","display_name":"X","visibility":"hide"}]}"#
        #expect(try WireFormat.parseModels(.chatgpt, data: Data(json.utf8)).map(\.name) == ["GPT-6.2 Sol"])
    }
    @Test func deepSeek() throws {
        let json = #"{"object":"list","data":[{"id":"deepseek-flash"},{"id":"deepseek-pro"}]}"#
        #expect(try WireFormat.parseModels(.deepseek, data: Data(json.utf8)).map(\.name) == ["DeepSeek V4.1 Flash"])
    }
    @Test func openCodeGo() throws {
        let json = #"{"data":[{"id":"kimi","name":"Kimi","type":"chat","modalities":{"input":["text","image/png"]}},{"id":"glm","name":"GLM","type":"chat","modalities":{"input":["text"]}},{"id":"jev","name":"Jev","type":"decision","modalities":{"input":["text","image/png"]}}]}"#
        let models = try WireFormat.parseModels(.opencodeGo, data: Data(json.utf8))
        // Neither the ones that only read text nor the ones that only decide.
        #expect(models.map(\.name) == ["Kimi"])
    }
    @Test func freeGoModelsAndOldClaudesAreLeftOut() throws {
        let go = #"{"data":[{"id":"free","type":"chat","modalities":{"input":["text","image/png"]},"cost":{"text":{"input":{"price":0}}},"go":{"training":true}},{"id":"paid","type":"chat","modalities":{"input":["text","image/png"]},"cost":{"text":{"input":{"price":0.07}}},"go":{"training":false}}]}"#
        #expect(try WireFormat.parseModels(.opencodeGo, data: Data(go.utf8)).map(\.model) == ["paid"])
        let old = ["claude-opus-4-8", "claude-opus-4-7", "claude-sonnet-4-6", "claude-opus-4-6", "claude-opus-4-5-20251101", "claude-haiku-4-5-20251001", "claude-3-haiku"]
        let new = ["claude-fable-5-2", "claude-opus-5-6", "claude-opus-5", "claude-haiku-5-5", "claude-opus-5-4"]
        let list = try JSONSerialization.data(withJSONObject: ["data": (old + new).map { ["id": $0] }])
        #expect(try WireFormat.parseModels(.anthropic, data: list).map(\.model) == new)
    }
    @MainActor @Test func startsWithTheChosenModels() {
        let settings = AppSettings(defaults: UserDefaults(suiteName: "VistazoTests-\(UUID().uuidString)")!)
        let go = settings[.opencodeGo]
        #expect(go.available.count == 29 && Set(go.available.map(\.id)).count == 29)
        #expect(go.enabled.count == 8 && go.enabled.isSubset(of: go.available.map(\.id)))
        #expect(settings[.anthropic].enabled == Set(["fable-5-2", "opus-5-6", "sonnet-5-6", "haiku-5-5"].map { "anthropic/claude-" + $0 }))
    }
    @Test func onlyTheSelectionIsShown() {
        func offered(_ p: Provider, _ ids: [String]) -> [AIModel] { ids.map { AIModel(provider: p, model: $0, name: $0) } }
        #expect(WireFormat.curated(.openai, offered(.openai, ["gpt-6-luna", "gpt-5.6", "gpt-6.3-astra"])).map(\.name) == ["GPT-6.3 Astra", "GPT-6 Luna"])
        #expect(WireFormat.curated(.google, offered(.google, ["gemini-3.8-flash", "gemini-helium"])).map(\.model) == ["gemini-helium"])
        #expect(WireFormat.curated(.anthropic, offered(.anthropic, ["new"])).count == 1)
    }
    @MainActor @Test func savedListsGetTheNewDefaultsOnce() {
        let defaults = UserDefaults(suiteName: "VistazoTests-\(UUID().uuidString)")!
        func model(_ p: Provider, _ id: String) -> AIModel { AIModel(provider: p, model: id, name: id) }
        let old = AppSettings(defaults: defaults)
        let claudes = [model(.anthropic, "claude-opus-5-5"), model(.anthropic, "claude-opus-4-8")], free = model(.opencodeGo, "beam-contributor")
        old[.anthropic] = .init(hasKey: true, available: claudes, enabled: Set(claudes.map(\.id)))
        old[.opencodeGo] = .init(hasKey: true, available: [free], enabled: [free.id])
        defaults.removeObject(forKey: "modelDefaults")

        let new = AppSettings(defaults: defaults)
        #expect(new[.anthropic].available.map(\.model) == ["claude-opus-5-5"] + Provider.anthropic.suggestedModels.map(\.model))
        #expect(new.models(.anthropic).count == 4)
        #expect(new[.opencodeGo].available.count == 29 && new.models(.opencodeGo).count == 8)
        #expect(!new[.google].hasKey)
        // From then on, the user decides.
        new[.anthropic].enabled = ["anthropic/claude-opus-5-5"]
        new[.opencodeGo].enabled = ["opencode-go/hy4"]
        let later = AppSettings(defaults: defaults)
        #expect(later.models(.anthropic).map(\.model) == ["claude-opus-5-5"] && later.models(.opencodeGo).map(\.model) == ["hy4"])
        // The version before this one had GLM-5.3 on; the other choices stay.
        later[.opencodeGo].available.append(model(.opencodeGo, "glm-5.3"))
        later[.opencodeGo].enabled = ["opencode-go/hy4", "opencode-go/glm-5.3"]
        later[.anthropic].enabled = ["anthropic/claude-opus-5-5"]
        defaults.set(try! JSONEncoder().encode(1), forKey: "modelDefaults")
        let last = AppSettings(defaults: defaults)
        #expect(last[.opencodeGo].available.count == 29 && last[.opencodeGo].enabled == ["opencode-go/hy4"])
        #expect(last[.anthropic].enabled == ["anthropic/claude-opus-5-5"])
    }
    @Test func aWithheldKeyIsNotAMissingKey() {
        #expect(Keychain.problem(errSecSuccess, .missingKey(.opencodeGo), replaced: false) == nil)
        #expect(Keychain.problem(errSecItemNotFound, .missingKey(.opencodeGo), replaced: true) as? AIError == .missingKey(.opencodeGo))
        #expect(Keychain.problem(errSecAuthFailed, .missingKey(.opencodeGo), replaced: true) as? AIError == .appReplaced)
        #expect((Keychain.problem(errSecAuthFailed, .missingKey(.opencodeGo), replaced: false) as NSError?)?.domain == NSOSStatusErrorDomain)
    }
    @Test func requestsWithoutPictures() throws {
        for p in Provider.allCases where p != .local {
            let r = try WireFormat.chat(AIModel(provider: p, model: "m", name: "m"), key: "k", messages: [ChatMessage(role: .user, text: "Hi")], image: nil)
            let body = String(decoding: r.httpBody!, as: UTF8.self)
            #expect(body.contains("Hi") && !body.contains("base64") && !body.contains("captured"), "\(p)")
        }
    }
    @Test func garbage() { #expect(throws: AIError.badResponse) { try WireFormat.parseModels(.openai, data: Data("<html>".utf8)) } }
}

/// Answers every request from the closure, without a network.
final class FakeServer: URLProtocol {
    nonisolated(unsafe) static var reply: (URLRequest) -> (Int, String) = { _ in (200, "") }
    /// Whether the connection is lost after the answer.
    nonisolated(unsafe) static var cuts: (URLRequest) -> Bool = { _ in false }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let (status, body) = Self.reply(request), isCut = Self.cuts(request)
        // Without a type, URLSession keeps the first bytes.
        let type = isCut ? ["Content-Type": "application/octet-stream"] : nil
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: type)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        if isCut {
            // The error would overtake the bytes.
            Thread.sleep(forTimeInterval: 0.1)
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            return
        }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}

    static var client: AIClient {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [FakeServer.self]
        return AIClient(session: URLSession(configuration: c))
    }
}

/// They share the fake server, so they take turns.
@Suite(.serialized) enum NetworkTests {}

extension NetworkTests {
    /// JSON allows these inside a text, and for Foundation they end a line.
    @Test static func rareLineEndingsInsideAnAnswer() async throws {
        let said = "one\u{2028}two\u{2029}three\u{85}four"
        FakeServer.reply = { _ in (200, "data: {\"type\":\"content_block_delta\",\"delta\":{\"type\":\"text_delta\",\"text\":\"\(said)\"}}\r\n\r\ndata: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"end_turn\"}}") }
        var text = ""
        for try await e in FakeServer.client.stream(Provider.anthropic.suggestedModels[0], key: "K", messages: [ChatMessage(role: .user, text: "hi")], image: nil) {
            if case .text(let t) = e { text += t }
        }
        #expect(text == said)
    }
}

/// Sends two pieces together, and ends when the test says so.
private final class PausingServer: URLProtocol, @unchecked Sendable {
    static let goOn = DispatchSemaphore(value: 0)
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let pieces = ["first ", "second"].map { "data: {\"type\":\"content_block_delta\",\"delta\":{\"type\":\"text_delta\",\"text\":\"\($0)\"}}\n\n" }
        // Without a type, URLSession keeps the first bytes to guess it.
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/event-stream"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(pieces.joined().utf8))
        DispatchQueue.global().async { [self] in
            _ = Self.goOn.wait(timeout: .now() + 30)
            client?.urlProtocol(self, didLoad: Data("data: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"end_turn\"}}\n\n".utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }
}

@MainActor @Suite struct PauseTests {
    @Test func everythingSaidIsShownWhileTheModelPauses() async throws {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [PausingServer.self]
        let folder = FileManager.default.temporaryDirectory.appending(path: "VistazoTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let settings = CanvasTests.settings()
        settings.webSearch = false
        let s = ChatSession(conversation: Conversation(withoutCapture: true), captureData: nil, settings: settings, history: HistoryStore(folder: folder),
                            client: AIClient(session: URLSession(configuration: c)), key: { _ in "K" })
        s.setPrivate(true)
        settings.modelID = Provider.anthropic.suggestedModels[0].id
        s.send("hi")
        for _ in 0..<300 where s.partial != "first second" && s.isAnswering { try await Task.sleep(for: .milliseconds(10)) }
        #expect(s.isAnswering && s.partial == "first second")
        PausingServer.goOn.signal()
        for _ in 0..<500 where s.isAnswering { try await Task.sleep(for: .milliseconds(20)) }
        #expect(s.conversation.messages.last?.text == "first second")
    }
}

extension NetworkTests {
@MainActor @Suite(.serialized) struct ChatSessionTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "VistazoTests-\(UUID().uuidString)")
    private let settings: AppSettings
    private let history: HistoryStore

    init() {
        settings = AppSettings(defaults: UserDefaults(suiteName: "VistazoTests-\(UUID().uuidString)")!)
        settings[.anthropic].hasKey = true
        history = HistoryStore(folder: folder)
    }

    private func session() -> ChatSession {
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!
        return ChatSession(captureData: png, settings: settings, history: history, client: FakeServer.client, key: { _ in "KEY" })
    }
    private func settle(_ s: ChatSession) async throws {
        for _ in 0..<200 where s.isAnswering { try await Task.sleep(for: .milliseconds(20)) }
        try #require(!s.isAnswering)
    }
    private static let answer = """
        data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"It is "}}

        data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"a door."}}

        data: {"type":"message_delta","delta":{"stop_reason":"end_turn"}}


        """

    @Test func answersAndRemembers() async throws {
        FakeServer.reply = { _ in (200, Self.answer) }
        let s = session()
        s.send("What is it?")
        try await settle(s)
        #expect(s.error == nil)
        #expect(s.conversation.messages.map(\.text) == ["What is it?", "It is a door."])
        let reloaded = HistoryStore(folder: folder)
        #expect(reloaded.conversations.map(\.title) == ["What is it?"])
        #expect(reloaded.capture(s.conversation.id) == s.captureData)
    }

    /// Its window was cleared or closed.
    @Test func anAnswerArrivesEvenIfNobodyShowsIt() async throws {
        FakeServer.reply = { _ in (200, Self.answer) }
        weak var gone: ChatSession?
        do {
            let s = session()
            gone = s
            s.send("What is it?")
        }
        for _ in 0..<200 where gone != nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(gone == nil && history.conversations.first?.messages.map(\.text) == ["What is it?", "It is a door."])
    }

    @Test func startsWithOnlyText() async throws {
        nonisolated(unsafe) var bodies: [String] = []
        FakeServer.reply = { r in
            bodies.append(r.httpBodyStream.map { stream in
                stream.open(); defer { stream.close() }
                var data = Data(), buffer = [UInt8](repeating: 0, count: 65536)
                while case let n = stream.read(&buffer, maxLength: buffer.count), n > 0 { data.append(contentsOf: buffer[..<n]) }
                return String(decoding: data, as: UTF8.self)
            } ?? "")
            return (200, Self.answer)
        }
        let s = ChatSession(conversation: Conversation(withoutCapture: true), captureData: nil, settings: settings, history: history, client: FakeServer.client, key: { _ in "KEY" })
        s.send("How many doors?")
        try await settle(s)
        #expect(s.error == nil && s.conversation.messages.count == 2)
        #expect(bodies.last?.contains("How many doors?") == true && bodies.last?.contains("\"image\"") == false && bodies.last?.contains("captured part") == false)
        // It goes on from the history, now with a picture.
        let saved = try #require(HistoryStore(folder: folder).conversations.first)
        #expect(saved.withoutCapture == true && history.cover(saved) == nil)
        let next = ChatSession(conversation: saved, captureData: nil, isSaved: true, settings: settings, history: history, client: FakeServer.client, key: { _ in "KEY" })
        next.attach(CanvasTests.wallpaper(40, 30))
        next.send("And here?")
        try await settle(next)
        #expect(next.error == nil && bodies.last?.contains("\"image\"") == true && bodies.last?.contains("captured part") == true)
        #expect(history.cover(next.conversation) != nil)
        // A capture that was lost is not the same as none.
        let broken = ChatSession(captureData: nil, settings: settings, history: history, client: FakeServer.client, key: { _ in "KEY" })
        broken.send("What is it?")
        try await settle(broken)
        #expect(broken.error != nil)
    }

    @Test func failureCanBeRetried() async throws {
        FakeServer.reply = { _ in (401, #"{"type":"error","error":{"message":"invalid x-api-key"}}"#) }
        let s = session()
        s.send("Hi")
        try await settle(s)
        #expect(s.error?.contains("invalid x-api-key") == true)
        #expect(s.canRetry)
        FakeServer.reply = { _ in (200, Self.answer) }
        s.answer()
        try await settle(s)
        #expect(s.error == nil && s.conversation.messages.count == 2)
    }

    @Test func addedPicturesAreSentSavedAndKept() async throws {
        let picture = CanvasTests.wallpaper(40, 30), png = try #require(ImageFile.png(picture))
        FakeServer.reply = { _ in (500, "") }
        let s = session()
        s.send("One")
        try await settle(s)
        s.attach(picture)
        s.attach(picture)
        s.detach(s.pending[0].id)
        s.send("Two")
        #expect(s.pending.isEmpty)
        try await settle(s)
        // The question that failed is replaced, but its picture stays.
        await s.attach(files: [png])
        FakeServer.reply = { _ in (200, Self.answer) }
        s.send("Three")
        try await settle(s)
        #expect(s.error == nil && s.conversation.messages.map(\.text) == ["Three", "It is a door."])
        let names = try #require(s.conversation.messages[0].images)
        #expect(names.count == 2)
        let store = HistoryStore(folder: folder)
        let again = SessionPool(settings: settings, history: store).session(for: store.conversations[0])
        #expect(names.allSatisfy { again.picture($0)?.image.width == 40 } && store.size() > 0)
        store.delete([s.conversation.id])
        #expect(store.image(names[0], of: s.conversation.id) == nil)

        await s.attach(files: [Data("not a picture".utf8)])
        #expect(s.error != nil && s.pending.isEmpty)
        while s.canAttach { s.attach(picture) }
        s.attach(picture)
        #expect(1 + 2 + s.pending.count == ChatSession.maxPictures)
    }

    @Test func privatePicturesStayPrivateWhenHistoryIsEnabled() async throws {
        FakeServer.reply = { _ in (200, Self.answer) }
        settings.keepHistory = false
        let s = session()
        s.attach(CanvasTests.wallpaper(40, 30))
        s.send("One")
        try await settle(s)
        settings.keepHistory = true
        s.send("Two")
        try await settle(s)
        #expect(s.conversation.messages.count == 4)
        #expect(!s.savesHistory)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func savedConversationStopsSavingAfterPrivateTurn() async throws {
        FakeServer.reply = { _ in (200, Self.answer) }
        defer { try? FileManager.default.removeItem(at: folder) }
        let s = session()
        s.send("Saved")
        try await settle(s)
        let original = HistoryStore(folder: folder).conversations
        #expect(original.first?.messages.count == 2)
        settings.keepHistory = false
        s.attach(CanvasTests.wallpaper(40, 30))
        s.send("Private")
        settings.keepHistory = true
        try await settle(s)
        s.send("Still private")
        try await settle(s)
        let reloaded = HistoryStore(folder: folder)
        #expect(reloaded.conversations == original)
        let name = try #require(s.conversation.messages[2].images?.first)
        #expect(reloaded.image(name, of: s.conversation.id) == nil)
        let next = session()
        next.send("New chat")
        try await settle(next)
        #expect(HistoryStore(folder: folder).conversations.count == 2)
    }

    @Test func deleteAllIncludesUnreadableAndIncompleteHistory() throws {
        let manager = FileManager.default
        defer { try? manager.removeItem(at: folder) }
        try history.save(Conversation())
        for corrupt in [true, false] {
            let dir = folder.appending(path: UUID().uuidString)
            try manager.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data([1]).write(to: dir.appending(path: "capture.png"))
            if corrupt { try Data([2]).write(to: dir.appending(path: "conversation.json")) }
        }
        let unrelated = UUID().uuidString
        try Data().write(to: folder.appending(path: unrelated))
        let loaded = HistoryStore(folder: folder)
        #expect(loaded.conversations.count == 1)
        try loaded.deleteAll()
        #expect(loaded.conversations.isEmpty)
        #expect(try manager.contentsOfDirectory(atPath: folder.path) == [unrelated])
    }

    @Test func aCutConnectionIsNotACompleteAnswer() async throws {
        FakeServer.reply = { _ in (200, Self.answer.components(separatedBy: "\n\n")[0] + "\n\n") }
        let s = session()
        s.send("Hi")
        try await settle(s)
        #expect(s.conversation.messages.last?.notice == .stopped)
        #expect(s.error != nil)
    }

    @Test func planLimitAndEndedSession() async throws {
        settings[.chatgpt].hasKey = true
        settings.modelID = "chatgpt/gpt-6.2-sol"
        FakeServer.reply = { _ in (429, #"{"error":{"code":"subscription_sharing_usage_limit_exceeded","message":"limit"}}"#) }
        let s = session()
        s.send("Hi")
        try await settle(s)
        #expect(s.reachedPlanLimit && s.canRetry)

        let ended = ChatSession(captureData: s.captureData, settings: settings, history: history, client: FakeServer.client, key: { _ in throw AIError.signedOut })
        ended.send("Hi")
        try await settle(ended)
        #expect(!ended.reachedPlanLimit && ended.error != nil)
        #expect(!settings[.chatgpt].hasKey)
    }

    @Test func privateChatDoesNotPersistOrAffectOtherChats() async throws {
        FakeServer.reply = { _ in (200, Self.answer) }
        defer { try? FileManager.default.removeItem(at: folder) }
        let s = session()
        s.setPrivate(true)
        s.setPrivate(false)
        #expect(s.savesHistory)
        s.setPrivate(true)
        s.attach(CanvasTests.wallpaper(40, 30))
        s.send("Private")
        s.setPrivate(false)
        try await settle(s)
        #expect(s.isPrivate && s.hasPrivateTurns && s.conversation.messages.count == 2)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        let other = session()
        other.send("Public")
        try await settle(other)
        other.setPrivate(true)
        other.send("Private follow-up")
        try await settle(other)
        let saved = HistoryStore(folder: folder).conversations
        #expect(settings.keepHistory && saved.count == 1)
        #expect(saved.first?.title == "Public" && saved.first?.messages.count == 2)
    }

    @Test func historyCanBeOff() async throws {
        FakeServer.reply = { _ in (200, Self.answer) }
        settings.keepHistory = false
        let s = session()
        s.send("Secret")
        try await settle(s)
        #expect(history.conversations.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func deletedConversationsStayDeleted() async throws {
        FakeServer.reply = { _ in (200, Self.answer) }
        let s = session()
        s.send("Hi")
        history.delete([s.conversation.id])
        try await settle(s)
        #expect(HistoryStore(folder: folder).conversations.isEmpty)
    }

    @Test func deferredHistoryLoadsCurrentEntriesAndSmallCovers() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = Conversation()
        let png = try #require(ImageFile.png(CanvasTests.wallpaper(640, 480)))
        try history.save(first, capture: png)
        let deferred = HistoryStore(folder: folder, loadImmediately: false)
        #expect(deferred.isLoading && deferred.conversations.isEmpty)
        let second = Conversation(withoutCapture: true)
        try deferred.save(second)
        await deferred.load()
        #expect(!deferred.isLoading)
        #expect(Set(deferred.conversations.map(\.id)) == [first.id, second.id])
        let small = await deferred.thumbnail(first)
        #expect(small?.width == 160 && small?.height == 120)
        #expect(deferred.capture(first.id) == png)
        let missing = await deferred.thumbnail(second)
        #expect(missing == nil)
    }

    @Test func pruneAndSearch() throws {
        var old = Conversation(messages: [ChatMessage(role: .user, text: "Función antigua")])
        old.updated = .now.addingTimeInterval(-40 * 86400)
        let new = Conversation(messages: [ChatMessage(role: .user, text: "New one")])
        try history.save(old); try history.save(new)
        #expect(history.conversations.map(\.id) == [new.id, old.id])
        #expect(old.matches("funcion") && !old.matches("funcion nueva"))
        history.prune(days: 0)
        #expect(history.conversations.count == 2)
        history.prune(days: 30, keeping: Set(history.conversations.map(\.id)))
        #expect(history.conversations.count == 2)
        history.prune(days: 30)
        #expect(HistoryStore(folder: folder).conversations.map(\.id) == [new.id])
    }

    @Test func refreshKeepsValidChoices() {
        settings[.anthropic].enabled = ["anthropic/claude-opus-5-6", "anthropic/gone"]
        settings.update(.anthropic, available: Provider.anthropic.suggestedModels)
        #expect(settings.models(.anthropic).map(\.model) == ["claude-opus-5-6"])
        settings.update(.anthropic, available: [AIModel(provider: .anthropic, model: "next", name: "Next")])
        #expect(settings.currentModel?.model == "next")
    }
}
}

/// Every text in the code has a Spanish translation.
@Test func spanishIsComplete() throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let spanish = try #require(NSDictionary(contentsOf: root.appending(path: "Resources/es.lproj/Localizable.strings")) as? [String: String])
    let pattern = try Regex(#"(?:String\(localized: |Text\(|Button\(|Toggle\(|Picker\(|LabeledContent\(|SettingFooter\(|Section\(|Label\(|Link\(|TextField\(|SecureField\(|Toast\.show\(|\.help\(|button\(|note\(|ok\(|accessibilityLabel\(|ContentUnavailableView\(|confirmationDialog\(|prompt: |label\()"((?:[^"\\]|\\.)+)""#)
    var missing: Set<String> = []
    for case let file as URL in FileManager.default.enumerator(at: root.appending(path: "Sources"), includingPropertiesForKeys: nil)! where file.pathExtension == "swift" {
        for match in try String(contentsOf: file, encoding: .utf8).matches(of: pattern) {
            let text = String(match.output[1].substring ?? "")
            guard text.contains(where: \.isLetter), !text.hasPrefix("·"), !text.hasPrefix("\\(") || text.contains("days") else { continue }
            let key = text.replacing(#/\\\([^()]*(?:\([^()]*\)[^()]*)*\)/#, with: "%@")
            if spanish[key] == nil, spanish[key.replacingOccurrences(of: "%@", with: "%lld")] == nil { missing.insert(key) }
        }
    }
    // These are not written inside a view.
    #expect(InkColor.names.count == InkColor.palette.count)
    for name in InkColor.names + Tool.allCases.map(\.title) {
        guard let key = Mirror(reflecting: name).children.first(where: { $0.label == "key" })?.value as? String else { continue }
        if spanish[key] == nil { missing.insert(key) }
    }
    #expect(missing.isEmpty, "\(missing.sorted())")
}

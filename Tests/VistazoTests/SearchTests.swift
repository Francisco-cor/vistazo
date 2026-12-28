import Foundation
import Testing
@testable import Vistazo

/// Brave with an invented page; the other requests are not touched.
final class FakeBrave: URLProtocol {
    static let page = #"{"grounding":{"generic":[{"url":"https://bun.sh/blog","title":"Bun 7.7.3 is out","snippets":["Bun v7.7.3 is the latest stable version, released yesterday."]},{"url":"file:///etc/passwd","title":"No","snippets":[]},{"url":"https://example.com/b","title":"Other","snippets":["Nothing useful."]}],"map":[]},"sources":{"https://bun.sh/blog":{"age":["Saturday","2026-12-26","1 day ago"]}}}"#
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host() == "api.search.brave.com" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(Self.page.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
    static var session: URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [FakeBrave.self]
        return URLSession(configuration: c)
    }
}

@Suite struct SearchFormatTests {
    private func body(_ p: Provider, _ search: WebSearch?) throws -> String {
        let r = try WireFormat.chat(AIModel(provider: p, model: "m", name: "m"), key: "k", messages: [ChatMessage(role: .user, text: "Hi")], image: nil, search: search)
        return String(decoding: r.httpBody!, as: UTF8.self)
    }
    @Test func eachProviderHasItsTool() throws {
        for (p, tool) in [(Provider.openai, #""type":"web_search""#), (.chatgpt, #""type":"web_search""#), (.anthropic, "web_search_20250305"), (.google, "google_search"), (.deepseek, "deepseek_web_search")] {
            #expect(p.searchesTheWeb)
            #expect(try body(p, .builtIn).contains(tool) && body(p, .builtIn).contains("Today is 20"), "\(p)")
            #expect(try !body(p, nil).contains("tools") && !body(p, nil).contains("search"), "\(p)")
        }
        #expect(!Provider.opencodeGo.searchesTheWeb && !Provider.local.searchesTheWeb)
        #expect(try body(.opencodeGo, .brave(key: "SECRET")).contains(#""name":"web_search""#) && !body(.opencodeGo, .brave(key: "SECRET")).contains("SECRET"))
    }

    @Test func eachProviderTellsItsSources() throws {
        func read(_ p: Provider, _ json: String) throws -> [WireFormat.Event] { try WireFormat.events(p, line: "data: " + json) }
        let source = WireFormat.Event.source(try #require(WebSource("https://a.com/x", title: "A")))
        #expect(try read(.openai, #"{"type":"response.output_item.done","item":{"type":"web_search_call","action":{"type":"search","queries":["bun"]}}}"#) == [.searching("bun")])
        #expect(try read(.openai, #"{"type":"response.output_item.added","item":{"type":"message"}}"#).isEmpty)
        #expect(try read(.openai, #"{"type":"response.output_text.annotation.added","annotation":{"type":"url_citation","url":"https://a.com/x","title":"A"}}"#) == [source])
        #expect(try read(.anthropic, #"{"type":"content_block_start","content_block":{"type":"server_tool_use","name":"web_search"}}"#) == [.searching(nil)])
        #expect(try read(.anthropic, #"{"type":"content_block_delta","delta":{"type":"citations_delta","citation":{"url":"https://a.com/x","title":"A"}}}"#) == [source])
        #expect(try read(.google, #"{"candidates":[{"content":{"parts":[{"text":"Yes"}]},"finishReason":"STOP","groundingMetadata":{"groundingChunks":[{"web":{"uri":"https://a.com/x","title":"A"}}],"searchEntryPoint":{"renderedContent":"<b>"}}}]}"#)
            == [.text("Yes"), source, .suggestions("<b>"), .end(nil)])
        #expect(try read(.deepseek, #"{"choices":[{"delta":{},"server_tool_event":{"type":"call_started","step":0,"call":{"action":{"type":"search","queries":["bun"]}}}}]}"#) == [.searching("bun")])
        #expect(try read(.deepseek, #"{"choices":[{"delta":{"annotations":[{"type":"url_citation","url_citation":{"url":"https://a.com/x","title":"A"}}]},"finish_reason":"stop"}]}"#) == [source, .end(nil)])
    }

    @Test func onlyWebPagesAreSources() {
        #expect(WebSource("file:///etc/passwd", title: "x") == nil && WebSource("javascript:alert(1)", title: "x") == nil && WebSource(nil, title: "x") == nil)
        #expect(WebSource("https://www.bun.sh/a", title: "Bun", number: 2)?.label == "2 bun.sh")
        #expect(WebSource("https://vertexaisearch.cloud.google.com/z", title: "uefa.com")?.label == "uefa.com")
    }

    @Test func queries() {
        func user(_ t: String) -> ChatMessage { ChatMessage(role: .user, text: t) }
        let one = user("Who won the 2024 European cup?"), answer = ChatMessage(role: .assistant, text: "Spain")
        #expect(BraveSearch.query([one, answer, user("And in 2020?")]) == "Who won the 2024 European cup? And in 2020?")
        #expect(BraveSearch.query([one, answer, user("What is the latest version of Bun?")]) == "What is the latest version of Bun?")
        let long = BraveSearch.fit(String(repeating: "word ", count: 300))
        #expect(long.split(separator: " ").count <= 75 && long.count <= 600)
    }
}

extension NetworkTests {
@MainActor @Suite(.serialized) struct SearchTests {
    @Test func theModelSearchesAndTheSourcesAreKept() async throws {
        let folder = URL.temporaryDirectory.appending(path: "VistazoTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let settings = AppSettings(defaults: UserDefaults(suiteName: "VistazoTests-\(UUID().uuidString)")!)
        settings[.opencodeGo].hasKey = true
        settings.webSearch = true
        nonisolated(unsafe) var asked = 0, searched = 0, bodies: [String] = []
        FakeServer.reply = { r in
            if r.url?.host() == "api.search.brave.com" {
                searched += 1
                return r.value(forHTTPHeaderField: "X-Subscription-Token") == "BRAVE" ? (200, FakeBrave.page) : (401, "{}")
            }
            asked += 1
            bodies.append(r.httpBodyStream.map { stream in
                stream.open(); defer { stream.close() }
                var data = Data(), buffer = [UInt8](repeating: 0, count: 65536)
                while case let n = stream.read(&buffer, maxLength: buffer.count), n > 0 { data.append(contentsOf: buffer[..<n]) }
                return String(decoding: data, as: UTF8.self)
            } ?? "")
            return (200, asked % 2 == 1 && bodies.last!.contains("tools") ? """
                data: {"choices":[{"delta":{"reasoning_content":"Hmm","content":"Let me look."}}]}

                data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c1","function":{"name":"web_search","arguments":"{\\"que"}}]}}]}

                data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"ry\\": \\"bun version\\"}"}}]},"finish_reason":"tool_calls"}]}


                """ : """
                data: {"choices":[{"delta":{"content":"It is 7.7.3 [1]."},"finish_reason":"stop"}]}


                """)
        }
        func session(_ key: String) -> ChatSession {
            ChatSession(conversation: Conversation(withoutCapture: true), captureData: nil, settings: settings, history: HistoryStore(folder: folder),
                        client: FakeServer.client, key: { _ in "KEY" }, searchKey: { key })
        }
        func settle(_ s: ChatSession) async throws {
            for _ in 0..<200 where s.isAnswering { try await Task.sleep(for: .milliseconds(20)) }
            try #require(!s.isAnswering)
        }
        // Without a Brave key it answers without searching.
        #expect(!settings.canSearch)
        var s = session("BRAVE")
        s.send("Latest Bun?")
        try await settle(s)
        #expect(searched == 0 && s.conversation.messages.last?.text == "It is 7.7.3 [1].")

        settings.hasSearchKey = true
        (asked, bodies) = (0, [])
        s = session("BRAVE")
        s.send("Latest Bun?")
        try await settle(s)
        #expect(s.error == nil && searched == 1 && asked == 2 && s.search == nil)
        #expect(s.conversation.messages.last?.text == "Let me look.\n\nIt is 7.7.3 [1].")
        #expect(bodies.last?.contains("7.7.3 is the latest") == true && bodies.last?.contains(#""tool_call_id":"c1""#) == true && bodies.last?.contains(#""reasoning_content":"Hmm""#) == true)
        // Only the page that the answer mentions, also after reopening.
        let saved = try #require(HistoryStore(folder: folder).conversations.first { $0.id == s.conversation.id })
        #expect(saved.messages.last?.sources?.map(\.label) == ["1 bun.sh"])

        asked = 0
        s = session("WRONG")
        s.send("Latest Bun?")
        try await settle(s)
        #expect(s.error == AIError.search(status: 401, message: "").localizedDescription && s.canRetry)

        // A model that never stops asking for searches gets five.
        (asked, searched) = (0, 0)
        FakeServer.reply = { r in
            if r.url?.host() == "api.search.brave.com" { searched += 1; return (200, FakeBrave.page) }
            return (200, "data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"c\",\"function\":{\"name\":\"web_search\",\"arguments\":\"{\\\"query\\\":\\\"x\\\"}\"}}]},\"finish_reason\":\"tool_calls\"}]}\n\n")
        }
        s = session("BRAVE")
        s.send("Latest Bun?")
        try await settle(s)
        #expect(searched == BraveSearch.limit && s.error != nil && s.canRetry)
    }
}
}

/// Real requests; Brave is the invented one unless BRAVE_API_KEY is set. See LiveTests for the other keys.
@MainActor @Suite struct LiveSearchTests {
    nonisolated static let models = LiveTests.providers.filter { $0 != .google || ProcessInfo.processInfo.environment["VISTAZO_LIVE_GOOGLE"] != nil }.flatMap { p in
        p.suggestedModels.filter { m in ProcessInfo.processInfo.environment["VISTAZO_LIVE_MODEL"].map { $0 == m.model } ?? p.defaultModels.contains(m.id) }
    }
    private static let question = "What is the latest stable version of the Bun runtime? Search the web. One sentence."

    private func ask(_ model: AIModel, _ client: AIClient, key: String) async throws -> (text: String, searches: Int, sources: [WebSource]) {
        let brave = ProcessInfo.processInfo.environment["BRAVE_API_KEY"] ?? "FAKE"
        var text = "", searches = 0, sources: [WebSource] = []
        for try await event in client.stream(model, key: key, messages: [ChatMessage(role: .user, text: Self.question)], image: nil,
                                             search: model.provider.searchesTheWeb ? .builtIn : .brave(key: brave)) {
            switch event {
            case .text(let t): text += t
            case .searching: searches += 1
            case .source(let s): sources.append(s)
            default: break
            }
        }
        print(model.name, searches, text, sources.map(\.label))
        return (text, searches, sources)
    }
    private var client: AIClient {
        AIClient(session: ProcessInfo.processInfo.environment["BRAVE_API_KEY"] == nil ? FakeBrave.session : URLSession(configuration: .ephemeral))
    }

    @Test(arguments: models) func searches(model: AIModel) async throws {
        let r = try await ask(model, client, key: LiveTests.key(model.provider)!)
        #expect(r.searches > 0 && !r.sources.isEmpty && !r.text.isEmpty, "\(model.model)")
        if !model.provider.searchesTheWeb, ProcessInfo.processInfo.environment["BRAVE_API_KEY"] == nil { #expect(r.text.contains("7.7.3"), "\(model.model)") }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VISTAZO_LOCAL_HELPER"] != nil), arguments: LocalModel.catalog.filter { $0.id == ProcessInfo.processInfo.environment["VISTAZO_LIVE_MODEL"] })
    func localSearches(item: LocalModel) async throws {
        let env = ProcessInfo.processInfo.environment
        var c = client
        c.local = LocalRunner(helper: URL(filePath: env["VISTAZO_LOCAL_HELPER"]!), folder: URL(filePath: env["VISTAZO_LOCAL_MODELS"]!))
        let r = try await ask(item.model, c, key: "")
        #expect(r.text.contains("7.7.3") && !r.sources.isEmpty)
    }
}

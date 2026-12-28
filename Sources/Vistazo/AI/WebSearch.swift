import Foundation
import NaturalLanguage

/// How a model finds out what it does not know.
enum WebSearch: Equatable {
    /// Its provider searches.
    case builtIn
    /// Vistazo searches, with the user's key.
    case brave(key: String)
}

/// A page behind an answer.
struct WebSource: Codable, Hashable, Identifiable {
    var url: URL
    var title: String
    /// How the answer refers to it: [1].
    var number: Int?
    var id: URL { url }

    /// Nothing but web pages: the address comes from outside.
    init?(_ address: Any?, title: Any?, number: Int? = nil) {
        guard let address = address as? String, let url = URL(string: address), url.isWeb else { return nil }
        self.url = url
        let title = (title as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.title = title.isEmpty ? url.host() ?? address : title
        self.number = number
    }

    /// "1 bun.sh"
    var label: String {
        // Google's addresses go through its own site, and the title is the real one.
        let host = url.host() ?? ""
        let site = host.hasSuffix("cloud.google.com") ? title : host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        return number.map { "\($0) \(site)" } ?? site
    }
}

extension URL {
    var isWeb: Bool { ["http", "https"].contains(scheme?.lowercased()) && host() != nil }
}

/// Brave's search, for the models whose provider has none.
struct BraveSearch {
    static let keyPage = URL(string: "https://api-dashboard.search.brave.com/app/keys")!
    /// Its account in the keychain.
    static let account = "brave-search"
    /// For one question.
    static let limit = 5

    struct Page: Equatable {
        var source: WebSource
        var date: String?
        var passages: [String]
    }
    var session: URLSession

    /// `first` is the number of the first page.
    func pages(_ query: String, key: String, tokens: Int = 8192, first: Int = 1) async throws -> [Page] {
        let query = Self.fit(query)
        guard !query.isEmpty else { return [] }
        var r = URLRequest(url: URL(string: "https://api.search.brave.com/res/v1/llm/context")!, timeoutInterval: 30)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        r.setValue(key, forHTTPHeaderField: "X-Subscription-Token")
        var body: WireFormat.JSON = ["q": query, "maximum_number_of_tokens": tokens]
        // Without it, Brave prefers pages in English.
        if let language = NLLanguageRecognizer.dominantLanguage(for: query)?.rawValue, ["es", "fr", "de", "it"].contains(language) {
            body["search_lang"] = language
        }
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await session.data(for: r)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) as? WireFormat.JSON
        guard status == 200 else {
            throw AIError.search(status: status, message: (json?["error"] as? WireFormat.JSON)?["detail"] as? String ?? "")
        }
        guard let json else { throw AIError.badResponse }
        return Self.parse(json, first: first)
    }

    static func parse(_ json: WireFormat.JSON, first: Int) -> [Page] {
        let found = (json["grounding"] as? WireFormat.JSON)?["generic"] as? [WireFormat.JSON] ?? []
        let about = json["sources"] as? [String: WireFormat.JSON] ?? [:]
        var pages: [Page] = []
        for item in found {
            guard let source = WebSource(item["url"], title: item["title"], number: first + pages.count) else { continue }
            let age = about[item["url"] as? String ?? ""]?["age"] as? [String] ?? []
            pages.append(Page(source: source, date: age.count > 1 ? age[1] : nil, passages: item["snippets"] as? [String] ?? []))
        }
        return pages
    }

    /// Brave takes up to 75 words and 600 characters.
    static func fit(_ query: String) -> String {
        String(query.split(whereSeparator: \.isWhitespace).prefix(70).joined(separator: " ").prefix(580))
    }

    /// What the model reads.
    static func text(_ pages: [Page]) -> String {
        if pages.isEmpty { return "The search found nothing." }
        return pages.map { p in
            "[\(p.source.number ?? 0)] \(p.source.title)\(p.date.map { " (\($0))" } ?? "")\n\(p.source.url.absoluteString)\n" + p.passages.joined(separator: "\n")
        }.joined(separator: "\n\n")
    }

    /// The pages that the answer mentions, or the first ones if it mentions none.
    static func cited(_ pages: [Page], in answer: String) -> [WebSource] {
        let all = pages.map(\.source)
        let cited = all.filter { s in s.number.map { answer.contains("[\($0)]") } == true || answer.contains(s.url.absoluteString) }
        return cited.isEmpty ? Array(all.prefix(3)) : cited
    }

    /// Small models are bad at deciding what to search, so it is the question itself. A short one
    /// ("and in 2025?") only makes sense after the one before.
    static func query(_ messages: [ChatMessage]) -> String {
        let questions = messages.filter { $0.role == .user }.map(\.text)
        guard let last = questions.last else { return "" }
        let isShort = last.split(whereSeparator: \.isWhitespace).count < 5
        return isShort && questions.count > 1 ? questions[questions.count - 2] + " " + last : last
    }
}

/// The searches that a model asks for while it answers, in the format of Chat Completions.
struct ToolCalls {
    private(set) var calls: [Int: (id: String, name: String, arguments: String)] = [:]
    private var text = "", reasoning = ""
    var isEmpty: Bool { calls.isEmpty }

    static let tool: WireFormat.JSON = ["type": "function", "function": [
        "name": "web_search",
        "description": "Searches the web. Returns passages of the pages it finds, each with a number, a title and an address.",
        "parameters": ["type": "object", "properties": ["query": ["type": "string"]], "required": ["query"]],
    ] as WireFormat.JSON]

    /// Reads one line of the stream; the calls come in pieces.
    mutating func read(_ line: String) {
        guard line.hasPrefix("data:"), let json = try? JSONSerialization.jsonObject(with: Data(line.dropFirst(5).utf8)) as? WireFormat.JSON,
              let delta = (json["choices"] as? [WireFormat.JSON])?.first?["delta"] as? WireFormat.JSON else { return }
        text += delta["content"] as? String ?? ""
        reasoning += delta["reasoning_content"] as? String ?? ""
        for piece in delta["tool_calls"] as? [WireFormat.JSON] ?? [] {
            let i = piece["index"] as? Int ?? 0, function = piece["function"] as? WireFormat.JSON
            var call = calls[i] ?? ("", "", "")
            if let id = piece["id"] as? String, !id.isEmpty { call.id = id }
            call.name += function?["name"] as? String ?? ""
            call.arguments += function?["arguments"] as? String ?? ""
            calls[i] = call
        }
    }

    var ordered: [(id: String, query: String)] {
        calls.sorted { $0.key < $1.key }.map { _, call in
            let arguments = try? JSONSerialization.jsonObject(with: Data(call.arguments.utf8)) as? WireFormat.JSON
            return (call.id, arguments?["query"] as? String ?? "")
        }
    }

    /// What the model said, to give it back with the results.
    var message: WireFormat.JSON {
        var m: WireFormat.JSON = ["role": "assistant", "content": text, "tool_calls": calls.sorted { $0.key < $1.key }.map { _, call in
            ["id": call.id, "type": "function", "function": ["name": call.name, "arguments": call.arguments]] as WireFormat.JSON
        }]
        // Some providers reject the message without it.
        if !reasoning.isEmpty { m["reasoning_content"] = reasoning }
        return m
    }
}

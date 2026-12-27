import Foundation

enum Provider: String, Codable, CaseIterable, Identifiable {
    case openai, anthropic, google
    var id: String { rawValue }

    var name: String {
        switch self {
        case .openai: "OpenAI (GPT)"
        case .anthropic: "Anthropic (Claude)"
        case .google: "Google (Gemini)"
        }
    }
    var keyPage: URL {
        switch self {
        case .openai: URL(string: "https://platform.openai.com/api-keys")!
        case .anthropic: URL(string: "https://platform.claude.com/settings/keys")!
        case .google: URL(string: "https://aistudio.google.com/apikey")!
        }
    }
    var baseURL: URL {
        switch self {
        case .openai: URL(string: "https://api.openai.com")!
        case .anthropic: URL(string: "https://api.anthropic.com")!
        case .google: URL(string: "https://generativelanguage.googleapis.com")!
        }
    }

    /// Shown before the first refresh; after that the list comes from the provider.
    var suggestedModels: [AIModel] {
        let list: [(String, String)] = switch self {
        case .openai: [("gpt-6.3-astra", "GPT-6.3 Astra"), ("gpt-6.2-sol", "GPT-6.2 Sol"), ("gpt-6-luna", "GPT-6 Luna")]
        case .anthropic: [("claude-opus-5-6", "Claude Opus 5.6"), ("claude-sonnet-5-6", "Claude Sonnet 5.6"), ("claude-haiku-5-5", "Claude Haiku 5.5")]
        case .google: [("gemini-4-carbon", "Gemini 4 Carbon"), ("gemini-4-neon", "Gemini 4 Neon"), ("gemini-3.8-flash", "Gemini 3.8 Flash")]
        }
        return list.map { AIModel(provider: self, model: $0.0, name: $0.1) }
    }
}

struct AIModel: Codable, Hashable, Identifiable {
    var provider: Provider
    var model: String
    var name: String
    var id: String { "\(provider.rawValue)/\(model)" }
}

struct ImageAttachment: Equatable {
    var mimeType: String
    var data: Data
}

struct ChatMessage: Codable, Identifiable, Equatable {
    enum Role: String, Codable { case user, assistant }
    var id = UUID()
    var role: Role
    var text: String
    var date = Date()
    /// Which model answered.
    var model: AIModel?
    /// Why the answer is not complete, if it is not.
    var notice: Notice?

    enum Notice: String, Codable { case truncated, refused, stopped }
}

enum AIError: LocalizedError, Equatable {
    case http(status: Int, message: String)
    case provider(String)
    case interrupted, badResponse, missingKey(Provider), badImage

    var errorDescription: String? {
        switch self {
        case .http(401, let m), .http(403, let m): String(localized: "The API key was rejected.") + " " + m
        case .http(429, let m): String(localized: "Rate limit or quota reached.") + " " + m
        case .http(let status, let m): m.isEmpty ? "HTTP \(status)" : "\(m) (HTTP \(status))"
        case .provider(let m): m
        case .interrupted: String(localized: "The connection closed before the answer was complete.")
        case .badResponse: String(localized: "The provider sent a response that could not be read.")
        case .missingKey(let p): String(localized: "There is no API key for \(p.name). Add it in Settings.")
        case .badImage: String(localized: "The image could not be prepared.")
        }
    }
}

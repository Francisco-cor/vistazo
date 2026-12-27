import Foundation

enum Provider: String, Codable, CaseIterable, Identifiable {
    case openai, chatgpt, anthropic, google, deepseek
    case opencodeGo = "opencode-go"
    case local
    var id: String { rawValue }

    var name: String {
        switch self {
        case .openai: "OpenAI (GPT)"
        case .chatgpt: String(localized: "ChatGPT plan")
        case .deepseek: "DeepSeek"
        case .opencodeGo: "OpenCode Go"
        case .local: String(localized: "On this Mac (MLX)")
        case .anthropic: "Anthropic (Claude)"
        case .google: "Google (Gemini)"
        }
    }
    var keyPage: URL {
        switch self {
        case .openai: URL(string: "https://platform.openai.com/api-keys")!
        case .chatgpt: ChatGPTAccount.usagePage
        case .deepseek: URL(string: "https://platform.deepseek.com/api_keys")!
        case .opencodeGo: URL(string: "https://opencode.ai/go")!
        case .local: URL(string: "https://huggingface.co")!
        case .anthropic: URL(string: "https://platform.claude.com/settings/keys")!
        case .google: URL(string: "https://aistudio.google.com/apikey")!
        }
    }
    var baseURL: URL {
        switch self {
        case .openai, .chatgpt: URL(string: "https://api.openai.com")!
        case .deepseek: URL(string: "https://api.deepseek.com")!
        case .opencodeGo: URL(string: "https://opencode.ai/inference/go")!
        case .local: URL(string: "https://huggingface.co")!
        case .anthropic: URL(string: "https://api.anthropic.com")!
        case .google: URL(string: "https://generativelanguage.googleapis.com")!
        }
    }

    /// Shown before the first refresh; after that the list comes from the provider.
    var suggestedModels: [AIModel] {
        let list: [(String, String)] = switch self {
        case .openai: [("gpt-6.3-astra", "GPT-6.3 Astra"), ("gpt-6.2-sol", "GPT-6.2 Sol"), ("gpt-6-luna", "GPT-6 Luna")]
        case .chatgpt: [("gpt-6.2-sol", "GPT-6.2 Sol"), ("gpt-6.1-sol", "GPT-6.1 Sol")]
        // The only DeepSeek model that looks at images.
        case .deepseek: [("deepseek-flash", "DeepSeek Flash")]
        case .opencodeGo: [("deepseek-v4.1-flash", "DeepSeek V4.1 Flash"), ("kimi-k3.1-pro", "Kimi K3.1 Pro"), ("gpt-6-luna", "GPT-6 Luna"), ("claude-haiku-5-5", "Claude Haiku 5.5")]
        // Only what is downloaded.
        case .local: []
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
    /// Only for models that run on this Mac.
    var stats: LocalStats?

    enum Notice: String, Codable { case truncated, refused, stopped }
}

enum AIError: LocalizedError, Equatable {
    case http(status: Int, message: String)
    case provider(String)
    case interrupted, badResponse, missingKey(Provider), badImage
    /// The ChatGPT session ended, or the limit of the plan was reached.
    case signedOut, planLimit
    case noLocalHelper, localStopped, badDownload

    var errorDescription: String? {
        switch self {
        case .http(401, let m): String(localized: "The API key was rejected.") + " " + m
        case .http(429, let m): String(localized: "Rate limit or quota reached.") + " " + m
        case .http(let status, let m): m.isEmpty ? "HTTP \(status)" : "\(m) (HTTP \(status))"
        case .provider(let m): m
        case .interrupted: String(localized: "The connection closed before the answer was complete.")
        case .badResponse: String(localized: "The provider sent a response that could not be read.")
        case .missingKey(let p): String(localized: "There is no API key for \(p.name). Add it in Settings.")
        case .signedOut: String(localized: "Your ChatGPT session ended. Sign in again in Settings.")
        case .planLimit: String(localized: "You reached the usage limit of your ChatGPT plan, or the one you set for Vistazo.")
        case .noLocalHelper: String(localized: "This build of Vistazo cannot run models on the Mac. It needs Apple silicon and the MLX helper.")
        case .localStopped: String(localized: "The model stopped before finishing. The Mac may not have enough free memory.")
        case .badDownload: String(localized: "A downloaded file is damaged. Try again.")
        case .badImage: String(localized: "The image could not be prepared.")
        }
    }
}

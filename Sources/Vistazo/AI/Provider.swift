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
        case .local: String(localized: "On this Mac")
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

    /// These offer dozens of models, old ones too, so the app shows only the suggested ones.
    var showsOnlySuggested: Bool { [.openai, .chatgpt, .google].contains(self) }

    /// Shown before the first refresh; after that the list comes from the provider.
    var suggestedModels: [AIModel] {
        let list: [(String, String)] = switch self {
        case .openai, .chatgpt: [("gpt-6.3-astra", "GPT-6.3 Astra"), ("gpt-6.2-sol", "GPT-6.2 Sol"), ("gpt-6.1-terra", "GPT-6.1 Terra"), ("gpt-6-luna", "GPT-6 Luna")]
        // The only DeepSeek model that looks at images.
        case .deepseek: [("deepseek-flash", "DeepSeek V4.1 Flash")]
        // Every Go model that sees images, on 27 December 2026.
        case .opencodeGo: [
            ("deepseek-v4.1-flash", "DeepSeek V4.1 Flash 1214"),
            ("grok-4.7", "Grok 4.7"),
            ("glm-5.3-flash", "GLM-5.3-Flash"),
            ("gpt-5.6-luna", "GPT-5.6 Luna"),
            ("gpt-6-luna", "GPT-6 Luna"),
            ("claude-haiku-5-5", "Claude Haiku 5.5"),
            ("kimi-k3", "Kimi K3"),
            ("mimo-v2.6-flash", "MiMo-V2.6-Flash"),
            ("mimo-v2.6-pro", "MiMo-V2.6-Pro"),
            ("minimax-m3", "MiniMax-M3"),
            ("minimax-m3.1-flash", "MiniMax M3.1 Flash"),
            ("qwen3.8-max", "Qwen3.8 Max"),
            ("qwen3.8-flash", "Qwen3.8 Flash"),
            ("qwen3.7-plus", "Qwen3.7 Plus"),
            ("kimi-k3.1-pro", "Kimi K3.1 Pro"),
            ("gemini-4-argon", "Gemini 4 Argon"),
            ("hy4", "Hy4"),
            ("qwen4-max", "Qwen4 Max"),
            ("longcat-2.5", "LongCat-2.5"),
            ("step-5", "Step 5"),
            ("hy4-flash", "Hy4.1 flash"),
            ("glm-5.4", "GLM-5.4"),
            ("minimax-m4", "MiniMax M4"),
            ("muse-ember-1.1", "Muse Ember 1.1"),
            ("deepseek-v4.1-flash-fast", "DeepSeek V4.1 Flash 1214 Fast"),
            ("kimi-k3.1-pro-fast", "Kimi K3.1 Pro Fast"),
            ("kimi-k3.2-flash", "Kimi K3.2 Flash"),
            ("subq-savant-1.4", "SubQ Savant 1.4"),
            ("subq-savant-1.5", "SubQ Savant 1.5"),
        ]
        // Only what is downloaded.
        case .local: []
        case .anthropic: [("claude-opus-5-6", "Claude Opus 5.6"), ("claude-sonnet-5-6", "Claude Sonnet 5.6"), ("claude-haiku-5-5", "Claude Haiku 5.5")]
        // Google dropped the 4 from Helium's name.
        case .google: [("gemini-4-carbon", "Gemini 4 Carbon"), ("gemini-4-neon", "Gemini 4 Neon"), ("gemini-helium", "Gemini Helium"), ("gemini-4-hydrogen", "Gemini 4 Hydrogen")]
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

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
        if self == .opencodeGo { return Self.goModels }
        let all = Effort.all
        // Name and reasoning, from the documentation of each provider.
        let list: [(String, String, [Effort])] = switch self {
        case .openai, .chatgpt: [
            ("gpt-6.3-astra", "GPT-6.3 Astra", all), ("gpt-6.2-sol", "GPT-6.2 Sol", all),
            ("gpt-6.1-terra", "GPT-6.1 Terra", [.off] + all), ("gpt-6-luna", "GPT-6 Luna", [.off] + all),
        ]
        // The only DeepSeek model that looks at images.
        case .deepseek: [("deepseek-flash", "DeepSeek V4.1 Flash", [.off, .low, .high, .max])]
        case .opencodeGo: []
        // Only what is downloaded.
        case .local: []
        case .anthropic: [
            ("claude-opus-5-6", "Claude Opus 5.6", all), ("claude-fable-5-2", "Claude Fable 5.2", all),
            ("claude-sonnet-5-6", "Claude Sonnet 5.6", all), ("claude-haiku-5-5", "Claude Haiku 5.5", [.off] + all),
        ]
        // Google dropped the 4 from Helium's name.
        case .google: [
            ("gemini-4-carbon", "Gemini 4 Carbon", [.low, .medium, .high]), ("gemini-4-neon", "Gemini 4 Neon", [.low, .medium, .high, .xhigh]),
            ("gemini-helium", "Gemini Helium", [.minimal, .low, .medium, .high, .xhigh]), ("gemini-4-hydrogen", "Gemini 4 Hydrogen", [.low, .medium, .high, .xhigh]),
        ]
        }
        return list.map { AIModel(provider: self, model: $0.0, name: $0.1, efforts: $0.2) }
    }

    /// It has its own web search. For the others, Vistazo searches with Brave.
    var searchesTheWeb: Bool { [.openai, .chatgpt, .anthropic, .google, .deepseek].contains(self) }

    /// Which of its models are on until the user decides.
    var defaultModels: Set<String> {
        let ids = self != .opencodeGo ? suggestedModels.map(\.model) : [
            // The ones that OpenCode puts first in its page.
            "step-5", "kimi-k3.1-pro", "kimi-k3.2-flash", "claude-haiku-5-5", "gpt-6-luna",
            "subq-savant-1.5", "deepseek-v4.1-flash", "hy4-flash",
        ]
        return Set(ids.map { "\(rawValue)/\($0)" })
    }

    /// The paid models that see images, of those that https://opencode.ai/go announced on 27 December 2026. "Refresh list" brings
    /// the current ones.
    private static let goModels: [AIModel] = [
        .init(provider: .opencodeGo, model: "deepseek-v4.1-flash", name: "DeepSeek V4.1 Flash 1214", efforts: [.low, .high, .max]),
        .init(provider: .opencodeGo, model: "grok-4.7", name: "Grok 4.7", efforts: [.low, .medium, .high, .xhigh]),
        .init(provider: .opencodeGo, model: "glm-5.3-flash", name: "GLM-5.3-Flash", efforts: [.low, .high, .max]),
        .init(provider: .opencodeGo, model: "gpt-5.6-luna", name: "GPT-5.6 Luna", efforts: [.off, .low, .medium, .high, .xhigh, .max]),
        .init(provider: .opencodeGo, model: "gpt-6-luna", name: "GPT-6 Luna", efforts: [.off, .low, .medium, .high, .xhigh, .max]),
        .init(provider: .opencodeGo, model: "claude-haiku-5-5", name: "Claude Haiku 5.5", efforts: [.off, .low, .medium, .high, .xhigh, .max]),
        .init(provider: .opencodeGo, model: "kimi-k3", name: "Kimi K3", efforts: [.max]),
        .init(provider: .opencodeGo, model: "mimo-v2.6-flash", name: "MiMo-V2.6-Flash", efforts: []),
        .init(provider: .opencodeGo, model: "mimo-v2.6-pro", name: "MiMo-V2.6-Pro", efforts: []),
        .init(provider: .opencodeGo, model: "minimax-m3", name: "MiniMax-M3", efforts: [.off, .on]),
        .init(provider: .opencodeGo, model: "minimax-m3.1-flash", name: "MiniMax M3.1 Flash", efforts: [.low, .medium, .high, .xhigh, .max]),
        .init(provider: .opencodeGo, model: "qwen3.8-max", name: "Qwen3.8 Max", efforts: [.off, .low, .medium, .xhigh]),
        .init(provider: .opencodeGo, model: "qwen3.8-flash", name: "Qwen3.8 Flash", efforts: [.off, .low, .medium, .xhigh]),
        .init(provider: .opencodeGo, model: "qwen3.7-plus", name: "Qwen3.7 Plus", efforts: [.off, .on]),
        .init(provider: .opencodeGo, model: "kimi-k3.1-pro", name: "Kimi K3.1 Pro", efforts: [.low, .high, .max]),
        .init(provider: .opencodeGo, model: "gemini-4-argon", name: "Gemini 4 Argon", efforts: [.low, .medium, .high]),
        .init(provider: .opencodeGo, model: "hy4", name: "Hy4", efforts: [.off, .high]),
        .init(provider: .opencodeGo, model: "qwen4-max", name: "Qwen4 Max", efforts: [.off, .low, .high, .xhigh]),
        .init(provider: .opencodeGo, model: "longcat-2.5", name: "LongCat-2.5", efforts: [.off, .on]),
        .init(provider: .opencodeGo, model: "step-5", name: "Step 5", efforts: [.low, .medium, .high, .xhigh, .max]),
        .init(provider: .opencodeGo, model: "hy4-flash", name: "Hy4.1 flash", efforts: [.off, .high]),
        .init(provider: .opencodeGo, model: "glm-5.4", name: "GLM-5.4", efforts: [.low, .high, .max]),
        .init(provider: .opencodeGo, model: "minimax-m4", name: "MiniMax M4", efforts: [.low, .medium, .high, .xhigh, .max]),
        .init(provider: .opencodeGo, model: "muse-ember-1.1", name: "Muse Ember 1.1", efforts: [.minimal, .low, .medium, .high, .xhigh, .max]),
        .init(provider: .opencodeGo, model: "deepseek-v4.1-flash-fast", name: "DeepSeek V4.1 Flash 1214 Fast", efforts: [.off, .low, .high, .max]),
        .init(provider: .opencodeGo, model: "kimi-k3.1-pro-fast", name: "Kimi K3.1 Pro Fast", efforts: [.low, .high, .max]),
        .init(provider: .opencodeGo, model: "kimi-k3.2-flash", name: "Kimi K3.2 Flash", efforts: [.low, .high, .max]),
        .init(provider: .opencodeGo, model: "subq-savant-1.4", name: "SubQ Savant 1.4", efforts: [.low, .high, .max]),
        .init(provider: .opencodeGo, model: "subq-savant-1.5", name: "SubQ Savant 1.5", efforts: [.low, .high, .max]),
    ]
}

struct AIModel: Codable, Hashable, Identifiable {
    var provider: Provider
    var model: String
    var name: String
    /// How much it can reason, when the provider's list says it; see `levels`.
    var efforts: [Effort]?
    var id: String { "\(provider.rawValue)/\(model)" }
}

struct ImageAttachment: Equatable {
    var mimeType: String
    var data: Data
}

/// Pictures added later in a conversation, by the question they belong to.
typealias AddedImages = [UUID: [ImageAttachment]]

struct ChatMessage: Codable, Identifiable, Equatable {
    enum Role: String, Codable { case user, assistant }
    var id = UUID()
    var role: Role
    var text: String
    /// Files of the pictures added to this question, apart from the capture that started it all.
    var images: [String]?
    var date = Date()
    /// Which model answered.
    var model: AIModel?
    /// Why the answer is not complete, if it is not.
    var notice: Notice?
    /// The web pages behind the answer.
    var sources: [WebSource]?
    /// Only for models that run on this Mac.
    var stats: LocalStats?

    enum Notice: String, Codable { case truncated, refused, stopped }
}

enum AIError: LocalizedError, Equatable {
    case http(status: Int, message: String)
    case provider(String)
    case interrupted, badResponse, missingKey(Provider), appReplaced, badImage
    /// The ChatGPT session ended, or the limit of the plan was reached.
    case signedOut, planLimit
    case noLocalHelper, badDownload, notUnpacked
    /// In bytes.
    case noSpace(needed: Int64, free: Int64)
    /// A model on this Mac did not start, stopped in the middle of the answer, or gave signs of having no memory.
    case localNotStarted, localStopped, localNoMemory
    /// Brave did not answer.
    case search(status: Int, message: String), missingSearchKey

    private static func size(_ bytes: Int64) -> String { bytes.formatted(.byteCount(style: .file)) }

    var errorDescription: String? {
        switch self {
        case .http(401, let m): String(localized: "The API key was rejected.") + " " + m
        case .http(429, let m): String(localized: "Rate limit or quota reached.") + " " + m
        case .http(let status, let m): m.isEmpty ? "HTTP \(status)" : "\(m) (HTTP \(status))"
        case .provider(let m): m
        case .search(401, _), .search(403, _): String(localized: "Brave Search rejected the key.")
        case .search(402, _), .search(429, _): String(localized: "You reached the limit of your Brave Search account.")
        case .search(let status, let m): String(localized: "Brave Search could not answer.") + " " + (m.isEmpty ? "HTTP \(status)" : m)
        case .missingSearchKey: String(localized: "There is no Brave Search key. Add it in Settings.")
        case .interrupted: String(localized: "The connection closed before the answer was complete.")
        case .badResponse: String(localized: "The provider sent a response that could not be read.")
        case .missingKey(let p): String(localized: "There is no API key for \(p.name). Add it in Settings.")
        case .appReplaced: String(localized: "Vistazo was updated while it was open, so macOS does not let it read your key. Quit Vistazo and open it again.")
        case .signedOut: String(localized: "Your ChatGPT session ended. Sign in again in Settings.")
        case .planLimit: String(localized: "You reached the usage limit of your ChatGPT plan, or the one you set for Vistazo.")
        case .noLocalHelper: String(localized: "This build of Vistazo cannot run models on the Mac. It needs Apple silicon and the MLX helper.")
        case .localNotStarted: String(localized: "The model could not start. Try again. If it goes on, delete it in Settings and download it again.")
        case .localStopped: String(localized: "The model stopped before finishing. Try again.")
        case .localNoMemory: String(localized: "The model ran out of memory. Close other apps or choose a smaller one.")
        case .badDownload: String(localized: "A downloaded file is damaged. Try again.")
        case .notUnpacked: String(localized: "The engine for the model was downloaded but could not be unpacked. Check the free space on the disk and try again.")
        case .noSpace(let needed, let free): String(localized: "There is not enough space on the disk: \(Self.size(needed)) needed and \(Self.size(free)) free.")
        case .badImage: String(localized: "The image could not be prepared.")
        }
    }
}

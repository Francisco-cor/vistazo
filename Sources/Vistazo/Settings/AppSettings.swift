import Carbon
import Foundation

struct Shortcut: Codable, Equatable {
    var keyCode: UInt32
    /// Carbon modifier flags.
    var modifiers: UInt32
    var key: String

    /// ⇧⌘2: macOS captures with ⇧⌘3 to ⇧⌘6, and leaves this one free.
    static let standard = Shortcut(keyCode: UInt32(kVK_ANSI_2), modifiers: UInt32(cmdKey | shiftKey), key: "2")

    static let conversation = Shortcut(keyCode: UInt32(kVK_ANSI_1), modifiers: UInt32(cmdKey | shiftKey), key: "1")

    var label: String {
        let symbols: [(Int, String)] = [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")]
        return symbols.filter { modifiers & UInt32($0.0) != 0 }.map(\.1).joined() + key.uppercased()
    }
}

struct QuickQuestion: Codable, Identifiable, Equatable {
    var id = UUID()
    var title: String
    var prompt: String

    var isReady: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static var examples: [QuickQuestion] {
        [
            QuickQuestion(title: String(localized: "Summarize"), prompt: String(localized: "Summarize the key points in this capture.")),
            QuickQuestion(title: String(localized: "Translate"), prompt: String(localized: "Translate the visible text into English, preserving its structure.")),
            QuickQuestion(title: String(localized: "Explain error"), prompt: String(localized: "Explain this error and suggest how to fix it.")),
            QuickQuestion(title: String(localized: "Extract table"), prompt: String(localized: "Convert the visible data into a Markdown table."))
        ]
    }
}

enum AcceptAction: String, CaseIterable, Codable, Identifiable {
    case copy, save, both
    var id: String { rawValue }
}

@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    struct ProviderState: Codable, Equatable {
        var hasKey = false
        /// Everything the provider offers.
        var available: [AIModel]
        /// What the ask menu shows.
        var enabled: Set<String>
    }

    // Only coordinates, for the current run of the app.
    var lastRegion: CaptureRegion?
    @Published var quickQuestions: [QuickQuestion] { didSet { store(quickQuestions, "quickQuestions") } }
    /// False when macOS did not accept the shortcut.
    @Published var captureShortcutActive = true
    @Published var conversationShortcutActive = false
    @Published var shortcut: Shortcut { didSet { store(shortcut, "shortcut") } }
    /// Seconds before a delayed capture.
    @Published var captureDelay: Int { didSet { store(captureDelay, "captureDelay") } }
    static let captureDelays = [3, 5, 10]
    @Published var acceptAction: AcceptAction { didSet { store(acceptAction, "acceptAction") } }
    @Published var saveFolder: URL { didSet { store(saveFolder, "saveFolder") } }
    @Published var keepHistory: Bool { didSet { store(keepHistory, "keepHistory") } }
    /// What happens with private conversations.
    enum PrivateChats: String, Codable { case never, locked }
    @Published var privateChats: PrivateChats { didSet { store(privateChats, "privateChats") } }
    /// 0 keeps everything.
    @Published var historyDays: Int { didSet { store(historyDays, "historyDays") } }
    /// Where captures are translated to. Empty for the language of the Mac.
    @Published var translationLanguage: String { didSet { store(translationLanguage, "translationLanguage") } }
    /// Whether the question box is open; it stays as the user left it in every capture.
    @Published var showsAsk: Bool { didSet { store(showsAsk, "showsAsk") } }
    /// Whether the models may search the web; it stays as the user left it, like `showsAsk`.
    @Published var webSearch: Bool { didSet { store(webSearch, "webSearch") } }
    @Published var hasSearchKey: Bool { didSet { store(hasSearchKey, "hasSearchKey") } }
    /// What the user chose to extract text with; `ready` says whether it can be used yet.
    @Published var textReader: TextReader { didSet { store(textReader, "textReader") } }
    @Published var modelID: String { didSet { store(modelID, "modelID") } }
    /// The reasoning the user chose, by the ID of the model.
    @Published private var efforts: [String: Effort] { didSet { store(efforts, "efforts") } }
    @Published private var states: [String: ProviderState] { didSet { store(states, "providers") } }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        func load<T: Codable>(_ key: String, _ fallback: T) -> T {
            defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) } ?? fallback
        }
        quickQuestions = load("quickQuestions", QuickQuestion.examples)
        shortcut = load("shortcut", .standard)
        let delay = load("captureDelay", 3)
        captureDelay = Self.captureDelays.contains(delay) ? delay : 3
        acceptAction = load("acceptAction", .copy)
        saveFolder = load("saveFolder", URL.picturesDirectory.appending(path: "Vistazo"))
        keepHistory = load("keepHistory", true)
        privateChats = load("privateChats", .never)
        historyDays = load("historyDays", 0)
        translationLanguage = load("translationLanguage", "")
        showsAsk = load("showsAsk", false)
        webSearch = load("webSearch", false)
        hasSearchKey = load("hasSearchKey", false)
        textReader = load("textReader", .vision)
        modelID = load("modelID", "")
        efforts = load("efforts", [:])
        states = load("providers", [:])
        // Once each: earlier versions listed old and free models, and had others switched on (1), and
        // some that do not see images (2).
        let version = load("modelDefaults", 0)
        if version < 2 {
            if version < 1, var claude = states[Provider.anthropic.rawValue] {
                claude.available.removeAll { WireFormat.isOldClaude($0.model) }
                claude.available += Provider.anthropic.suggestedModels.filter { !claude.available.contains($0) }
                claude.enabled = Provider.anthropic.defaultModels
                self[.anthropic] = claude
            }
            if let go = states[Provider.opencodeGo.rawValue] {
                states[Provider.opencodeGo.rawValue] = nil
                self[.opencodeGo].hasKey = go.hasKey
                let kept = go.enabled.intersection(self[.opencodeGo].available.map(\.id))
                if version == 1, !kept.isEmpty { self[.opencodeGo].enabled = kept }
            }
            // Neither runs `didSet` inside `init`.
            store(states, "providers")
            store(2, "modelDefaults")
        }
    }

    var locksPrivateChats: Bool { keepHistory && privateChats == .locked }

    subscript(p: Provider) -> ProviderState {
        get {
            states[p.rawValue] ?? ProviderState(available: p.suggestedModels, enabled: p.defaultModels)
        }
        set { states[p.rawValue] = newValue }
    }

    /// Models ready to use: provider with a key, model switched on.
    func models(_ p: Provider) -> [AIModel] {
        let s = self[p]
        return s.hasKey ? s.available.filter { s.enabled.contains($0.id) } : []
    }
    var usableModels: [AIModel] { Provider.allCases.flatMap(models) }
    var currentModel: AIModel? { usableModels.first { $0.id == modelID } ?? usableModels.first }

    /// How much a model will reason; nil when it offers no choice.
    func effort(of m: AIModel) -> Effort? {
        efforts[m.id].flatMap { m.levels.contains($0) ? $0 : nil } ?? m.defaultEffort
    }
    /// Switches to a model, maybe changing how much it reasons.
    func choose(_ m: AIModel, effort: Effort? = nil) {
        modelID = m.id
        if let effort { efforts[m.id] = effort }
    }

    /// Whether the current model can search: OpenCode Go and the models on this Mac need a key for that.
    var canSearch: Bool { hasSearchKey || currentModel?.provider.searchesTheWeb == true }

    /// Takes a fresh list from the provider and keeps the user's choices that still exist.
    func update(_ p: Provider, available: [AIModel]) {
        guard !available.isEmpty else { return }
        var s = self[p]
        s.available = available
        s.enabled.formIntersection(available.map(\.id))
        if s.enabled.isEmpty { s.enabled = p.defaultModels.intersection(available.map(\.id)) }
        if s.enabled.isEmpty { s.enabled = Set(available.prefix(3).map(\.id)) }
        self[p] = s
    }

    private func store<T: Codable>(_ value: T, _ key: String) {
        defaults.set(try? JSONEncoder().encode(value), forKey: key)
    }
}

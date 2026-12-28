import Carbon
import Foundation

struct Shortcut: Codable, Equatable {
    var keyCode: UInt32
    /// Carbon modifier flags.
    var modifiers: UInt32
    var key: String

    /// ⌃⇧⌘4
    static let standard = Shortcut(keyCode: UInt32(kVK_ANSI_4), modifiers: UInt32(cmdKey | controlKey | shiftKey), key: "4")

    var label: String {
        let symbols: [(Int, String)] = [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")]
        return symbols.filter { modifiers & UInt32($0.0) != 0 }.map(\.1).joined() + key.uppercased()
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

    @Published var shortcut: Shortcut { didSet { store(shortcut, "shortcut") } }
    @Published var acceptAction: AcceptAction { didSet { store(acceptAction, "acceptAction") } }
    @Published var saveFolder: URL { didSet { store(saveFolder, "saveFolder") } }
    @Published var keepHistory: Bool { didSet { store(keepHistory, "keepHistory") } }
    /// 0 keeps everything.
    @Published var historyDays: Int { didSet { store(historyDays, "historyDays") } }
    /// Whether the question box is open; it stays as the user left it in every capture.
    @Published var showsAsk: Bool { didSet { store(showsAsk, "showsAsk") } }
    /// What the user chose to extract text with; `ready` says whether it can be used yet.
    @Published var textReader: TextReader { didSet { store(textReader, "textReader") } }
    @Published var modelID: String { didSet { store(modelID, "modelID") } }
    @Published private var states: [String: ProviderState] { didSet { store(states, "providers") } }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        func load<T: Codable>(_ key: String, _ fallback: T) -> T {
            defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) } ?? fallback
        }
        shortcut = load("shortcut", .standard)
        acceptAction = load("acceptAction", .copy)
        saveFolder = load("saveFolder", URL.picturesDirectory.appending(path: "Vistazo"))
        keepHistory = load("keepHistory", true)
        historyDays = load("historyDays", 0)
        showsAsk = load("showsAsk", false)
        textReader = load("textReader", .vision)
        modelID = load("modelID", "")
        states = load("providers", [:])
        // Early versions suggested one Go model and hid those that do not see images.
        if let go = states[Provider.opencodeGo.rawValue], go.enabled == ["opencode-go/deepseek-v4.1-flash"],
           !go.available.contains(where: { $0.textOnly == true }) {
            states[Provider.opencodeGo.rawValue] = nil
            self[.opencodeGo].hasKey = go.hasKey
        }
    }

    subscript(p: Provider) -> ProviderState {
        get {
            states[p.rawValue] ?? ProviderState(available: p.suggestedModels, enabled: Set(p.suggestedModels.filter { $0.trainsOnData != true }.map(\.id)))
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

    /// Takes a fresh list from the provider and keeps the user's choices that still exist.
    func update(_ p: Provider, available: [AIModel]) {
        guard !available.isEmpty else { return }
        var s = self[p]
        s.available = available
        s.enabled.formIntersection(available.map(\.id))
        if s.enabled.isEmpty { s.enabled = Set(available.filter { $0.trainsOnData != true }.prefix(3).map(\.id)) }
        self[p] = s
    }

    private func store<T: Codable>(_ value: T, _ key: String) {
        defaults.set(try? JSONEncoder().encode(value), forKey: key)
    }
}

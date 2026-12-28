import Foundation

/// How much a model reasons before it answers. Each one accepts only some of these.
enum Effort: String, Codable, CaseIterable, Comparable {
    case off, on, minimal, low, medium, high, xhigh, max

    /// Reads what an API calls it; `nil` for a level that Vistazo does not know.
    init?(api: String) { self.init(rawValue: api == "none" ? "off" : api) }
    var api: String { self == .off ? "none" : rawValue }

    static func < (a: Effort, b: Effort) -> Bool { allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)! }
    static let all: [Effort] = [.low, .medium, .high, .xhigh, .max]

    var name: String {
        switch self {
        case .off: String(localized: "Off")
        case .on: String(localized: "On")
        case .minimal: String(localized: "Minimal")
        case .low: String(localized: "Low")
        case .medium: String(localized: "Medium")
        case .high: String(localized: "High")
        case .xhigh: String(localized: "Extra high")
        case .max: String(localized: "Maximum")
        }
    }
}

extension Effort {
    /// Tokens that a model on this Mac may spend on reasoning; after them it has to answer.
    var localBudget: Int {
        switch self {
        case .off: 0
        case .high, .xhigh, .max: 8192
        default: 4096
        }
    }
}

extension AIModel {
    /// The levels to choose from; empty when there is nothing to choose.
    var levels: [Effort] {
        if provider == .local { return LocalModel.catalog.first { $0.id == model }?.efforts ?? [] }
        // Lists saved by earlier versions do not say it.
        let known = efforts ?? provider.suggestedModels.first { $0.model == model }?.efforts ?? {
            switch provider {
            case .anthropic: Effort.all
            case .deepseek: [.off, .low, .high, .max]
            case .openai, .chatgpt, .google, .opencodeGo, .local: []
            }
        }()
        return known.count > 1 ? known.sorted() : []
    }

    /// Medium, or low when there is no medium. The models that only switch it on and off stay as their
    /// makers leave them, except on this Mac, where reasoning takes long.
    var defaultEffort: Effort? {
        let levels = levels
        return [.medium, .low].first(where: levels.contains) ?? (provider == .local ? levels.first : levels.last)
    }
}

/// Some models write their reasoning at the start of the answer, between `<think>` tags.
struct ThinkFilter {
    private var held = "", isDone = false, isTrimming = false

    /// What can be shown of a new piece of the answer.
    mutating func read(_ piece: String) -> String {
        guard !isDone else {
            guard isTrimming else { return piece }
            let text = piece.drop { $0.isWhitespace }
            isTrimming = text.isEmpty
            return String(text)
        }
        held += piece
        let start = held.drop { $0.isWhitespace }
        if "<think>".hasPrefix(start) { return "" }
        guard start.hasPrefix("<think>") else { return rest(held) }
        guard let end = start.range(of: "</think>") else { return "" }
        isDone = true
        isTrimming = true
        return read(String(start[end.upperBound...]))
    }
    /// What was held in case it was a tag.
    mutating func finish() -> String {
        guard !isDone, !held.drop(while: \.isWhitespace).hasPrefix("<think>") else { return "" }
        return rest(held)
    }
    private mutating func rest(_ text: String) -> String {
        isDone = true
        return text
    }
}

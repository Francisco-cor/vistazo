import Foundation
import Testing
@testable import Vistazo

/// Real requests, billed to your account. They run only for the providers whose key is set:
/// ANTHROPIC_API_KEY=… OPENAI_API_KEY=… GOOGLE_API_KEY=… DEEPSEEK_API_KEY=… OPENCODE_API_KEY=… swift test --filter LiveTests
/// VISTAZO_LIVE_MODEL=claude-haiku-5-5 asks only that model, so set only its provider's key.
@MainActor @Suite struct LiveTests {
    nonisolated static func key(_ p: Provider) -> String? {
        let name = switch p {
        case .openai: "OPENAI_API_KEY"
        case .anthropic: "ANTHROPIC_API_KEY"
        case .google: "GOOGLE_API_KEY"
        case .deepseek: "DEEPSEEK_API_KEY"
        case .opencodeGo: "OPENCODE_API_KEY"
        case .chatgpt: "CHATGPT_ACCESS_TOKEN"
        // LocalTests has its own.
        case .local: ""
        }
        return ProcessInfo.processInfo.environment[name].flatMap { $0.isEmpty ? nil : $0 }
    }
    nonisolated static let providers = Provider.allCases.filter { key($0) != nil }

    /// VISTAZO_LIVE_TEXT_ONLY=1 sends the recognised text instead of the image.
    nonisolated static let models = providers.flatMap { provider in
        ProcessInfo.processInfo.environment["VISTAZO_LIVE_MODEL"].map {
            [AIModel(provider: provider, model: $0, name: $0, textOnly: ProcessInfo.processInfo.environment["VISTAZO_LIVE_TEXT_ONLY"] != nil)]
        }
            ?? provider.suggestedModels
    }

    @Test(arguments: providers) func suggestedModelsExist(provider: Provider) async throws {
        let models = try await AIClient().models(provider, key: Self.key(provider)!)
        let offered = Set(models.map(\.model))
        for m in provider.suggestedModels { #expect(offered.contains(m.model), "\(m.model) is not in \(offered.sorted())") }
    }

    @Test(arguments: models) func seesTheCaptureAndRemembersIt(model: AIModel) async throws {
        let image = try #require(ImageFile.attachment(CanvasTests.wallpaper(1200, 800)))
        var messages = [ChatMessage(role: .user, text: "What is the invoice number? Reply with the number only.")]
        for expected in ["118", "252"] {
            var text = "", ended = false
            for try await event in AIClient().stream(model, key: Self.key(model.provider)!, messages: messages, image: image) {
                switch event {
                case .text(let t): text += t
                case .end(let notice): ended = true; #expect(notice == nil)
                case .stats: break
                }
            }
            #expect(ended && text.contains(expected), "\(model.model): \(text)")
            messages += [ChatMessage(role: .assistant, text: text), ChatMessage(role: .user, text: "And the tax amount? Number only.")]
        }
        // A second picture, added later.
        messages[4].text = "Here is another image. Reply with its number, a space, and the invoice number of the first image."
        let added = [messages[4].id: [try #require(ImageFile.attachment(CanvasTests.note("Parking 7734")))]]
        var text = ""
        for try await event in AIClient().stream(model, key: Self.key(model.provider)!, messages: messages, image: image, added: added) {
            if case .text(let t) = event { text += t }
        }
        #expect(text.contains("7734") && text.contains("118"), "\(model.model): \(text)")

        text = ""
        for try await event in AIClient().stream(model, key: Self.key(model.provider)!, messages: [ChatMessage(role: .user, text: "What is the capital of France? One word.")], image: nil) {
            if case .text(let t) = event { text += t }
        }
        #expect(text.contains("Paris"), "\(model.model): \(text)")
    }
}

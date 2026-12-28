import AppKit
import Foundation
import Testing
@testable import Vistazo

@MainActor @Suite struct EffortTests {
    private let question = [ChatMessage(role: .user, text: "Hi")]
    private func body(_ m: AIModel, _ e: Effort?, search: WebSearch? = nil) throws -> WireFormat.JSON {
        let r = try WireFormat.chat(m, key: "k", messages: question, image: nil, effort: e, search: search)
        return try json(r)
    }
    private func json(_ r: URLRequest) throws -> WireFormat.JSON {
        let data = try #require(r.httpBody)
        return try #require(try JSONSerialization.jsonObject(with: data) as? WireFormat.JSON)
    }
    private func model(_ p: Provider, _ id: String) throws -> AIModel { try #require(p.suggestedModels.first { $0.model == id }) }

    @Test func everythingStartsAtMediumOrLow() {
        for p in Provider.allCases {
            for m in p.suggestedModels + (p == .local ? LocalModel.catalog.map(\.model) : []) {
                guard let e = m.defaultEffort else { #expect(m.levels.isEmpty); continue }
                #expect(m.levels.contains(e) && m.levels == m.levels.sorted())
                if m.levels.contains(.medium) { #expect(e == .medium) } else if m.levels.contains(.low) { #expect(e == .low) }
                else { #expect(e == (p == .local ? .off : m.levels.last)) }
            }
        }
    }

    @Test func eachProviderGetsItsOwnField() throws {
        let gpt = try body(model(.openai, "gpt-6-luna"), .off)
        #expect((gpt["reasoning"] as? [String: String]) == ["effort": "none"])
        let fable = try body(model(.anthropic, "claude-fable-5-2"), .xhigh)
        #expect((fable["output_config"] as? [String: String]) == ["effort": "xhigh"] && fable["max_tokens"] as? Int == 64000 && fable["thinking"] == nil)
        let haiku = try body(model(.anthropic, "claude-haiku-5-5"), .off)
        #expect((haiku["thinking"] as? [String: String]) == ["type": "disabled"] && haiku["output_config"] == nil && haiku["max_tokens"] as? Int == 32000)
        let gemini = try body(model(.google, "gemini-helium"), .minimal)
        #expect(((gemini["generationConfig"] as? WireFormat.JSON)?["thinkingConfig"] as? [String: String]) == ["thinkingLevel": "minimal"])
        let deepseek = try model(.deepseek, "deepseek-flash")
        #expect(try body(deepseek, .low)["reasoning_effort"] as? String == "low")
        #expect((try body(deepseek, .off)["thinking"] as? [String: String]) == ["type": "disabled"])
        #expect(try body(model(.opencodeGo, "hy4-flash"), .off)["reasoning_effort"] as? String == "none")
        let toggle = try model(.opencodeGo, "minimax-m3")
        #expect((try body(toggle, .off)["thinking"] as? [String: String]) == ["type": "disabled"])
        let on = try body(toggle, .on)
        #expect(on["thinking"] == nil && on["reasoning_effort"] == nil)
        #expect(try body(deepseek, nil)["reasoning_effort"] == nil)
    }

    @Test func theListsSayTheLevels() throws {
        let go = #"{"data":[{"id":"a","type":"chat","modalities":{"input":["image/png"]},"capabilities":{"reasoning":{"supported":true,"toggle":true,"effort":["low","ultra","xhigh"]}}},{"id":"b","type":"chat","modalities":{"input":["image/png"]},"capabilities":{"reasoning":{"toggle":true}}},{"id":"c","type":"chat","modalities":{"input":["image/png"]},"capabilities":{"reasoning":{"effort":["max"]}}},{"id":"d","type":"chat","modalities":{"input":["image/png"]},"capabilities":{"reasoning":{"effort":["none","high"]}}}]}"#
        #expect(try WireFormat.parseModels(.opencodeGo, data: Data(go.utf8)).map(\.levels) == [[.off, .low, .xhigh], [.off, .on], [], [.off, .high]])
        let claude = #"{"data":[{"id":"claude-x-6","capabilities":{"effort":{"supported":true,"low":{"supported":true},"high":{"supported":true},"max":{"supported":false}},"thinking":{"types":{"disabled":{"supported":true}}}}},{"id":"claude-y-6"}]}"#
        #expect(try WireFormat.parseModels(.anthropic, data: Data(claude.utf8)).map(\.levels) == [[.off, .low, .high], Effort.all])
        // As saved by an earlier version.
        let saved = try JSONDecoder().decode(AIModel.self, from: Data(#"{"provider":"opencode-go","model":"step-5","name":"Step 5"}"#.utf8))
        #expect(saved.levels == Effort.all)
    }

    @Test func theChoiceIsRemembered() throws {
        let defaults = UserDefaults(suiteName: "VistazoTests-\(UUID().uuidString)")!
        let settings = AppSettings(defaults: defaults)
        let sol = try model(.openai, "gpt-6.2-sol"), luna = try model(.openai, "gpt-6-luna")
        settings.choose(sol, effort: .high)
        settings.choose(luna)
        let again = AppSettings(defaults: defaults)
        #expect(again.effort(of: sol) == .high && again.effort(of: luna) == .medium && again.modelID == luna.id)
        // The provider withdrew that level.
        var less = sol
        less.efforts = [.low, .medium]
        #expect(again.effort(of: less) == .medium)
    }

    @Test func reasoningInsideTheAnswerIsHidden() {
        func read(_ pieces: [String]) -> String {
            var f = ThinkFilter()
            return pieces.map { f.read($0) }.joined() + f.finish()
        }
        let text = "<think>\nLet me <b>see</b>.\n</think>\n\nIt is 22. <think> is a tag."
        for size in [1, 3, 7, 200] {
            var pieces: [String] = [], rest = Substring(text)
            while !rest.isEmpty { pieces.append(String(rest.prefix(size))); rest = rest.dropFirst(size) }
            #expect(read(pieces) == "It is 22. <think> is a tag.")
        }
        #expect(read(["<", "b>Bold"]) == "<b>Bold" && read(["<thi"]) == "<thi" && read(["  ", "Hi"]) == "  Hi")
        #expect(read(["<think>never ends"]) == "")
    }

    @Test func localModelsGetRoomToReason() throws {
        func body(_ e: Effort) throws -> WireFormat.JSON {
            let r = try WireFormat.local("m", key: "k", messages: question, image: nil, effort: e, base: URL(string: "http://127.0.0.1")!)
            return try json(r)
        }
        let off = try body(.off), on = try body(.on)
        #expect(off["max_tokens"] as? Int == 1024 && (off["chat_template_kwargs"] as? [String: Bool]) == ["enable_thinking": false])
        #expect(on["max_tokens"] as? Int == 5120 && (on["chat_template_kwargs"] as? [String: Bool]) == ["enable_thinking": true])
        #expect(try (body(.medium)["chat_template_kwargs"] as? WireFormat.JSON)?["reasoning_effort"] as? String == "medium")
    }

    // MARK: The menu

    private func menu(_ settings: AppSettings) -> (NSMenu, ModelMenu) {
        let content = ModelMenu(settings: settings, local: LocalModels(settings: settings, offered: [], folder: URL.temporaryDirectory.appending(path: "none"), engines: [:]), openSettings: {})
        let menu = NSMenu()
        content.fill(menu)
        return (menu, content)
    }

    @Test func theArrowShowsOnlyWhereItIsNeeded() throws {
        let settings = AppSettings(defaults: UserDefaults(suiteName: "VistazoTests-\(UUID().uuidString)")!)
        settings[.openai].hasKey = true
        settings[.opencodeGo].hasKey = true
        settings[.opencodeGo].enabled = ["opencode-go/mimo-v2.6-pro", "opencode-go/step-5"]
        settings.modelID = "openai/gpt-6.2-sol"
        let (menu, content) = menu(settings)
        func item(_ name: String) throws -> NSMenuItem { try #require(menu.items.first { $0.title == name }) }
        func row(_ name: String) throws -> ModelRow { try #require(item(name).view as? ModelRow) }
        #expect(try row("GPT-6.2 Sol").showsLevels && !row("GPT-6 Luna").showsLevels && !row("Step 5").showsLevels)
        ModelRow.refresh(menu, highlighted: try item("Step 5"))
        #expect(try row("Step 5").showsLevels && row("GPT-6.2 Sol").showsLevels && !row("GPT-6 Luna").showsLevels)
        ModelRow.refresh(menu, highlighted: try item("MiMo-V2.6-Pro"))
        #expect(try !row("Step 5").showsLevels && !row("MiMo-V2.6-Pro").showsLevels)
        #expect(try item("MiMo-V2.6-Pro").submenu == nil)

        // Choosing a level chooses the model too.
        let levels = try #require(item("Step 5").submenu)
        let choices = levels.items.dropFirst()
        #expect(choices.count == 5 && choices.filter { $0.state == .on }.count == 1)
        levels.performActionForItem(at: 5)
        let step = try model(.opencodeGo, "step-5")
        #expect(settings.modelID == step.id && settings.effort(of: step) == .max)
        try row("GPT-6 Luna").pick()
        #expect(settings.modelID == "openai/gpt-6-luna")
        _ = content
    }
}

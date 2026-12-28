import Foundation
import MLX
import MLXLLM
import MLXLMCommon
import MLXVLM
import Tokenizers

// Reads one question as JSON from standard input, writes the answer as JSON lines and exits.
// Ending the process is what frees the model's memory.

struct Question: Decodable {
    struct Message: Decodable {
        var role, text: String
        /// Paths of the pictures that go with it.
        var images: [String]?
    }
    var model: String
    var instructions: String
    var messages: [Message]
    var maxTokens: Int?
    /// Larger captures are reduced; reading every pixel of a full screen takes too long.
    var maxPixels: Int?
    /// Tokens to spend on reasoning before the answer; 0 switches it off.
    var thinking: Int?
}

struct Line: Encodable {
    var text: String?
    var reasoning: Bool?
    var error: String?
    var done: Stats?
}

struct Stats: Encodable {
    var stop: String
    var loadSeconds, promptSeconds, generateSeconds: Double
    var promptTokens, tokens: Int
    var peakMemoryMB: Int
}

func emit(_ line: Line) {
    guard var data = try? JSONEncoder().encode(line) else { return }
    data.append(10)
    try? FileHandle.standardOutput.write(contentsOf: data)
}

struct HuggingFaceTokenizer: MLXLMCommon.Tokenizer {
    let base: any Tokenizers.Tokenizer
    func encode(text: String, addSpecialTokens: Bool) -> [Int] { base.encode(text: text, addSpecialTokens: addSpecialTokens) }
    func decode(tokenIds: [Int], skipSpecialTokens: Bool) -> String { base.decode(tokens: tokenIds, skipSpecialTokens: skipSpecialTokens) }
    func convertTokenToId(_ token: String) -> Int? { base.convertTokenToId(token) }
    func convertIdToToken(_ id: Int) -> String? { base.convertIdToToken(id) }
    var bosToken: String? { base.bosToken }
    var eosToken: String? { base.eosToken }
    var unknownToken: String? { base.unknownToken }
    func applyChatTemplate(messages: [[String: any Sendable]], tools: [[String: any Sendable]]?,
                           additionalContext: [String: any Sendable]?) throws -> [Int] {
        do { return try base.applyChatTemplate(messages: messages, tools: tools, additionalContext: additionalContext) }
        catch Tokenizers.TokenizerError.missingChatTemplate { throw MLXLMCommon.TokenizerError.missingChatTemplate }
    }
}

struct FolderTokenizerLoader: MLXLMCommon.TokenizerLoader {
    func load(from directory: URL) async throws -> any MLXLMCommon.Tokenizer {
        HuggingFaceTokenizer(base: try await AutoTokenizer.from(modelFolder: directory))
    }
}

func answer(_ q: Question) async throws {
    let folder = URL(fileURLWithPath: q.model)
    // Freed buffers go back to the system instead of piling up between steps.
    MLX.Memory.cacheLimit = 64 << 20
    let start = Date.now
    let config = try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appending(path: "config.json"))) as? [String: Any]
    let factory: any ModelFactory = config?["vision_config"] != nil ? VLMModelFactory.shared : LLMModelFactory.shared
    let model = try await factory.loadContainer(from: folder, using: FolderTokenizerLoader())
    let loaded = Date.now.timeIntervalSince(start)

    let messages = q.messages.map { m -> Chat.Message in
        m.role == "assistant" ? .assistant(m.text) : .user(m.text, images: (m.images ?? []).map { .url(URL(fileURLWithPath: $0)) })
    }
    guard let last = messages.last else { return }
    let thinking = q.thinking ?? 0
    var parameters = GenerateParameters(maxTokens: (q.maxTokens ?? 1024) + thinking, temperature: 0.2, repetitionPenalty: 1.05)
    var components = GenerationComponents()
    if thinking > 0 {
        // LFM3 reasons at a low temperature. Bonsai and Qwen get stuck without some variety.
        if !((config?["model_type"] as? String)?.hasPrefix("lfm") ?? false) {
            parameters.temperature = 1
            parameters.topP = 0.95
            parameters.topK = 20
            parameters.repetitionPenalty = nil
        }
        components = try await model.perform { context in
            // The end of the reasoning is forced when its tokens run out, so that there is always an answer.
            try GenerationComponents().applyingThinkingBudget(
                ThinkingBudgetConfiguration(maximumTokenCount: thinking, minimumAnswerTokenCount: 512, transitionOverride: .init(
                    beforeEndDelimiter: "\n\nI have thought enough. Now I will write only the final answer.\n", afterEndDelimiter: "\n\n")),
                reasoning: context.configuration.reasoningConfig ?? QwenReasoningProtocol.tagged, tokenizer: context.tokenizer)
        }
    }
    let chat = MLXLMCommon.ChatSession(
        model, instructions: q.instructions, history: Array(messages.dropLast()),
        generateParameters: parameters, components: components,
        processing: .init(maxPixels: q.maxPixels), additionalContext: ["enable_thinking": thinking > 0])
    for try await part in chat.streamDetails(to: [last]) {
        switch part {
        case .chunk(let text): emit(Line(text: text))
        case .reasoning: emit(Line(reasoning: true))
        case .info(let info):
            var stop = "stop"
            if case .length = info.stopReason { stop = "length" }
            emit(Line(done: Stats(
                stop: stop, loadSeconds: loaded, promptSeconds: info.promptTime, generateSeconds: info.generateTime,
                promptTokens: info.promptTokenCount, tokens: info.generationTokenCount,
                peakMemoryMB: MLX.Memory.peakMemory >> 20)))
        default: break
        }
    }
}

do {
    let input = FileHandle.standardInput.readDataToEndOfFile()
    try await answer(JSONDecoder().decode(Question.self, from: input))
} catch {
    emit(Line(error: String(describing: error)))
    exit(1)
}

import Foundation

/// A model that can be downloaded and run on this Mac.
struct LocalModel: Identifiable, Equatable {
    enum Engine { case mlx, llama }
    struct Source: Equatable {
        var repository: String
        /// The exact commit, so that what was tested is what gets downloaded.
        var revision: String
        /// Nil takes the weights, the configuration and the tokenizer.
        var files: [String]?
    }

    /// Name of its folder. It must not change once published.
    var id: String
    var name: String
    var engine: Engine
    var bytes: Int64
    var sources: [Source]
    /// Memory of the Mac it is for, in GB.
    var memory = 8

    /// These are under "Get more".
    var isBig: Bool { bytes > 3_000_000_000 }
    /// It would run, but pushing everything else out of the memory.
    var isTooBig: Bool { ProcessInfo.processInfo.physicalMemory < UInt64(memory) << 30 }
    var model: AIModel { AIModel(provider: .local, model: id, name: name) }
    var page: URL { URL(string: "https://huggingface.co/\(sources[0].repository)")! }
    var size: String { bytes.formatted(.byteCount(style: .file)) }

    /// To offer a new model, add it here and run the `realModels` test (see the README). It has to
    /// see images. For GGUF, list the weights first and then the `mmproj` file.
    static let catalog = [
        LocalModel(id: "LFM3-VL-2B-MLX-4bit", name: "LFM3-VL 2B", engine: .mlx, bytes: 1_609_000_000, sources: [
            .init(repository: "LiquidAI/LFM3-VL-2B-MLX-4bit", revision: "831b59a48ce5185dd1bb3b88bc9ed96df2ec5f7d"),
        ]),
        LocalModel(id: "Ternary-Bonsai-2-2B-mlx-2bit", name: "Ternary Bonsai 2 2B", engine: .mlx, bytes: 1_213_000_000, sources: [
            .init(repository: "prism-ml/Ternary-Bonsai-2-2B-mlx-2bit", revision: "1c6cbae21f8c38830ce337972b46fdae7b18eaaa"),
        ]),
        LocalModel(id: "Ternary-Bonsai-2-4B-mlx-2bit", name: "Ternary Bonsai 2 4B", engine: .mlx, bytes: 1_884_000_000, sources: [
            .init(repository: "prism-ml/Ternary-Bonsai-2-4B-mlx-2bit", revision: "dff2caaa23fa8706164c44c10f1b58feb405f76a"),
        ]),
        // In GGUF because mlx-swift-lm reduces its images to 336 pixels, and then it misreads the text.
        LocalModel(id: "Ministral-3-3B-Instruct-2512-GGUF", name: "Ministral 3 3B", engine: .llama, bytes: 2_595_000_000, sources: [
            .init(repository: "mistralai/Ministral-3-3B-Instruct-2512-GGUF", revision: "eb599d408350ea2bb60452cb86be7c7b2fc28227",
                  files: ["Ministral-3-3B-Instruct-2512-Q4_K_M.gguf"]),
            .init(repository: "ggml-org/Ministral-3-3B-Instruct-2512-GGUF", revision: "742ab8db17d5c8ee5dc8f5afb5acfc2da1c33b26",
                  files: ["mmproj-Ministral-3-3B-Instruct-2512-Q8_0.gguf"]),
        ]),
        // In GGUF because its Hadamard blocks of 4096 make MLX stop on an M1.
        LocalModel(id: "Ternary-Bonsai-2-9B-gguf", name: "Ternary Bonsai 2 9B", engine: .llama, bytes: 3_180_000_000, sources: [
            .init(repository: "prism-ml/Ternary-Bonsai-2-9B-gguf", revision: "82265ccc78ddaac4700286a35e9badcc32376dd9",
                  files: ["Ternary-Bonsai-2-9B-Q2_0.gguf", "Ternary-Bonsai-2-9B-mmproj-Q8_0.gguf"]),
        ]),
        LocalModel(id: "Qwen3.5-4B-MLX-4bit", name: "Qwen3.5 4B", engine: .mlx, bytes: 3_060_000_000, sources: [
            .init(repository: "mlx-community/Qwen3.5-4B-MLX-4bit", revision: "32f3e8ecf65426fc3306969496342d504bfa13f3"),
        ], memory: 16),
        LocalModel(id: "gemma-4-E4B-it-GGUF", name: "Gemma 4 E4B", engine: .llama, bytes: 5_150_000_000, sources: [
            .init(repository: "ggml-org/gemma-4-E4B-it-GGUF", revision: "8903cb408c7df39cde2ed15fac397e6d7be92951",
                  files: ["gemma-4-E4B-it-Q4_0.gguf", "mmproj-gemma-4-E4B-it-Q8_0.gguf"]),
        ], memory: 16),
        LocalModel(id: "Ministral-3-8B-Instruct-2512-GGUF", name: "Ministral 3 8B", engine: .llama, bytes: 5_660_000_000, sources: [
            .init(repository: "mistralai/Ministral-3-8B-Instruct-2512-GGUF", revision: "0102285ad796bd99af90f58de616092e5630e970",
                  files: ["Ministral-3-8B-Instruct-2512-Q4_K_M.gguf"]),
            .init(repository: "ggml-org/Ministral-3-8B-Instruct-2512-GGUF", revision: "711997ebd75d80288650bf86a91c80ac73a7e529",
                  files: ["mmproj-Ministral-3-8B-Instruct-2512-Q8_0.gguf"]),
        ], memory: 16),
        LocalModel(id: "Qwen3.5-9B-GGUF", name: "Qwen3.5 9B", engine: .llama, bytes: 6_600_000_000, sources: [
            .init(repository: "unsloth/Qwen3.5-9B-GGUF", revision: "3885219b6810b007914f3a7950a8d1b469d598a5",
                  files: ["Qwen3.5-9B-Q4_K_M.gguf", "mmproj-BF16.gguf"]),
        ], memory: 16),
    ]
}

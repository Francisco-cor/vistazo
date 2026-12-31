import Foundation
import Metal

/// The memory of a Mac, to tell which models fit in it.
struct LocalMac {
    enum Fit { case fits, tight, withoutGPU, no }

    /// In bytes, and how much of it Metal recommends for the GPU: 0 when there is no GPU to use.
    var memory, gpu: Int64

    /// The limit changes with the Mac, with macOS and with `sysctl iogpu.wired_limit_mb`, so it is asked.
    static let current = LocalMac(memory: Int64(ProcessInfo.processInfo.physicalMemory),
                                  gpu: Int64(clamping: MTLCreateSystemDefaultDevice()?.recommendedMaxWorkingSetSize ?? 0))
    /// Sizes of the lists in the settings, in GB.
    static let sizes = [8, 16, 24, 32, 36, 48, 64]
    /// A Mac with macOS 15, as llama.cpp reports them: two thirds for the GPU, or three quarters from 36 GB on.
    /// Later versions leave it the same or more.
    static func typical(_ size: Int) -> LocalMac {
        let memory = Int64(size) << 30
        return LocalMac(memory: memory, gpu: size < 36 ? memory / 3 * 2 : memory / 4 * 3)
    }

    static func gigabytes(_ bytes: Int64) -> String {
        (Double(bytes) / Double(1 << 30)).formatted(.number.precision(.fractionLength(0...1))) + " GB"
    }

    func fit(_ m: LocalModel) -> Fit {
        // Other apps use the GPU too, and macOS and they need the rest of the memory.
        if m.needed() <= min(gpu - 1_500_000_000, memory / 5 * 3) { return .fits }
        if m.needed() <= gpu { return .tight }
        // Beyond the limit Metal fails. llama.cpp can do without the GPU; MLX cannot.
        return m.engine == .llama && m.needed() <= memory ? .withoutGPU : .no
    }
}

/// A model that can be downloaded and run on this Mac.
struct LocalModel: Identifiable, Equatable {
    enum Engine: CaseIterable {
        case mlx, llama, onnx
        var name: String {
            switch self {
            case .mlx: "MLX"
            case .llama: "GGUF"
            case .onnx: "ONNX"
            }
        }
    }
    struct Source: Equatable {
        var repository: String
        /// The exact commit, so that what was tested is what gets downloaded.
        var revision: String
        /// Nil takes the weights, the configuration and the tokenizer.
        var files: [String]?
        /// Where they go inside the folder of the model, when two sources have files with the same name.
        var folder = ""
    }

    /// Name of its folder. It must not change once published.
    var id: String
    var name: String
    var engine: Engine
    var bytes: Int64
    var sources: [Source]
    /// The part of `bytes` that llama.cpp leaves on the disk and reads as it needs it.
    var onDisk: Int64 = 0
    /// Memory for each token of the conversation, from the header of the file: layers that see all of it
    /// × heads for keys × (length of the key + of the value) × 2 bytes. `llama-fit-params` says the same.
    var perToken: Int64 = 32_768
    /// Memory for the layers that only see the last tokens, which does not depend on the conversation.
    var windows: Int64 = 0
    /// The most tokens that a picture takes: the limit of its vision part in llama.cpp, or of our helper for MLX.
    var perPicture = 4160
    /// Whether the `realModels` test, or a shorter one, was run with it.
    var isTested = true
    /// How much it can reason, from its chat template; empty when it does not.
    var efforts: [Effort] = []

    /// These are under "Get more".
    var isBig: Bool { bytes > 3_000_000_000 }
    /// Tokens of a conversation with only the capture and no reasoning.
    static let context = 8192
    /// Memory it takes at work, with the vision part and the buffers. An estimate: a little over what the
    /// README measured with the small ones, and over what others report for a 27B.
    func needed(context: Int = context) -> Int64 {
        (bytes - onDisk) / 10 * 11 + 1_000_000_000 + windows + Int64(context - Self.context) * perToken
    }
    /// The smallest Mac where it fits, in GB.
    var memory: Int { LocalMac.sizes.first { LocalMac.typical($0).fit(self) == .fits } ?? LocalMac.sizes.last! }
    var model: AIModel { AIModel(provider: .local, model: id, name: name) }
    var page: URL { URL(string: "https://huggingface.co/\(sources[0].repository)")! }
    var size: String { bytes.formatted(.byteCount(style: .file)) }

    /// These only read the text of a capture; see `TextReader`.
    static let readers = [
        LocalModel(id: "PP-OCRv6-small", name: "PP-OCRv6", engine: .onnx, bytes: 31_340_000, sources: [
            .init(repository: "PaddlePaddle/PP-OCRv6_small_det_onnx", revision: "28fe5895c24fd108c19eb3e8479f4ab385fbfc62", files: ["inference.onnx"], folder: "find"),
            .init(repository: "PaddlePaddle/PP-OCRv6_small_rec_onnx", revision: "b8f84f0b80c529de40b4fbb3544b84fa7233a513", files: ["inference.onnx", "inference.yml"], folder: "read"),
        ]),
        LocalModel(id: "MiniCPM-OCR-1.0-GGUF", name: "MiniCPM-OCR 1.0", engine: .llama, bytes: 1_713_000_000, sources: [
            .init(repository: "openbmb/MiniCPM-OCR-1.0-gguf", revision: "0133ad8db635210441a55dcf421e25bfb9915142",
                  files: ["MiniCPM-OCR-1_0-Q8_0.gguf", "mmproj-model-f16-4x.gguf"]),
        ]),
    ]

    /// To offer a new model to ask, add it to `catalog` and run the `realModels` test (see the README). It has to
    /// see images. For GGUF, list the weights first and the `mmproj` file last.
    static let catalog = [
        LocalModel(id: "LFM3-VL-2B-MLX-4bit", name: "LFM3-VL 2B", engine: .mlx, bytes: 1_609_000_000, sources: [
            .init(repository: "LiquidAI/LFM3-VL-2B-MLX-4bit", revision: "831b59a48ce5185dd1bb3b88bc9ed96df2ec5f7d"),
        ], perToken: 12_288, perPicture: 1536, efforts: [.off, .on]),
        LocalModel(id: "Ternary-Bonsai-2-2B-mlx-2bit", name: "Ternary Bonsai 2 2B", engine: .mlx, bytes: 1_213_000_000, sources: [
            .init(repository: "prism-ml/Ternary-Bonsai-2-2B-mlx-2bit", revision: "1c6cbae21f8c38830ce337972b46fdae7b18eaaa"),
        ], perToken: 12_288, perPicture: 1536, efforts: [.off, .on]),
        LocalModel(id: "Ternary-Bonsai-2-4B-mlx-2bit", name: "Ternary Bonsai 2 4B", engine: .mlx, bytes: 1_884_000_000, sources: [
            .init(repository: "prism-ml/Ternary-Bonsai-2-4B-mlx-2bit", revision: "dff2caaa23fa8706164c44c10f1b58feb405f76a"),
        ], perPicture: 1536, efforts: [.off, .on]),
        // In GGUF because mlx-swift-lm reduces its images to 336 pixels, and then it misreads the text.
        LocalModel(id: "Ministral-3-3B-Instruct-2512-GGUF", name: "Ministral 3 3B", engine: .llama, bytes: 2_595_000_000, sources: [
            .init(repository: "mistralai/Ministral-3-3B-Instruct-2512-GGUF", revision: "eb599d408350ea2bb60452cb86be7c7b2fc28227",
                  files: ["Ministral-3-3B-Instruct-2512-Q4_K_M.gguf"]),
            .init(repository: "ggml-org/Ministral-3-3B-Instruct-2512-GGUF", revision: "742ab8db17d5c8ee5dc8f5afb5acfc2da1c33b26",
                  files: ["mmproj-Ministral-3-3B-Instruct-2512-Q8_0.gguf"]),
        ], perToken: 106_496, perPicture: 3136),
        // In GGUF because its Hadamard blocks of 4096 make MLX stop on an M1.
        LocalModel(id: "Ternary-Bonsai-2-9B-gguf", name: "Ternary Bonsai 2 9B", engine: .llama, bytes: 3_180_000_000, sources: [
            .init(repository: "prism-ml/Ternary-Bonsai-2-9B-gguf", revision: "82265ccc78ddaac4700286a35e9badcc32376dd9",
                  files: ["Ternary-Bonsai-2-9B-Q2_0.gguf", "Ternary-Bonsai-2-9B-mmproj-Q8_0.gguf"]),
        ], efforts: [.off, .on]),
        LocalModel(id: "Qwen3.5-4B-MLX-4bit", name: "Qwen3.5 4B", engine: .mlx, bytes: 3_060_000_000, sources: [
            .init(repository: "mlx-community/Qwen3.5-4B-MLX-4bit", revision: "32f3e8ecf65426fc3306969496342d504bfa13f3"),
        ], perPicture: 1536, efforts: [.off, .on]),
        LocalModel(id: "gemma-4-E4B-it-GGUF", name: "Gemma 4 E4B", engine: .llama, bytes: 5_150_000_000, sources: [
            .init(repository: "ggml-org/gemma-4-E4B-it-GGUF", revision: "8903cb408c7df39cde2ed15fac397e6d7be92951",
                  files: ["gemma-4-E4B-it-Q4_0.gguf", "mmproj-gemma-4-E4B-it-Q8_0.gguf"]),
        ], perToken: 16_384, windows: 42_000_000, perPicture: 1152, efforts: [.off, .on]),
        LocalModel(id: "Ministral-3-8B-Instruct-2512-GGUF", name: "Ministral 3 8B", engine: .llama, bytes: 5_660_000_000, sources: [
            .init(repository: "mistralai/Ministral-3-8B-Instruct-2512-GGUF", revision: "0102285ad796bd99af90f58de616092e5630e970",
                  files: ["Ministral-3-8B-Instruct-2512-Q4_K_M.gguf"]),
            .init(repository: "ggml-org/Ministral-3-8B-Instruct-2512-GGUF", revision: "711997ebd75d80288650bf86a91c80ac73a7e529",
                  files: ["mmproj-Ministral-3-8B-Instruct-2512-Q8_0.gguf"]),
        ], perToken: 139_264, perPicture: 3136),
        LocalModel(id: "Qwen3.5-9B-GGUF", name: "Qwen3.5 9B", engine: .llama, bytes: 6_600_000_000, sources: [
            .init(repository: "unsloth/Qwen3.5-9B-GGUF", revision: "3885219b6810b007914f3a7950a8d1b469d598a5",
                  files: ["Qwen3.5-9B-Q4_K_M.gguf", "mmproj-BF16.gguf"]),
        ], efforts: [.off, .on]),
        // Not run yet: too big for the Mac of the tests. The engine knows the architecture and the
        // vision part of each file, which is what their headers say.
        LocalModel(id: "Ternary-Bonsai-2.5-27B-gguf", name: "Ternary Bonsai 2.5 27B", engine: .llama, bytes: 8_302_000_000, sources: [
            .init(repository: "prism-ml/Ternary-Bonsai-2.5-27B-gguf", revision: "28a7093cc25bc151cc2b284c5570f12ce343fdcf",
                  files: ["Ternary-Bonsai-2.5-27B-Q2_0.gguf", "Ternary-Bonsai-2.5-27B-mmproj-Q8_0.gguf"]),
        ], perToken: 65_536, isTested: false, efforts: [.off, .medium, .xhigh]),
        LocalModel(id: "gemma-4-12B-it-qat-q4_0-gguf", name: "Gemma 4 12B", engine: .llama, bytes: 7_151_000_000, sources: [
            .init(repository: "google/gemma-4-12B-it-qat-q4_0-gguf", revision: "29d097773436b69ff9feafd636ab4cf873786537",
                  files: ["gemma-4-12b-it-qat-q4_0.gguf", "mmproj-gemma-4-12b-it-qat-q4_0.gguf"]),
        ], perToken: 16_384, windows: 500_000_000, perPicture: 1152, isTested: false, efforts: [.off, .on]),
        LocalModel(id: "Ministral-3-14B-Instruct-2512-GGUF", name: "Ministral 3 14B", engine: .llama, bytes: 9_119_000_000, sources: [
            .init(repository: "mistralai/Ministral-3-14B-Instruct-2512-GGUF", revision: "74fac473c43357d7fb2671713608183cc72496d0",
                  files: ["Ministral-3-14B-Instruct-2512-Q4_K_M.gguf", "Ministral-3-14B-Instruct-2512-BF16-mmproj.gguf"]),
        ], perToken: 163_840, perPicture: 3136, isTested: false),
        LocalModel(id: "gemma-4-26B-A4B-it-qat-q4_0-gguf", name: "Gemma 4 26B A4B", engine: .llama, bytes: 15_634_000_000, sources: [
            .init(repository: "google/gemma-4-26B-A4B-it-qat-q4_0-gguf", revision: "d1c082be9cf3c8a514acf63b8761f4b41935842e",
                  files: ["gemma-4-26B_q4_0-it.gguf", "gemma-4-26B-it-mmproj.gguf"]),
        ], perToken: 20_480, windows: 310_000_000, perPicture: 1152, isTested: false, efforts: [.off, .on]),
        // Most of what each token takes are buffers. It goes three times over half of its layers, and keeps each.
        LocalModel(id: "Inkling-2-Mini-GGUF", name: "Inkling 2 Mini", engine: .llama, bytes: 17_252_000_000, sources: [
            .init(repository: "unsloth/Inkling-2-Mini-GGUF", revision: "8078d149286eec7193795413b9e0643da6d11fa1",
                  files: ["Inkling-2-Mini-UD-Q4_K_M.gguf", "mmproj-BF16.gguf"]),
        ], perToken: 196_000, windows: 250_000_000, isTested: false, efforts: [.low, .medium, .high, .xhigh]),
        LocalModel(id: "Qwen3.8-27B-GGUF", name: "Qwen3.8 27B", engine: .llama, bytes: 17_495_000_000, sources: [
            .init(repository: "unsloth/Qwen3.8-27B-GGUF", revision: "4af51b3542f775b0a8e4b310bfb3f17e01c306c9",
                  files: ["Qwen3.8-27B-UD-Q4_K_M.gguf", "mmproj-BF16.gguf"]),
        ], perToken: 65_536, isTested: false, efforts: [.off, .low, .medium, .xhigh]),
        LocalModel(id: "gemma-4-31B-it-qat-q4_0-gguf", name: "Gemma 4 31B", engine: .llama, bytes: 18_852_000_000, sources: [
            .init(repository: "google/gemma-4-31B-it-qat-q4_0-gguf", revision: "59dde24573e7e61570dba08b18a2e1fe246955ed",
                  files: ["gemma-4-31B_q4_0-it.gguf", "gemma-4-31B-it-mmproj.gguf"]),
        ], perToken: 81_920, windows: 1_260_000_000, perPicture: 1152, isTested: false, efforts: [.off, .on]),
        // The second file is a table of word groups, which stays on the disk.
        LocalModel(id: "Qwen4-35B-A3B-GGUF", name: "Qwen4 35B A3B", engine: .llama, bytes: 36_087_000_000, sources: [
            .init(repository: "unsloth/Qwen4-35B-A3B-GGUF", revision: "e1bd2361e113c6445bcacb4f1f9c8b99e46a2dda",
                  files: ["UD-Q4_K_M/Qwen4-35B-A3B-UD-Q4_K_M-00001-of-00002.gguf", "UD-Q4_K_M/Qwen4-35B-A3B-UD-Q4_K_M-00002-of-00002.gguf", "mmproj-BF16.gguf"]),
        ], onDisk: 11_520_000_000, perToken: 25_600, isTested: false, efforts: [.off, .low, .high, .xhigh]),
    ]
}

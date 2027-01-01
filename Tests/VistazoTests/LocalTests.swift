import CryptoKit
import Foundation
import Testing
@testable import Vistazo

/// The helper is replaced by a script, except in the test that is opt-in.
@Suite struct LocalRunnerTests {
    private let model = LocalModel.catalog[0].model
    private let image = ImageAttachment(mimeType: "image/png", data: Data("picture".utf8))
    private let question = [ChatMessage(role: .user, text: "What is this?")]

    private func runner(_ script: String) throws -> LocalRunner {
        let file = URL.temporaryDirectory.appending(path: "vistazo-helper-\(UUID().uuidString)")
        try Data("#!/bin/sh\n\(script)\n".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return LocalRunner(helper: file)
    }

    @Test func answersAndMeasures() async throws {
        // Checks that the question arrives with a picture that exists, which must be gone afterwards.
        let r = try runner(#"""
            q=$(cat); p=$(echo "$q" | sed -E 's/.*"images":\["([^"]*)"\].*/\1/' | sed 's/\\//g')
            [ -f "$p" ] || { echo '{"error":"no picture"}'; exit 1; }
            echo "{\"text\":\"$p\"}"; echo '{"reasoning":true}'; echo '{"text":"!"}'
            echo '{"done":{"stop":"stop","loadSeconds":0.3,"promptSeconds":1,"generateSeconds":2,"promptTokens":9,"tokens":90,"peakMemoryMB":2500}}'
            """#)
        var text = "", stats: LocalStats?, ended = false
        for try await event in r.stream(model, messages: question, image: image) {
            switch event {
            case .text(let t): text += t
            case .stats(let s): stats = s
            case .end(let n): ended = n == nil
            default: break
            }
        }
        #expect(ended && text.hasSuffix(".png!"))
        #expect(!FileManager.default.fileExists(atPath: String(text.dropLast())))
        #expect(stats?.tokensPerSecond == 45 && stats?.memoryMB == 2500)
    }

    @Test func failuresAreReported() async throws {
        func ask(_ r: LocalRunner) async throws { for try await _ in r.stream(model, messages: question, image: image) {} }
        // What the helper says is for developers; only the signs of having no memory matter.
        await #expect(throws: AIError.localNoMemory) { try await ask(runner(#"cat >/dev/null; echo '{"error":"[malloc] Unable to allocate 9 bytes."}'; exit 1"#)) }
        await #expect(throws: AIError.localNoMemory) { try await ask(runner("cat >/dev/null; kill -9 $$")) }
        await #expect(throws: AIError.localNoMemory) { try await ask(runner("cat >/dev/null; echo 'Insufficient Memory' >&2; exit 1")) }
        await #expect(throws: AIError.localNotStarted) { try await ask(runner(#"cat >/dev/null; echo '{"error":"keyNotFound(x)"}'; exit 1"#)) }
        await #expect(throws: AIError.localStopped) { try await ask(runner(#"cat >/dev/null; echo '{"text":"a"}'; exit 1"#)) }
        // Ends without reading the question.
        await #expect(throws: AIError.localNotStarted) { try await ask(runner("exit 1")) }
        await #expect(throws: AIError.noLocalHelper) { try await ask(LocalRunner(helper: URL(filePath: "/none"))) }
    }

    /// The first message is that of llama.cpp when another program took the port.
    @Test(arguments: [("couldn't bind HTTP server socket", 2, AIError.localNotStarted), ("unknown model architecture", 1, .localNotStarted),
                      ("ggml_metal: failed to allocate buffer", 1, .localNoMemory)])
    func aServerThatDoesNotStart(message: String, starts: Int, expected: AIError) async throws {
        let item = try #require(LocalModel.catalog.first { $0.engine == .llama })
        var engine = LocalEngine.llama
        engine.root = URL.temporaryDirectory.appending(path: "VistazoEngines-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: engine.root) }
        try FileManager.default.createDirectory(at: engine.folder, withIntermediateDirectories: true)
        // More than what fits in a pipe, which has to be read all the time.
        let script = #"echo x >> "$0.starts"; head -c 200000 /dev/zero | tr '\0' 'a' >&2; echo "\#(message)" >&2; [ $(wc -l < "$0.starts") = 1 ] || echo again >&2; exit 1"#
        try FileManager.default.moveItem(at: runner(script).helper, to: engine.main)
        let r = LocalRunner(llama: engine)
        await #expect(throws: (any Error).self) { for try await _ in r.stream(item.model, messages: question, image: image) {} }
        let count = try String(contentsOfFile: engine.main.path + ".starts", encoding: .utf8).filter { $0 == "x" }.count
        #expect(count == starts)
        if starts == 1 {
            await #expect(throws: expected) { for try await _ in r.stream(item.model, messages: question, image: image) {} }
        }
    }

    @Test func theOldestTurnsAreLeftOut() async throws {
        let gguf = try #require(LocalModel.catalog.first { $0.id == "Qwen3.5-9B-GGUF" }), mlx = LocalModel.catalog[0]
        func turn(_ i: Int, _ size: Int) -> [ChatMessage] {
            [ChatMessage(role: .user, text: "q\(i)"), ChatMessage(role: .assistant, text: String(repeating: "a", count: size))]
        }
        let newest = ChatMessage(role: .user, text: "new")
        let short = turn(0, 100) + turn(1, 100) + [newest]
        #expect(LocalRunner.recent(short, image, [:], for: gguf) == short)
        let long = turn(0, 6000) + turn(1, 6000) + turn(2, 6000) + [newest]
        let kept = LocalRunner.recent(long, image, [:], for: gguf)
        #expect(kept.first?.text == "q2" && kept.last == newest && kept.count == 3)
        // The capture goes with the first question that is left, and without it there is more room.
        #expect(WireFormat.pictures(kept, image, [:]).map(\.count) == [1, 0, 0])
        #expect(LocalRunner.recent(long, nil, [:], for: gguf).count > kept.count)
        // A question that is too long by itself is still asked.
        let huge = [ChatMessage(role: .user, text: String(repeating: "a", count: 90_000))]
        #expect(LocalRunner.recent(long + turn(3, 10) + huge, image, [:], for: gguf) == huge)
        // A picture brings its own room, up to a limit.
        let many = (0..<8).flatMap { turn($0, 10) } + [newest]
        let pictures = Dictionary(uniqueKeysWithValues: many.filter { $0.role == .user }.map { ($0.id, [image]) })
        let some = LocalRunner.recent(many, image, pictures, for: gguf)
        #expect(some.last == newest && some.count < many.count && LocalRunner.context(some, image, pictures, for: gguf) <= 20480)

        // MLX has more room.
        #expect(LocalRunner.recent(long, image, [:], for: mlx) == long)

        let longer = long + long + long
        let r = try runner(#"cat >/dev/null; echo '{"text":"a"}'; echo '{"done":{"stop":"stop","generateSeconds":1,"tokens":1,"peakMemoryMB":1}}'"#)
        for (messages, leftOut) in [(longer, true), (short, false)] {
            var stats: LocalStats?
            for try await event in r.stream(model, messages: messages, image: image) { if case .stats(let s) = event { stats = s } }
            #expect((stats?.leftOut != nil) == leftOut)
        }
    }

    /// It cannot be made shorter, so it gets the room it needs: llama.cpp takes up to 4,096 tokens for each picture.
    @Test(arguments: [6, 10]) func aQuestionWithManyPicturesFits(count: Int) throws {
        for id in ["Qwen3.5-9B-GGUF", "Ministral-3-3B-Instruct-2512-GGUF"] {
            let item = try #require(LocalModel.catalog.first { $0.id == id })
            let newest = ChatMessage(role: .user, text: "Compare them"), added = [newest.id: Array(repeating: image, count: count)]
            let old = [ChatMessage(role: .user, text: "old"), ChatMessage(role: .assistant, text: "answer")]
            #expect(LocalRunner.recent([newest], image, added, for: item) == [newest])
            let context = LocalRunner.context([newest], image, added, for: item), most = id.hasPrefix("Qwen") ? 4096 : 3080
            #expect(context >= (count + 1) * most + 1024 + 300)
            // The older turns only stay if there is room for them too.
            let kept = LocalRunner.recent(old + [newest], image, added, for: item)
            #expect(kept.last == newest && LocalRunner.context(kept, image, added, for: item) >= context)
        }
    }

    @Test func bigModelsHaveMoreTimeToLoad() throws {
        let small = try #require(LocalModel.catalog.first), big = try #require(LocalModel.catalog.first { $0.id == "Qwen3.8-27B-GGUF" })
        #expect(LocalRunner.patience(small) < 140 && (290...300).contains(LocalRunner.patience(big)))
    }

    @Test func aBrokenLlamaServerIsReported() async throws {
        let ministral = try #require(LocalModel.catalog.first { $0.engine == .llama })
        var engine = LocalEngine.llama
        engine.root = URL.temporaryDirectory.appending(path: "VistazoEngines-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: engine.folder, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: runner("exit 1").helper, to: engine.main)
        let r = LocalRunner(llama: engine)
        await #expect(throws: AIError.localNotStarted) { for try await _ in r.stream(ministral.model, messages: question, image: image) {} }
    }

    /// Over the limit of the GPU, the server has to run without it.
    @Test func bigModelsRunWithoutTheGPU() async throws {
        let item = try #require(LocalModel.catalog.first { $0.sources.flatMap { $0.files ?? [] }.count == 3 })
        var engine = LocalEngine.llama
        engine.root = URL.temporaryDirectory.appending(path: "VistazoEngines-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: engine.root) }
        try FileManager.default.createDirectory(at: engine.folder, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: runner(#"echo "$@" > "$0.args"; exit 1"#).helper, to: engine.main)
        for (size, usesGPU) in [(32, false), (48, true)] {
            let r = LocalRunner(llama: engine, mac: .typical(size))
            await #expect(throws: AIError.localNotStarted) { for try await _ in r.stream(item.model, messages: question, image: image) {} }
            let arguments = try String(contentsOfFile: engine.main.path + ".args", encoding: .utf8)
            #expect(arguments.contains("-ngl 99") == usesGPU && arguments.contains("--device none") != usesGPU)
            #expect(arguments.contains("-00001-of-00002.gguf --mmproj") && arguments.contains("mmproj-BF16.gguf -c"))
        }
    }

    @Test func llamaServerAnswersAreRead() throws {
        let line = #"data: {"choices":[{"delta":{},"finish_reason":"stop"}],"timings":{"predicted_per_second":23.5}}"#
        #expect(try WireFormat.events(.local, line: line) == [.end(nil)])
        #expect(WireFormat.llamaSpeed(line) == 23.5)
        #expect(WireFormat.llamaSpeed("data: [DONE]") == nil)
    }

    @Test func theCatalogIsWellFormed() {
        #expect(Set(LocalModel.catalog.map(\.id)).count == LocalModel.catalog.count)
        for m in LocalModel.catalog {
            #expect(m.sources.allSatisfy { $0.revision.count == 40 }, "\(m.name) needs an exact revision")
            let files = m.sources.flatMap { $0.files ?? [] }
            #expect(m.engine == .mlx ? files.isEmpty : files.count > 1 && files.last!.contains("mmproj"), "\(m.name)")
        }
    }

    @Test func stoppingEndsTheProcessAndLetsTheNextOneIn() async throws {
        let slow = try runner(#"cat >/dev/null; echo "{\"text\":\"$$\"}"; exec sleep 60"#)
        var pid: pid_t = 0
        for try await event in slow.stream(model, messages: question, image: image) {
            if case .text(let t) = event { pid = pid_t(t) ?? 0; break }
        }
        #expect(pid > 0)
        let start = Date.now
        let next = try runner(#"cat >/dev/null; echo '{"done":{"stop":"length","generateSeconds":1,"tokens":1,"peakMemoryMB":1}}'"#)
        var notice: ChatMessage.Notice?
        for try await event in next.stream(model, messages: question, image: image) { if case .end(let n) = event { notice = n } }
        #expect(notice == .truncated && Date.now.timeIntervalSince(start) < 20)
        #expect(kill(pid, 0) == -1)
    }

    /// VISTAZO_LOCAL_HELPER=…/vistazo-mlx VISTAZO_LOCAL_MODELS=folder swift test --filter realModels
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VISTAZO_LOCAL_HELPER"] != nil), arguments: LocalModel.catalog.filter { m in ProcessInfo.processInfo.environment["VISTAZO_LIVE_MODEL"].map { $0 == m.id } ?? true })
    func realModels(item: LocalModel) async throws {
        let env = ProcessInfo.processInfo.environment
        var r = LocalRunner(helper: URL(filePath: env["VISTAZO_LOCAL_HELPER"]!), folder: URL(filePath: env["VISTAZO_LOCAL_MODELS"]!))
        if let root = env["VISTAZO_LLAMA_ROOT"] { r.llama.root = URL(filePath: root) }
        let image = try #require(await ImageFile.attachment(CanvasTests.wallpaper(1200, 800)))
        var messages = [ChatMessage(role: .user, text: "What is the invoice number? Reply with the number only.")]
        for expected in ["118", "252"] {
            var text = "", stats: LocalStats?
            for try await event in r.stream(item.model, messages: messages, image: image) {
                if case .text(let t) = event { text += t }
                if case .stats(let s) = event { stats = s }
            }
            print(item.name, text, stats as Any)
            #expect(text.contains(expected), "\(item.name): \(text)")
            messages += [ChatMessage(role: .assistant, text: text), ChatMessage(role: .user, text: "And the tax amount? Number only.")]
        }
        // A second picture, added later.
        let added = [messages[2].id: [try #require(await ImageFile.attachment(CanvasTests.note("Parking 7734")))]]
        messages = Array(messages.prefix(2)) + [messages[2]]
        messages[2].text = "Now look at this new image. What does it say?"
        var text = "", stats: LocalStats?
        for try await event in r.stream(item.model, messages: messages, image: image, added: added) {
            if case .text(let t) = event { text += t }
            if case .stats(let s) = event { stats = s }
        }
        print(item.name, "two pictures:", text, stats as Any)
        #expect(text.contains("7734"), "\(item.name): \(text)")

        text = ""
        for try await event in r.stream(item.model, messages: [ChatMessage(role: .user, text: "What is the capital of France? One word.")], image: nil) {
            if case .text(let t) = event { text += t }
        }
        print(item.name, "only text:", text)
        #expect(text.contains("Paris"), "\(item.name): \(text)")
    }
}

extension LocalRunnerTests {
    /// The same, reasoning first: nothing of it can be in the answer.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VISTAZO_LOCAL_HELPER"] != nil), arguments: LocalModel.catalog.filter { m in
        !m.efforts.isEmpty && (ProcessInfo.processInfo.environment["VISTAZO_LIVE_MODEL"].map { $0 == m.id } ?? true)
    })
    func realModelsReason(item: LocalModel) async throws {
        let env = ProcessInfo.processInfo.environment
        var r = LocalRunner(helper: URL(filePath: env["VISTAZO_LOCAL_HELPER"]!), folder: URL(filePath: env["VISTAZO_LOCAL_MODELS"]!))
        if let root = env["VISTAZO_LLAMA_ROOT"] { r.llama.root = URL(filePath: root) }
        let image = try #require(await ImageFile.attachment(CanvasTests.wallpaper(1200, 800)))
        let level = item.efforts.first { $0 != .off }!
        var text = "", stats: LocalStats?, notice: ChatMessage.Notice?
        for try await event in r.stream(item.model, messages: [ChatMessage(role: .user, text: "What is the invoice number? Reply with the number only.")], image: image, effort: level) {
            switch event {
            case .text(let t): text += t
            case .stats(let s): stats = s
            case .end(let n): notice = n
            default: break
            }
        }
        print(item.name, level, text, stats as Any)
        #expect(text.contains("118") && text.count < 200 && !text.contains("think") && notice == nil, "\(item.name): \(text)")
    }
}

@Suite struct LocalMemoryTests {
    private func model(_ id: String) throws -> LocalModel { try #require(LocalModel.catalog.first { $0.id == id }) }

    /// Peaks of the README, on an M1 with 8 GB. They come from bytes divided by 2^20.
    @Test(arguments: [
        ("LFM3-VL-2B-MLX-4bit", 2500), ("Ternary-Bonsai-2-2B-mlx-2bit", 2200), ("Ternary-Bonsai-2-4B-mlx-2bit", 2900),
        ("Ministral-3-3B-Instruct-2512-GGUF", 3500), ("Ternary-Bonsai-2-9B-gguf", 4000), ("Qwen3.5-4B-MLX-4bit", 3800),
    ])
    func theEstimateIsNearWhatWasMeasured(id: String, megabytes: Int64) throws {
        let measured = Double(megabytes << 20), needed = Double(try model(id).needed())
        #expect(needed >= measured && needed < measured * 1.15, "\(id): \(needed / measured)")
    }

    /// What `llama-fit-params` of b12977 plans for the header of each file with 8,192 tokens, in MiB: weights,
    /// conversation and buffers, without the vision part. Nobody has run these here on the GPU.
    @Test(arguments: [
        ("gemma-4-E4B-it-GGUF", 5900, 559), ("Ministral-3-8B-Instruct-2512-GGUF", 6414, 461), ("Qwen3.5-9B-GGUF", 6317, 919),
        ("gemma-4-12B-it-qat-q4_0-gguf", 8662, 175), ("Ternary-Bonsai-2.5-27B-gguf", 8597, 629), ("Ministral-3-14B-Instruct-2512-GGUF", 9529, 879),
        ("gemma-4-26B-A4B-it-qat-q4_0-gguf", 15398, 1195), ("Inkling-2-Mini-GGUF", 17816, 642), ("Qwen3.8-27B-GGUF", 16741, 931),
        ("gemma-4-31B-it-qat-q4_0-gguf", 20426, 1201), ("Qwen4-35B-A3B-GGUF", 22807, 903),
    ])
    func theEstimateIsNearThePlanOfLlama(id: String, plan: Int64, visionMB: Int64) throws {
        let planned = Double((plan << 20) + visionMB * 1_000_000), needed = Double(try model(id).needed())
        #expect(needed > planned * 0.98 && needed < planned * 1.15, "\(id): \(needed / planned)")
    }

    /// What llama.cpp planned for the same weights with 16,384 tokens: github.com/ollama/ollama/issues/19757
    @Test func theEstimateIsNearWhatOthersReportForA27B() throws {
        let reported = Double((17_304 + 1_161) << 20), needed = Double(try model("Qwen3.8-27B-GGUF").needed())
        #expect(needed >= reported && needed < reported * 1.15)
    }

    /// What Metal says on an M1 with 8 GB, and what llama.cpp prints on others with macOS 15.
    @Test(arguments: [(8, 5727), (16, 11453), (24, 17180), (32, 22907), (36, 28991), (48, 38655), (64, 51540)])
    func typicalLimits(size: Int, megabytes: Int64) {
        #expect(LocalMac.typical(size).gpu / 1_000_000 - megabytes <= 0)
        #expect(megabytes - LocalMac.typical(size).gpu / 1_000_000 <= 1)
    }

    /// Of each model, in the order of `LocalMac.sizes`: fits, tight, without the GPU, no.
    @Test(arguments: [
        ("LFM3-VL-2B-MLX-4bit", "fffffff"), ("Ternary-Bonsai-2-2B-mlx-2bit", "fffffff"),
        ("Ternary-Bonsai-2-4B-mlx-2bit", "fffffff"), ("Ministral-3-3B-Instruct-2512-GGUF", "fffffff"),
        ("Ternary-Bonsai-2-9B-gguf", "tffffff"), ("Qwen3.5-4B-MLX-4bit", "tffffff"),
        ("gemma-4-E4B-it-GGUF", "wffffff"), ("Ministral-3-8B-Instruct-2512-GGUF", "wffffff"),
        ("Qwen3.5-9B-GGUF", "wffffff"), ("gemma-4-12B-it-qat-q4_0-gguf", "nffffff"),
        ("Ternary-Bonsai-2.5-27B-gguf", "ntfffff"), ("Ministral-3-14B-Instruct-2512-GGUF", "ntfffff"),
        ("gemma-4-26B-A4B-it-qat-q4_0-gguf", "nnwffff"), ("Inkling-2-Mini-GGUF", "nnwffff"),
        ("Qwen3.8-27B-GGUF", "nnwffff"), ("gemma-4-31B-it-qat-q4_0-gguf", "nnwwfff"),
        ("Qwen4-35B-A3B-GGUF", "nnnwtff"),
    ])
    func everyModelOnEveryMac(id: String, expected: String) throws {
        let item = try model(id)
        var found = ""
        for size in LocalMac.sizes {
            switch LocalMac.typical(size).fit(item) {
            case .fits: found += "f"
            case .tight: found += "t"
            case .withoutGPU: found += "w"
            case .no: found += "n"
            }
        }
        #expect(found == expected)
        #expect(expected.firstIndex(of: "f").map { LocalMac.sizes[expected.distance(from: expected.startIndex, to: $0)] } == item.memory)
    }

    @Test func theFirstModelsFitInASmallMac() {
        #expect(LocalModel.catalog.filter { !$0.isBig }.allSatisfy { $0.memory == 8 })
        #expect(LocalModel.readers.allSatisfy { LocalMac.typical(8).fit($0) == .fits })
        // Every one has a Mac where it fits.
        #expect(LocalModel.catalog.allSatisfy { LocalMac.typical($0.memory).fit($0) == .fits })
    }

    /// Reasoning and pictures need more room, and the estimate knows it. On 8 GB, the small one still goes on the GPU.
    @Test func aLongerContextNeedsMore() throws {
        let small = try model("Ministral-3-3B-Instruct-2512-GGUF"), big = try model("Ministral-3-14B-Instruct-2512-GGUF")
        #expect(small.needed(context: 20480) <= LocalMac.typical(8).gpu)
        // The rest of the M1 models, with the room of MLX.
        for item in LocalModel.catalog where item.engine == .mlx {
            #expect(item.needed(context: 20480) <= LocalMac.typical(8).gpu, "\(item.name)")
        }
        #expect(big.needed(context: 20480) - big.needed() == 12288 * 163_840)
    }

    @Test func theLimitOfTheDeviceDecides() throws {
        let big = try model("Ternary-Bonsai-2.5-27B-gguf"), small = try model("LFM3-VL-2B-MLX-4bit")
        var mac = LocalMac.typical(16)
        #expect(mac.fit(big) == .tight)
        // Newer versions of macOS, or `iogpu.wired_limit_mb`.
        mac.gpu = 12_713_000_000
        #expect(mac.fit(big) == .fits)
        // Without Metal only llama.cpp works.
        mac.gpu = 0
        #expect(mac.fit(big) == .withoutGPU && mac.fit(small) == .no)
        #expect(LocalMac.current.memory > 0)
    }
}

extension NetworkTests {
@MainActor @Suite(.serialized) struct LocalDownloadTests {
    private let folder = URL.temporaryDirectory.appending(path: "VistazoModels-\(UUID().uuidString)")
    private let settings = AppSettings(defaults: UserDefaults(suiteName: "VistazoTests-\(UUID().uuidString)")!)
    private let item = LocalModel.catalog[0]

    private func download(sha: String) async throws -> LocalModels {
        FakeServer.reply = { r in
            if r.url!.path.hasPrefix("/api/") {
                return (200, #"{"siblings":[{"rfilename":"config.json","size":2},{"rfilename":"modeling.py","size":9},{"rfilename":"../evil.json","size":9},{"rfilename":"model.safetensors","size":7,"lfs":{"sha256":"\#(sha)"}}]}"#)
            }
            return (200, r.url!.lastPathComponent == "config.json" ? "{}" : "weights")
        }
        let local = LocalModels(settings: settings, offered: [item], folder: folder, session: FakeServer.client.session,
                                // Not the real ones, which it would delete.
                                engines: [:])
        local.notifies = false
        #expect(settings.models(.local).isEmpty)
        local.download(item)
        for _ in 0..<200 where local.progress[item.id] != nil { try await Task.sleep(for: .milliseconds(20)) }
        return local
    }

    @Test func openingTheAppDeletesUnfinishedDownloads() throws {
        for name in [item.id, "another.partial"] {
            try FileManager.default.createDirectory(at: folder.appending(path: name), withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(at: folder) }
        let local = LocalModels(settings: settings, offered: [item], folder: folder, session: FakeServer.client.session, engines: [:])
        local.removeUnfinished()
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == [item.id])
    }

    @Test func downloadsOffersAndDeletes() async throws {
        let sha = SHA256.hash(data: Data("weights".utf8)).map { String(format: "%02x", $0) }.joined()
        let local = try await download(sha: sha)
        #expect(local.error == nil)
        // Neither code nor files outside the folder.
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: item.id).path).sorted() == ["config.json", "model.safetensors"])
        #expect(settings.models(.local) == [item.model])
        settings[.local].enabled = []
        local.reload()
        #expect(settings.models(.local).isEmpty)
        local.delete(item)
        #expect(!settings[.local].hasKey && local.installed.isEmpty)
    }

    /// llama.cpp comes with the first GGUF model and leaves with the last one.
    @Test func theEngineComesAndGoesWithItsModels() async throws {
        let work = URL.temporaryDirectory.appending(path: "VistazoTar-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work.appending(path: "llama"), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: work.appending(path: "llama/llama-server"))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: work.appending(path: "llama/llama-server").path)
        // FakeServer answers with text, so the archive is a tar without compression, which tar also reads.
        let tar = try Process.run(URL(filePath: "/usr/bin/tar"), arguments: ["--format", "ustar", "-cf", work.appending(path: "a.tar").path, "-C", work.path, "llama"])
        tar.waitUntilExit()
        let archive = try String(contentsOf: work.appending(path: "a.tar"), encoding: .utf8)
        let sha = SHA256.hash(data: Data(archive.utf8)).map { String(format: "%02x", $0) }.joined()
        let gguf = LocalModel(id: "m", name: "M", engine: .llama, bytes: 2, sources: [.init(repository: "a/b", revision: "r", files: ["Q4/m.gguf"])])
        FakeServer.reply = { r in
            if r.url!.host() == "github.com" { return (200, archive) }
            return (200, r.url!.path.hasPrefix("/api/") ? #"{"siblings":[{"rfilename":"Q4/m.gguf","size":2},{"rfilename":"other.gguf","size":2}]}"# : "ok")
        }
        for (hash, works) in [("00", false), (sha, true)] {
            var engine = LocalEngine.llama
            engine.sha256 = hash
            engine.root = folder.appending(path: "engines")
            engine.session = FakeServer.client.session
            let local = LocalModels(settings: settings, offered: [gguf], folder: folder.appending(path: "models"), session: FakeServer.client.session, engines: [.llama: engine])
            local.notifies = false
            local.download(gguf)
            for _ in 0..<200 where local.progress["m"] != nil { try await Task.sleep(for: .milliseconds(20)) }
            #expect(engine.isInstalled == works && local.installed.isEmpty != works && (local.error == nil) == works)
            guard works else { continue }
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "models/m/Q4").path) == ["m.gguf"])
            local.delete(gguf)
            #expect(!engine.isInstalled)
        }
    }

    @Test func withoutSpaceNothingIsDownloaded() async throws {
        FakeServer.reply = { _ in (500, "") }
        let gguf = LocalModel(id: "m", name: "M", engine: .llama, bytes: 5_000_000_000, sources: [])
        var engine = LocalEngine.llama
        engine.root = folder.appending(path: "engines")
        engine.session = FakeServer.client.session
        let local = LocalModels(settings: settings, offered: [gguf], folder: folder, session: FakeServer.client.session, engines: [.llama: engine])
        local.notifies = false
        #expect(try #require(local.freeSpace()) > 0)
        // Enough for the model, but not for the engine too.
        for (free, fits) in [(5_010_000_000, false), (6_000_000_000, true)] as [(Int64, Bool)] {
            local.freeSpace = { free }
            local.download(gguf)
            for _ in 0..<200 where local.progress["m"] != nil { try await Task.sleep(for: .milliseconds(20)) }
            let expected = AIError.noSpace(needed: 5_000_000_000 + engine.bytes, free: free).localizedDescription
            #expect((local.error == "M: " + expected) != fits)
        }
    }

    /// The right file, but it is not an archive.
    @Test func anEngineThatCannotBeUnpackedIsNotADamagedDownload() async throws {
        FakeServer.reply = { _ in (200, "not a tar") }
        defer { try? FileManager.default.removeItem(at: folder) }
        var engine = LocalEngine.llama
        engine.root = folder
        engine.session = FakeServer.client.session
        await #expect(throws: AIError.badDownload) { try await engine.install() }
        engine.sha256 = SHA256.hash(data: Data("not a tar".utf8)).map { String(format: "%02x", $0) }.joined()
        await #expect(throws: AIError.notUnpacked) { try await engine.install() }
    }

    private func opened() -> LocalModels {
        let local = LocalModels(settings: settings, offered: [item], folder: folder, session: FakeServer.client.session, engines: [:])
        local.notifies = false
        return local
    }
    private func finish(_ local: LocalModels) async throws {
        local.download(item)
        for _ in 0..<200 where local.progress[item.id] != nil { try await Task.sleep(for: .milliseconds(20)) }
    }

    @Test func aCutDownloadGoesOnWhereItWas() async throws {
        let sha = SHA256.hash(data: Data("weights".utf8)).map { String(format: "%02x", $0) }.joined()
        let list = #"{"siblings":[{"rfilename":"model.safetensors","size":7,"lfs":{"sha256":"\#(sha)"}}]}"#
        defer { FakeServer.cuts = { _ in false }; try? FileManager.default.removeItem(at: folder) }
        nonisolated(unsafe) var asked: [String?] = []
        let partial = folder.appending(path: item.id + ".partial"), file = partial.appending(path: "model.safetensors")
        // The server goes on, or sends all of it again, or what there was is of another version.
        for (answer, old, requests) in [((206, "ghts"), "wei", ["bytes=3-"]), ((200, "weights"), "wei", ["bytes=3-"]), ((206, "ghts"), "WEI", ["bytes=3-", nil])] as [((Int, String), String, [String?])] {
            FakeServer.cuts = { !$0.url!.path.hasPrefix("/api/") }
            FakeServer.reply = { $0.url!.path.hasPrefix("/api/") ? (200, list) : (200, "wei") }
            let cut = opened()
            try await finish(cut)
            #expect(cut.error != nil && cut.installed.isEmpty && cut.unfinished == [item.id: 3])

            // Vistazo is opened again.
            try Data(old.utf8).write(to: file)
            let local = opened()
            local.removeUnfinished()
            #expect(local.unfinished == [item.id: 3])
            asked = []
            FakeServer.cuts = { _ in false }
            FakeServer.reply = { r in
                if r.url!.path.hasPrefix("/api/") { return (200, list) }
                asked.append(r.value(forHTTPHeaderField: "Range"))
                return asked.last! == nil ? (200, "weights") : answer
            }
            try await finish(local)
            #expect(local.error == nil && local.unfinished.isEmpty && local.installed == [item.id])
            #expect(asked == requests)
            #expect(try Data(contentsOf: folder.appending(path: item.id + "/model.safetensors")) == Data("weights".utf8))
            local.delete(item)
        }
    }

    @Test func whatNobodyWantsOfADownloadIsDeleted() async throws {
        defer { FakeServer.cuts = { _ in false }; try? FileManager.default.removeItem(at: folder) }
        let partial = folder.appending(path: item.id + ".partial"), file = partial.appending(path: "model.safetensors")
        func leave(daysAgo: Double) throws {
            try FileManager.default.createDirectory(at: partial, withIntermediateDirectories: true)
            try Data("wei".utf8).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-daysAgo * 86400)], ofItemAtPath: file.path)
        }
        var isThere: Bool { FileManager.default.fileExists(atPath: partial.path) }
        try leave(daysAgo: 8)
        opened().removeUnfinished()
        #expect(!isThere)
        try leave(daysAgo: 6)
        let local = opened()
        local.removeUnfinished()
        #expect(isThere)
        local.discard(item)
        #expect(!isThere && local.unfinished.isEmpty)

        // Cancelled by the user.
        try leave(daysAgo: 0)
        FakeServer.reply = { _ in Thread.sleep(forTimeInterval: 0.3); return (200, "{}") }
        local.download(item)
        try await Task.sleep(for: .milliseconds(50))
        local.cancel(item)
        for _ in 0..<200 where local.progress[item.id] != nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(!isThere && local.error == nil && local.unfinished.isEmpty)
    }

    @Test func aDamagedFileIsNotKept() async throws {
        let local = try await download(sha: "00")
        #expect(local.error != nil && local.installed.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }
}
}

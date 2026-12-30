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
        await #expect(throws: AIError.provider("no memory")) { try await ask(runner(#"cat >/dev/null; echo '{"error":"no memory"}'; exit 1"#)) }
        await #expect(throws: AIError.localStopped) { try await ask(runner("cat >/dev/null; kill -9 $$")) }
        // Ends without reading the question.
        await #expect(throws: (any Error).self) { try await ask(runner("exit 1")) }
        await #expect(throws: AIError.noLocalHelper) { try await ask(LocalRunner(helper: URL(filePath: "/none"))) }
    }

    @Test func aBrokenLlamaServerIsReported() async throws {
        let ministral = try #require(LocalModel.catalog.first { $0.engine == .llama })
        var engine = LocalEngine.llama
        engine.root = URL.temporaryDirectory.appending(path: "VistazoEngines-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: engine.folder, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: runner("exit 1").helper, to: engine.main)
        let r = LocalRunner(llama: engine)
        await #expect(throws: AIError.localStopped) { for try await _ in r.stream(ministral.model, messages: question, image: image) {} }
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
            #expect(m.engine == .mlx ? files.isEmpty : files.count == 2 && files[1].contains("mmproj"), "\(m.name)")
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

@Test func theFirstModelsFitInASmallMac() {
    #expect(LocalModel.catalog.filter { !$0.isBig }.allSatisfy { $0.memory == 8 })
    // macOS leaves the GPU about two thirds of the memory, and the pictures need some too.
    #expect(LocalModel.catalog.allSatisfy { $0.bytes < Int64($0.memory) * 600_000_000 })
    #expect(LocalModel.catalog.allSatisfy { [8, 16, 32].contains($0.memory) })
    #expect(Set(LocalModel.catalog.map(\.id)).count == LocalModel.catalog.count)
    #expect(LocalModel.catalog.filter { $0.engine == .llama }.allSatisfy { $0.sources.flatMap { $0.files ?? [] }.count == 2 })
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
        let gguf = LocalModel(id: "m", name: "M", engine: .llama, bytes: 2, sources: [.init(repository: "a/b", revision: "r", files: ["m.gguf"])])
        FakeServer.reply = { r in
            if r.url!.host() == "github.com" { return (200, archive) }
            return (200, r.url!.path.hasPrefix("/api/") ? #"{"siblings":[{"rfilename":"m.gguf","size":2},{"rfilename":"other.gguf","size":2}]}"# : "ok")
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
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "models/m").path) == ["m.gguf"])
            local.delete(gguf)
            #expect(!engine.isInstalled)
        }
    }

    @Test func aDamagedFileIsNotKept() async throws {
        let local = try await download(sha: "00")
        #expect(local.error != nil && local.installed.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }
}
}

import CryptoKit
import Foundation
import Testing
@testable import Vistazo

/// The helper is replaced by a script, except in the test that is opt-in.
@Suite struct LocalRunnerTests {
    private let model = LocalModels.catalog[0].model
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
            q=$(cat); p=$(echo "$q" | sed -E 's/.*"image":"([^"]*)".*/\1/' | sed 's/\\//g')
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
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VISTAZO_LOCAL_HELPER"] != nil), arguments: LocalModels.catalog)
    func realModels(item: LocalModels.Item) async throws {
        let env = ProcessInfo.processInfo.environment
        let r = LocalRunner(helper: URL(filePath: env["VISTAZO_LOCAL_HELPER"]!), folder: URL(filePath: env["VISTAZO_LOCAL_MODELS"]!))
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
    }
}

extension NetworkTests {
@MainActor @Suite(.serialized) struct LocalDownloadTests {
    private let folder = URL.temporaryDirectory.appending(path: "VistazoModels-\(UUID().uuidString)")
    private let settings = AppSettings(defaults: UserDefaults(suiteName: "VistazoTests-\(UUID().uuidString)")!)
    private let item = LocalModels.catalog[0]

    private func download(sha: String) async throws -> LocalModels {
        FakeServer.reply = { r in
            if r.url!.path.hasPrefix("/api/") {
                return (200, #"{"siblings":[{"rfilename":"config.json","size":2},{"rfilename":"modeling.py","size":9},{"rfilename":"../evil.json","size":9},{"rfilename":"model.safetensors","size":7,"lfs":{"sha256":"\#(sha)"}}]}"#)
            }
            return (200, r.url!.lastPathComponent == "config.json" ? "{}" : "weights")
        }
        let local = LocalModels(settings: settings, folder: folder, session: FakeServer.client.session)
        #expect(settings.models(.local).isEmpty)
        local.download(item)
        for _ in 0..<200 where local.progress[item.id] != nil { try await Task.sleep(for: .milliseconds(20)) }
        return local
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

    @Test func aDamagedFileIsNotKept() async throws {
        let local = try await download(sha: "00")
        #expect(local.error != nil && local.installed.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }
}
}

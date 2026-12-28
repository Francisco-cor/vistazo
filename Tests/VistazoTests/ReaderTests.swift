import AppKit
import Testing
@testable import PaddleOCR
@testable import Vistazo

@MainActor @Suite struct ReaderTests {
    private func line(_ text: String, _ x: CGFloat, _ y: CGFloat, width: CGFloat? = nil) -> TextLayout.Line {
        .init(text: text, box: CGRect(x: x, y: y, width: width ?? CGFloat(text.count) * 10, height: 20))
    }

    @Test func codeKeepsItsIndentation() {
        #expect(TextLayout.text([line("return one", 40, 30), line("func one() {", 0, 0), line("}", 0, 60), line("let two = 2", 0, 90)])
            == "func one() {\n    return one\n}\nlet two = 2")
        // The letters of prose have different widths, and its margins mean nothing.
        #expect(TextLayout.text([line("A centred title", 60, 0, width: 90), line("Some prose below", 0, 30, width: 170), line("and another line", 0, 60, width: 140)])
            == "A centred title\nSome prose below\nand another line")
    }

    @Test func tablesGoByRowsAndColumnsOfProseOneByOne() {
        let table = [line("Item", 0, 0), line("Price", 200, 2), line("Design", 0, 30), line("1.200", 200, 30), line("Total", 0, 60), line("1.290", 200, 58)]
        #expect(TextLayout.text(table) == "Item\tPrice\nDesign\t1.200\nTotal\t1.290")
        let left = ["The first column", "has three lines", "and ends here ok"], right = ["The second column", "is read after it", "from top to end."]
        let prose = left.enumerated().map { line($1, 0, CGFloat($0) * 30) } + right.enumerated().map { line($1, 300, CGFloat($0) * 30) }
        #expect(TextLayout.text(prose.shuffled()) == (left + right).joined(separator: "\n"))
        #expect(TextLayout.text([]).isEmpty)
    }

    @Test func paddleUnderstandsItsModel() {
        // An accent alone must not end the list.
        let list = PaddleOCR.characters("PostProcess:\n  character_dict:\n  - '!'\n  - ''''\n  - \\\n  - \u{301}\n  - \u{85}\n  - a\nEnd: 1\n")
        #expect(list == ["!", "'", "\\", "\u{301}", "\u{85}", "a"])

        // Nothing, a, a, nothing, a, b
        let scores = [0, 1, 1, 0, 1, 2].flatMap { best in (0..<3).map { $0 == best ? Float(0.9) : 0.05 } }
        #expect(PaddleOCR.decode(scores, steps: 6, ["a", "b"]) == "aab")
        #expect(PaddleOCR.decode([Float](repeating: 0.33, count: 9), steps: 3, ["a", "b"]) == nil)

        var map = [Float](repeating: 0, count: 100 * 60)
        for y in 20..<30 { for x in 10..<70 { map[y * 100 + x] = 0.9 } }
        for y in 40..<50 { for x in 10..<70 { map[y * 100 + x] = 0.3 } }
        let found = PaddleOCR.regions(map, 100, 60)
        #expect(found.count == 1 && found[0].contains(CGRect(x: 10, y: 20, width: 60, height: 10)) && found[0].maxY < 40)
    }

    @Test func macOSReadsUntilTheChosenOneIsReady() throws {
        let settings = AppSettings(defaults: UserDefaults(suiteName: "VistazoTests-\(UUID().uuidString)")!)
        #expect(settings.textReader == .vision)
        let folder = URL.temporaryDirectory.appending(path: "VistazoReaders-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let local = LocalModels(settings: settings, offered: LocalModel.catalog + LocalModel.readers, folder: folder, engines: [:])
        #expect(TextReader.paddle.ready(local) == .vision && TextReader.miniCPM.ready(local) == .vision)
        let item = try #require(TextReader.paddle.model)
        try FileManager.default.createDirectory(at: folder.appending(path: item.id), withIntermediateDirectories: true)
        local.reload()
        #expect(TextReader.paddle.ready(local) == .paddle && TextReader.miniCPM.ready(local) == .vision)
        // They only read, so they are not offered to ask.
        #expect(!settings[.local].hasKey && !local.offered.contains(item) && local.readers.count == 2)
        #expect(Set((LocalModel.catalog + LocalModel.readers).map(\.id)).count == LocalModel.catalog.count + 2)
        #expect(LocalModel.readers.allSatisfy { $0.sources.allSatisfy { $0.revision.count == 40 } })
    }

    /// Downloads the real files: VISTAZO_READER=…/vistazo-ocr VISTAZO_READER_FOLDER=folder swift test --filter realReaders
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VISTAZO_READER"] != nil), arguments: TextReader.allCases)
    func realReaders(reader: TextReader) async throws {
        let env = ProcessInfo.processInfo.environment, folder = URL(filePath: env["VISTAZO_READER_FOLDER"]!)
        var runner = LocalRunner(folder: folder.appending(path: "models"))
        runner.reader = URL(filePath: env["VISTAZO_READER"]!)
        runner.onnx.root = folder.appending(path: "engines")
        runner.llama.root = folder.appending(path: "engines")
        if let item = reader.model {
            let settings = AppSettings(defaults: UserDefaults(suiteName: "VistazoTests-\(UUID().uuidString)")!)
            let local = LocalModels(settings: settings, offered: LocalModel.readers, folder: runner.folder, engines: [.llama: runner.llama, .onnx: runner.onnx])
            local.notifies = false
            if !local.installed.contains(item.id) { local.download(item) }
            while local.progress[item.id] != nil { try await Task.sleep(for: .milliseconds(200)) }
            #expect(local.error == nil && reader.ready(local) == reader)
        }
        let start = Date.now
        let text = try await reader.read(CanvasTests.wallpaper(1600, 900), runner: runner)
        print(reader.name, Date.now.timeIntervalSince(start), "s\n" + text)
        #expect(text.contains("Invoice 2026-118") && text.contains("Total") && text.contains("252.00"))
    }
}

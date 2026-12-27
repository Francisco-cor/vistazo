import CryptoKit
import Foundation

/// How a model on this Mac did, to compare them.
struct LocalStats: Codable, Equatable {
    /// From pressing Send to the first word; includes loading the model.
    var firstWord: Double
    var total: Double
    var tokensPerSecond: Double
    var memoryMB: Int
}

/// Small models that run on this Mac with MLX. Nothing leaves the computer.
@MainActor
final class LocalModels: ObservableObject {
    struct Item: Identifiable, Equatable {
        var repository: String
        /// The exact version, so that what was tested is what gets downloaded.
        var revision: String
        var name: String
        var bytes: Int64
        var id: String { repository.split(separator: "/").last.map(String.init) ?? repository }
        var model: AIModel { AIModel(provider: .local, model: id, name: name) }
        var page: URL { URL(string: "https://huggingface.co/\(repository)")! }
    }

    /// All of them see images. Ministral 3 is not here because mlx-swift-lm reduces its images to
    /// 336 pixels, and then it misreads the text.
    nonisolated static let catalog = [
        Item(repository: "LiquidAI/LFM3-VL-2B-MLX-4bit", revision: "831b59a48ce5185dd1bb3b88bc9ed96df2ec5f7d",
             name: "LFM3-VL 2B", bytes: 1_609_000_000),
        Item(repository: "prism-ml/Ternary-Bonsai-2-2B-mlx-2bit", revision: "1c6cbae21f8c38830ce337972b46fdae7b18eaaa",
             name: "Ternary Bonsai 2 2B", bytes: 1_213_000_000),
        Item(repository: "prism-ml/Ternary-Bonsai-2-4B-mlx-2bit", revision: "dff2caaa23fa8706164c44c10f1b58feb405f76a",
             name: "Ternary Bonsai 2 4B", bytes: 1_884_000_000),
    ]
    static let shared = LocalModels(settings: .shared)

    /// Part of each download that is done, from 0 to 1.
    @Published private(set) var progress: [String: Double] = [:]
    @Published private(set) var error: String?
    @Published private(set) var installed: Set<String> = []

    let folder: URL
    private let settings: AppSettings
    private let session: URLSession
    private var downloads: [String: Task<Void, Never>] = [:]

    init(settings: AppSettings, folder: URL = .applicationSupportDirectory.appending(path: "Vistazo/Models"),
         session: URLSession = .init(configuration: .ephemeral)) {
        self.settings = settings
        self.folder = folder
        self.session = session
        reload()
    }

    /// Looks at the disk and offers in the menu what is there.
    func reload() {
        let items = Self.catalog.filter { FileManager.default.fileExists(atPath: folder.appending(path: $0.id).path) }
        let before = settings[.local]
        let added = items.map(\.model).filter { !before.available.contains($0) }
        let state = AppSettings.ProviderState(
            hasKey: !items.isEmpty, available: items.map(\.model),
            enabled: before.enabled.intersection(items.map(\.model.id)).union(added.map(\.id)))
        installed = Set(items.map(\.id))
        if state != before { settings[.local] = state }
    }

    func download(_ item: Item) {
        guard downloads[item.id] == nil else { return }
        error = nil
        progress[item.id] = 0
        downloads[item.id] = Task {
            let partial = folder.appending(path: item.id + ".partial")
            do {
                try await fetch(item, into: partial)
                try FileManager.default.moveItem(at: partial, to: folder.appending(path: item.id))
            } catch {
                try? FileManager.default.removeItem(at: partial)
                if !Task.isCancelled { self.error = "\(item.name): \(error.localizedDescription)" }
            }
            downloads[item.id] = nil
            progress[item.id] = nil
            reload()
        }
    }

    func cancel(_ item: Item) { downloads[item.id]?.cancel() }

    func delete(_ item: Item) {
        do { try FileManager.default.removeItem(at: folder.appending(path: item.id)) } catch { self.error = error.localizedDescription }
        reload()
    }

    // MARK: Download

    struct RemoteFile: Decodable {
        struct LFS: Decodable { var sha256: String }
        var rfilename: String
        var size: Int64?
        var lfs: LFS?

        /// Weights, configuration and tokenizer. Never code, and nothing outside the folder.
        var isNeeded: Bool {
            !rfilename.contains("/") && !rfilename.hasPrefix(".")
                && ["json", "safetensors", "jinja"].contains((rfilename as NSString).pathExtension)
        }
    }

    private func fetch(_ item: Item, into partial: URL) async throws {
        struct Listing: Decodable { var siblings: [RemoteFile] }
        let list = URL(string: "https://huggingface.co/api/models/\(item.repository)/revision/\(item.revision)?blobs=true")!
        let (data, response) = try await session.data(from: list)
        try Self.check(response)
        let files = try JSONDecoder().decode(Listing.self, from: data).siblings.filter(\.isNeeded)
        let total = files.reduce(0) { $0 + ($1.size ?? 0) }
        guard total > 0 else { throw AIError.badResponse }
        try? FileManager.default.removeItem(at: partial)
        try FileManager.default.createDirectory(at: partial, withIntermediateDirectories: true)

        var done: Int64 = 0
        for file in files {
            let url = URL(string: "https://huggingface.co/\(item.repository)/resolve/\(item.revision)/")!.appending(path: file.rfilename)
            let before = done
            let watcher = DownloadWatcher { [weak self] bytes in
                Task { @MainActor in
                    guard let self, self.progress[item.id] != nil else { return }
                    self.progress[item.id] = Double(before + bytes) / Double(total)
                }
            }
            let (temporary, response) = try await session.download(from: url, delegate: watcher)
            try Self.check(response)
            let target = partial.appending(path: file.rfilename)
            try FileManager.default.moveItem(at: temporary, to: target)
            if let expected = file.lfs?.sha256 {
                guard try await Self.sha256(target) == expected else { throw AIError.badDownload }
            }
            try Task.checkCancellation()
            done += file.size ?? 0
        }
    }

    private static func check(_ response: URLResponse) throws {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw AIError.http(status: status, message: "Hugging Face") }
    }

    nonisolated static func sha256(_ file: URL) async throws -> String {
        try await Task.detached(priority: .utility) {
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            var hash = SHA256()
            while let part = try handle.read(upToCount: 4 << 20), !part.isEmpty { hash.update(data: part) }
            return hash.finalize().map { String(format: "%02x", $0) }.joined()
        }.value
    }

    private final class DownloadWatcher: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        let report: @Sendable (Int64) -> Void
        private var last = Date.distantPast
        init(_ report: @escaping @Sendable (Int64) -> Void) { self.report = report }
        func urlSession(_: URLSession, downloadTask: URLSessionDownloadTask, didWriteData: Int64,
                        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
            guard last.timeIntervalSinceNow < -0.2 else { return }
            last = .now
            report(totalBytesWritten)
        }
        func urlSession(_: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo: URL) {}
    }
}

/// Runs one question in the helper program. It loads the model, answers and exits, and that
/// gives all of its memory back to the system.
struct LocalRunner {
    var helper = Bundle.main.bundleURL.appending(path: "Contents/Helpers/vistazo-mlx.app/Contents/MacOS/vistazo-mlx")
    var folder = URL.applicationSupportDirectory.appending(path: "Vistazo/Models")
    var isAvailable: Bool { FileManager.default.isExecutableFile(atPath: helper.path) }

    /// One model at a time: two would not fit in the memory of a small Mac.
    private static let turn = Turn()

    private struct Question: Encodable {
        struct Message: Encodable { var role, text: String }
        var model, instructions: String
        var messages: [Message]
        var image: String
        /// A whole screen would take LFM3-VL three times longer without this, and it reads the same.
        var maxPixels = 1_500_000
    }
    private struct Line: Decodable {
        struct Stats: Decodable {
            var stop: String
            var generateSeconds: Double
            var tokens, peakMemoryMB: Int
        }
        var text, error: String?
        var done: Stats?
    }

    func stream(_ model: AIModel, messages: [ChatMessage], image: ImageAttachment) -> AsyncThrowingStream<WireFormat.Event, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                await Self.turn.take()
                do {
                    try Task.checkCancellation()
                    try await run(model, messages, image) { continuation.yield($0) }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
                await Self.turn.leave()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func run(_ model: AIModel, _ messages: [ChatMessage], _ image: ImageAttachment,
                     _ yield: (WireFormat.Event) -> Void) async throws {
        guard isAvailable else { throw AIError.noLocalHelper }
        let start = Date.now
        let picture = URL.temporaryDirectory.appending(path: UUID().uuidString + (image.mimeType == "image/png" ? ".png" : ".jpg"))
        defer { try? FileManager.default.removeItem(at: picture) }
        try image.data.write(to: picture)
        let question = Question(model: folder.appending(path: model.model).path, instructions: WireFormat.instructions,
                                messages: messages.map { .init(role: $0.role.rawValue, text: $0.text) }, image: picture.path)

        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = helper
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let ended = AsyncStream<Void>.makeStream()
        process.terminationHandler = { _ in ended.continuation.finish() }
        // If the helper dies early, writing to it must fail instead of ending Vistazo.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try process.run()
        try await withTaskCancellationHandler {
            try input.fileHandleForWriting.write(contentsOf: JSONEncoder().encode(question))
            try input.fileHandleForWriting.close()
            var first: Double?, finished = false, failure: String?
            for try await text in output.fileHandleForReading.bytes.lines {
                guard let line = try? JSONDecoder().decode(Line.self, from: Data(text.utf8)) else { continue }
                if let t = line.text {
                    first = first ?? Date.now.timeIntervalSince(start)
                    yield(.text(t))
                }
                failure = line.error ?? failure
                if let s = line.done {
                    finished = true
                    let total = Date.now.timeIntervalSince(start)
                    yield(.stats(LocalStats(firstWord: first ?? total, total: total,
                                            tokensPerSecond: s.generateSeconds > 0 ? Double(s.tokens) / s.generateSeconds : 0,
                                            memoryMB: s.peakMemoryMB)))
                    yield(.end(s.stop == "length" ? .truncated : nil))
                }
            }
            // The next model has to wait until this one's memory is free.
            for await _ in ended.stream {}
            try Task.checkCancellation()
            if let failure { throw AIError.provider(failure) }
            guard finished else { throw AIError.localStopped }
        } onCancel: { process.terminate() }
    }

    private actor Turn {
        private var busy = false
        private var waiting: [CheckedContinuation<Void, Never>] = []
        func take() async {
            guard busy else { return busy = true }
            await withCheckedContinuation { waiting.append($0) }
        }
        func leave() {
            if waiting.isEmpty { busy = false } else { waiting.removeFirst().resume() }
        }
    }
}

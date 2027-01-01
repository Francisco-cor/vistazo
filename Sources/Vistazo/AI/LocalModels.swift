import AppKit
import CryptoKit

/// Downloads the models of the catalog and offers the ones on disk.
@MainActor
final class LocalModels: ObservableObject {
    static let shared = LocalModels(settings: .shared)

    /// Part of each download that is done, from 0 to 1.
    @Published private(set) var progress: [String: Double] = [:]
    /// Bytes that there are of the ones that were cut.
    @Published private(set) var unfinished: [String: Int64] = [:]
    @Published private(set) var error: String?
    @Published private(set) var installed: Set<String> = []

    /// The part of the catalog that this build can run.
    private let all: [LocalModel]
    /// To ask them about a capture.
    var offered: [LocalModel] { all.filter { !LocalModel.readers.contains($0) } }
    /// To extract its text.
    var readers: [LocalModel] { all.filter { LocalModel.readers.contains($0) } }
    let folder: URL
    var notifies = true
    /// Bytes that can be used on the disk of the models; nil if macOS does not say.
    var freeSpace: () -> Int64?
    private let settings: AppSettings
    private let session: URLSession
    private let engines: [LocalModel.Engine: LocalEngine]
    private var downloads: [String: Task<Void, Never>] = [:]

    init(settings: AppSettings, offered: [LocalModel] = (LocalModel.catalog + LocalModel.readers).filter { LocalRunner().canRun($0) },
         folder: URL = .applicationSupportDirectory.appending(path: "Vistazo/Models"),
         session: URLSession = .init(configuration: .ephemeral), engines: [LocalModel.Engine: LocalEngine] = [.llama: .llama, .onnx: .onnx]) {
        self.settings = settings
        all = offered
        self.folder = folder
        self.session = session
        self.engines = engines
        freeSpace = { Self.freeSpace(folder) }
        reload()
    }

    var notInstalled: [LocalModel] { offered.filter { !installed.contains($0.id) } }
    /// Of everything that is being downloaded.
    var overallProgress: Double? { progress.isEmpty ? nil : progress.values.reduce(0, +) / Double(progress.count) }

    /// Looks at the disk and offers in the menu what is there.
    func reload() {
        let present = all.filter { FileManager.default.fileExists(atPath: folder.appending(path: $0.id).path) }
        let items = present.filter { !LocalModel.readers.contains($0) }
        let before = settings[.local]
        let added = items.map(\.model).filter { !before.available.contains($0) }
        let state = AppSettings.ProviderState(
            hasKey: !items.isEmpty, available: items.map(\.model),
            enabled: before.enabled.intersection(items.map(\.model.id)).union(added.map(\.id)))
        installed = Set(present.map(\.id))
        unfinished = [:]
        for item in all where !installed.contains(item.id) && downloads[item.id] == nil {
            let size = Self.contents(partial(item)).size
            if size > 0 { unfinished[item.id] = size }
        }
        if state != before { settings[.local] = state }
    }

    private func partial(_ item: LocalModel) -> URL { folder.appending(path: item.id + ".partial") }

    private static func contents(_ folder: URL) -> (size: Int64, date: Date) {
        var size: Int64 = 0, date = Date.distantPast
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        for case let url as URL in FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys) ?? .init() {
            guard let about = try? url.resourceValues(forKeys: Set(keys)), about.isRegularFile == true else { continue }
            size += Int64(about.fileSize ?? 0)
            date = max(date, about.contentModificationDate ?? date)
        }
        return (size, date)
    }

    /// A cut download can go on for a week. What nobody came back for can take gigabytes. Only when opening the app.
    func removeUnfinished() {
        guard downloads.isEmpty else { return }
        let waiting = Set(all.filter { !installed.contains($0.id) && Self.contents(partial($0)).date.timeIntervalSinceNow > -7 * 86400 }
            .map { partial($0).lastPathComponent })
        for place in [folder] + engines.values.map(\.root) {
            for url in (try? FileManager.default.contentsOfDirectory(at: place, includingPropertiesForKeys: nil)) ?? []
            where url.pathExtension == "partial" && !waiting.contains(url.lastPathComponent) { try? FileManager.default.removeItem(at: url) }
        }
        reload()
    }

    /// Forgets what was downloaded of a model that was not finished.
    func discard(_ item: LocalModel) {
        guard downloads[item.id] == nil else { return }
        try? FileManager.default.removeItem(at: partial(item))
        reload()
    }

    func download(_ item: LocalModel) {
        guard downloads[item.id] == nil else { return }
        error = nil
        progress[item.id] = 0
        downloads[item.id] = Task {
            let partial = partial(item)
            do {
                try checkSpace(item)
                try await engines[item.engine]?.install()
                try await fetch(item, into: partial)
                try FileManager.default.moveItem(at: partial, to: folder.appending(path: item.id))
                notify("\(item.name) is ready", "checkmark.circle", nil)
            } catch {
                // Whoever cancels does not want it. A cut connection is another matter.
                if Task.isCancelled { try? FileManager.default.removeItem(at: partial) } else {
                    self.error = "\(item.name): \(error.localizedDescription)"
                    notify("\(item.name) could not be downloaded", "exclamationmark.triangle", error.localizedDescription)
                }
            }
            downloads[item.id] = nil
            progress[item.id] = nil
            reload()
            removeUnusedEngine()
        }
    }

    private func checkSpace(_ item: LocalModel) throws {
        let engine = engines[item.engine].map { $0.isInstalled ? 0 : $0.bytes } ?? 0
        // The other downloads have not taken all of theirs yet.
        let others = all.filter { $0.id != item.id }.reduce(0.0) { $0 + Double($1.bytes) * (progress[$1.id].map { 1 - $0 } ?? 0) }
        let needed = max(0, item.bytes - Self.contents(partial(item)).size) + engine + Int64(others)
        guard let free = freeSpace(), free < needed else { return }
        throw AIError.noSpace(needed: needed, free: free)
    }

    /// With what macOS can empty by itself. The folder may not exist yet.
    nonisolated private static func freeSpace(_ folder: URL) -> Int64? {
        var place = folder
        while !FileManager.default.fileExists(atPath: place.path), place.path != "/" { place.deleteLastPathComponent() }
        let values = try? place.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        // The first one is 0 in some disks that are not the one of the system.
        let free = max(values?.volumeAvailableCapacityForImportantUsage ?? 0, Int64(values?.volumeAvailableCapacity ?? 0))
        return free > 0 ? free : nil
    }

    /// The download may end when the menu it began in is long gone.
    private func notify(_ title: LocalizedStringResource, _ symbol: String, _ detail: String?) {
        guard notifies, let screen = NSScreen.underPointer else { return }
        Toast.show(title, symbol: symbol, detail: detail, on: screen)
    }

    func cancel(_ item: LocalModel) { downloads[item.id]?.cancel() }

    func delete(_ item: LocalModel) {
        do { try FileManager.default.removeItem(at: folder.appending(path: item.id)) } catch { self.error = error.localizedDescription }
        reload()
        removeUnusedEngine()
    }

    private func removeUnusedEngine() {
        for (kind, engine) in engines where engine.isInstalled {
            let used = all.contains { $0.engine == kind && (installed.contains($0.id) || downloads[$0.id] != nil) }
            if !used { engine.uninstall() }
        }
    }

    // MARK: Download

    struct RemoteFile: Decodable {
        struct LFS: Decodable { var sha256: String }
        var rfilename: String
        var size: Int64?
        var lfs: LFS?

        /// Never code, and nothing outside the folder.
        func isNeeded(_ source: LocalModel.Source) -> Bool {
            if let files = source.files { return files.contains(rfilename) }
            return !rfilename.contains("/") && !rfilename.hasPrefix(".")
                && ["json", "safetensors", "jinja"].contains((rfilename as NSString).pathExtension)
        }
    }

    private func fetch(_ item: LocalModel, into partial: URL) async throws {
        struct Listing: Decodable { var siblings: [RemoteFile] }
        var files: [(url: URL, file: RemoteFile, folder: String)] = []
        for source in item.sources {
            let list = URL(string: "https://huggingface.co/api/models/\(source.repository)/revision/\(source.revision)?blobs=true")!
            let (data, response) = try await session.data(from: list)
            try Self.check(response)
            let found = try JSONDecoder().decode(Listing.self, from: data).siblings.filter { $0.isNeeded(source) }
            guard !found.isEmpty, found.count == source.files?.count ?? found.count else { throw AIError.badResponse }
            let base = URL(string: "https://huggingface.co/\(source.repository)/resolve/\(source.revision)/")!
            files += found.map { (base.appending(path: $0.rfilename), $0, source.folder) }
        }
        let total = files.reduce(0) { $0 + ($1.file.size ?? 0) }
        guard total > 0 else { throw AIError.badResponse }
        var done: Int64 = 0
        for (url, file, inner) in files {
            let before = done
            let report: @Sendable (Int64) -> Void = { [weak self] bytes in
                Task { @MainActor in
                    guard let self, self.progress[item.id] != nil else { return }
                    self.progress[item.id] = Double(before + bytes) / Double(total)
                }
            }
            let place = inner.isEmpty ? partial : partial.appending(path: inner)
            let target = place.appending(path: file.rfilename)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            while true {
                // Only what can be checked at the end is worth going on with.
                let had = file.lfs == nil ? 0 : Int64((try? target.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                do {
                    if had == 0 || had != file.size { try await Appender.download(url, from: had, to: target, with: session, report) }
                } catch let error where !(error is URLError || error is AIError) {
                    // It could not be written. With the disk full, this is the room that is missing.
                    try? FileManager.default.removeItem(at: partial)
                    throw error
                }
                try Task.checkCancellation()
                guard let expected = file.lfs?.sha256, try await Self.sha256(target) != expected else { break }
                try FileManager.default.removeItem(at: target)
                // What there was may be of an older version: once more, from the beginning.
                if had == 0 {
                    try? FileManager.default.removeItem(at: partial)
                    throw AIError.badDownload
                }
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

    /// Writes each piece at the end of a file, which stays there if the connection is cut.
    private final class Appender: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let file: FileHandle, report: @Sendable (Int64) -> Void
        private var size: Int64, last = Date.distantPast, failure: Error?
        private var end: CheckedContinuation<Void, Error>?

        private init(_ file: FileHandle, _ size: Int64, _ report: @escaping @Sendable (Int64) -> Void) {
            (self.file, self.size, self.report) = (file, size, report)
        }

        static func download(_ url: URL, from start: Int64, to target: URL, with session: URLSession, _ report: @escaping @Sendable (Int64) -> Void) async throws {
            if start == 0 { try Data().write(to: target) }
            let file = try FileHandle(forWritingTo: target)
            defer { try? file.close() }
            try file.seekToEnd()
            var request = URLRequest(url: url)
            if start > 0 { request.setValue("bytes=\(start)-", forHTTPHeaderField: "Range") }
            let writer = Appender(file, start, report), task = session.dataTask(with: request)
            task.delegate = writer
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (end: CheckedContinuation<Void, Error>) in
                    writer.end = end
                    task.resume()
                }
            } onCancel: { task.cancel() }
        }

        func urlSession(_: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            do {
                // The server may ignore the start that was asked and send all of it.
                if status == 200 { try file.truncate(atOffset: 0); size = 0 }
                else if status != 206 || size == 0 { throw AIError.http(status: status, message: "Hugging Face") }
            } catch { failure = error }
            completionHandler(failure == nil ? .allow : .cancel)
        }
        func urlSession(_: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard failure == nil else { return }
            do { try file.write(contentsOf: data) } catch {
                failure = error
                return dataTask.cancel()
            }
            size += Int64(data.count)
            guard last.timeIntervalSinceNow < -0.2 else { return }
            last = .now
            report(size)
        }
        func urlSession(_: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let error = failure ?? error { end?.resume(throwing: error) } else { end?.resume() }
            end = nil
        }
    }
}

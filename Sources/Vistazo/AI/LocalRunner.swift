import CoreGraphics
import Darwin
import Foundation

/// How a model on this Mac did, to compare them.
struct LocalStats: Codable, Equatable {
    /// From pressing Send to the first word; includes loading the model.
    var firstWord: Double
    var total: Double
    var tokensPerSecond: Double
    var memoryMB: Int
    /// Messages from the beginning that did not fit.
    var leftOut: Int?
}

/// Runs one question in a program of its own: Vistazo's helper for MLX, or llama.cpp's server for
/// GGUF. It loads the model, answers and exits, and that gives all of its memory back to the system.
struct LocalRunner {
    var helper = Bundle.main.bundleURL.appending(path: "Contents/Helpers/vistazo-mlx.app/Contents/MacOS/vistazo-mlx")
    var folder = URL.applicationSupportDirectory.appending(path: "Vistazo/Models")
    var llama = LocalEngine.llama
    var onnx = LocalEngine.onnx
    /// Reads text with PP-OCRv6.
    var reader = Bundle.main.bundleURL.appending(path: "Contents/Helpers/vistazo-ocr")
    var mac = LocalMac.current

    func canRun(_ m: LocalModel) -> Bool {
        switch m.engine {
        case .mlx: FileManager.default.isExecutableFile(atPath: helper.path)
        case .llama: LocalEngine.isSupported
        case .onnx: LocalEngine.isSupported && FileManager.default.isExecutableFile(atPath: reader.path)
        }
    }

    /// One model at a time: two would not fit in the memory of a small Mac.
    private static let turn = Turn()

    private struct Question: Encodable {
        struct Message: Encodable {
            var role, text: String
            /// Paths of its pictures.
            var images: [String]
        }
        var model, instructions: String
        var messages: [Message]
        /// A whole screen would take LFM3-VL three times longer without this, and it reads the same.
        var maxPixels = 1_500_000
        /// Tokens to spend on reasoning; 0 switches it off.
        var thinking = 0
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

    func stream(_ model: AIModel, messages: [ChatMessage], image: ImageAttachment?, added: AddedImages = [:], effort: Effort? = nil) -> AsyncThrowingStream<WireFormat.Event, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                await Self.turn.take()
                do {
                    try Task.checkCancellation()
                    guard let local = (LocalModel.catalog + LocalModel.readers).first(where: { $0.id == model.model }), canRun(local) else { throw AIError.noLocalHelper }
                    let kept = Self.recent(messages, image, added, for: local), leftOut = messages.count - kept.count
                    func yield(_ event: WireFormat.Event) {
                        guard case .stats(var s) = event, leftOut > 0 else { continuation.yield(event); return }
                        s.leftOut = leftOut
                        continuation.yield(.stats(s))
                    }
                    switch local.engine {
                    case .mlx: try await runMLX(local, kept, image, added, effort ?? .off, yield)
                    case .llama: try await runLlama(local, kept, image, added, effort ?? .off, yield)
                    case .onnx: throw AIError.noLocalHelper
                    }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
                await Self.turn.leave()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: Room

    /// Tokens of the answer, as in `WireFormat.local`.
    private static let answer = 1024

    /// Tokens of the messages with their pictures, and of the answer. The text is a guess, 3 bytes for each,
    /// or 2 in the newest message: if it does not fit, there is nothing to leave out.
    private static func size(_ messages: [ChatMessage], _ image: ImageAttachment?, _ added: AddedImages, _ model: LocalModel) -> Int {
        let pictures = messages.reduce(image == nil ? 0 : 1) { $0 + (added[$1.id]?.count ?? 0) }
        let text = messages.dropLast().reduce(0) { $0 + $1.text.utf8.count / 3 + 8 } + (messages.last?.text.utf8.count ?? 0) / 2
        return 300 + text + pictures * model.perPicture + answer
    }

    /// Tokens for the conversation and the answer, without the reasoning. More room takes more memory: added
    /// pictures bring theirs up to a limit, and only the newest question can go over it.
    static func context(_ messages: [ChatMessage], _ image: ImageAttachment?, _ added: AddedImages, for model: LocalModel) -> Int {
        let limit = 20_480, pictures = messages.reduce(0) { $0 + (added[$1.id]?.count ?? 0) }
        // MLX has no fixed room. It only takes the memory of what there is.
        let usual = model.engine == .mlx ? limit : min(LocalModel.context + pictures * model.perPicture, limit)
        return max(usual, size(messages.suffix(1), image, added, model))
    }

    /// The turns that fit, without the oldest ones. The newest question always stays, and the capture goes
    /// with the first question there is.
    static func recent(_ messages: [ChatMessage], _ image: ImageAttachment?, _ added: AddedImages, for model: LocalModel) -> [ChatMessage] {
        var kept = messages
        while let next = kept.indices.dropFirst().first(where: { kept[$0].role == .user }) {
            if size(kept, image, added, model) <= context(kept, image, added, for: model) { break }
            kept.removeFirst(next)
        }
        return kept
    }

    private func runMLX(_ model: LocalModel, _ messages: [ChatMessage], _ image: ImageAttachment?, _ added: AddedImages,
                     _ effort: Effort, _ yield: (WireFormat.Event) -> Void) async throws {
        let start = Date.now
        let pictures = URL.temporaryDirectory.appending(path: "Vistazo-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: pictures, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: pictures) }
        let attached = WireFormat.pictures(messages, image, added)
        let paths = try attached.map { try $0.map { p in
            let file = pictures.appending(path: UUID().uuidString + (p.mimeType == "image/png" ? ".png" : ".jpg"))
            try p.data.write(to: file)
            return file.path
        } }
        let question = Question(model: folder.appending(path: model.id).path, instructions: WireFormat.instructions(attached),
                                messages: zip(messages, paths).map { .init(role: $0.role.rawValue, text: $0.text, images: $1) }, thinking: effort.localBudget)

        let process = Process(), input = Pipe(), output = Pipe(), log = ErrorLog()
        Self.isolate(process, helper, [])
        process.standardInput = input
        process.standardOutput = output
        process.standardError = log.pipe
        let ended = AsyncStream<Void>.makeStream()
        process.terminationHandler = { _ in ended.continuation.finish() }
        // If the helper dies early, writing to it must fail instead of ending Vistazo.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try process.run()
        let watchdog = Self.watchdog(for: process)
        defer { watchdog?.terminate() }
        try await withTaskCancellationHandler {
            // If it is already dead, how it ended says more than this error.
            try? input.fileHandleForWriting.write(contentsOf: JSONEncoder().encode(question))
            try? input.fileHandleForWriting.close()
            var first: Double?, finished = false, failure: String?
            for try await text in output.fileHandleForReading.bytes.textLines {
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
            guard finished, failure == nil else {
                throw Self.failure(process, await log.text() + (failure ?? ""), hadStarted: first != nil)
            }
        } onCancel: { process.terminate() }
    }

    // MARK: Extracting text

    /// The text of a picture, read by one of `LocalModel.readers`.
    func read(_ image: CGImage, with model: LocalModel) async throws -> String {
        guard model.engine == .onnx else {
            // It understands whole screens as they are, and more pixels only make it slower.
            guard let picture = ImageFile.attachment(image, maxSide: 2940) else { throw AIError.badImage }
            var text = ""
            for try await event in stream(model.model, messages: [ChatMessage(role: .user, text: "")], image: picture) {
                if case .text(let t) = event { text += t }
            }
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        try await onnx.install()
        guard let png = ImageFile.png(image) else { throw AIError.badImage }
        let picture = URL.temporaryDirectory.appending(path: "Vistazo-" + UUID().uuidString + ".png")
        try png.write(to: picture)
        defer { try? FileManager.default.removeItem(at: picture) }
        let process = Process(), output = Pipe()
        Self.isolate(process, reader, [onnx.main.path, folder.appending(path: model.id).path, picture.path])
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        return try await withTaskCancellationHandler {
            var answer: [String: String] = [:]
            for try await line in output.fileHandleForReading.bytes.textLines {
                answer = (try? JSONDecoder().decode([String: String].self, from: Data(line.utf8))) ?? answer
            }
            try Task.checkCancellation()
            if let error = answer["error"] { throw AIError.provider(error) }
            guard let text = answer["text"] else { throw AIError.localStopped }
            return text
        } onCancel: { process.terminate() }
    }

    // MARK: llama.cpp

    private func runLlama(_ model: LocalModel, _ messages: [ChatMessage], _ image: ImageAttachment?, _ added: AddedImages,
                          _ effort: Effort, _ yield: (WireFormat.Event) -> Void) async throws {
        let start = Date.now
        let files = model.sources.flatMap { $0.files ?? [] }.map { folder.appending(path: model.id).appending(path: $0) }
        guard files.count > 1, let vision = files.last else { throw AIError.badResponse }
        // Normally it came with the model, but a new version of Vistazo may use a new one.
        try await llama.install()
        let context = Self.context(messages, image, added, for: model) + effort.localBudget

        // Over its limit Metal fails. Without the GPU, repacking would keep a second copy of the weights.
        let place = model.needed(context: context) > mac.gpu ? ["--device", "none", "--no-mmproj-offload", "--no-repack"] : ["-ngl", "99"]
        let arguments = [
            "-m", files[0].path, "--mmproj", vision.path, "-c", "\(context)", "-np", "1", "--cache-ram", "0",
            "--reasoning-budget", "\(effort.localBudget)", "--reasoning-budget-message", "\n\nI have thought enough. Now I will write only the final answer.\n",
            "--no-webui", "--offline", "--host", "127.0.0.1",
        ] + place
        for isLast in [false, true] {
            do {
                return try await serve(arguments, model, files[0], messages, image, added, effort, start, yield)
            } catch is PortTaken { if isLast { throw AIError.localNotStarted } }
        }
    }

    /// Another program took the port before the server did.
    private struct PortTaken: Error {}

    private func serve(_ arguments: [String], _ model: LocalModel, _ weights: URL, _ messages: [ChatMessage], _ image: ImageAttachment?,
                       _ added: AddedImages, _ effort: Effort, _ start: Date, _ yield: (WireFormat.Event) -> Void) async throws {
        let port = try Self.freePort(), key = UUID().uuidString
        let process = Process(), log = ErrorLog()
        Self.isolate(process, llama.main, arguments + ["--port", "\(port)"], listens: true)
        // Other programs on the Mac cannot use the server without the key, nor see it in the arguments.
        process.environment = ["LLAMA_API_KEY": key, "HOME": NSHomeDirectory(), "TMPDIR": NSTemporaryDirectory()]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = log.pipe
        // Without a handler, `waitUntilExit` may wait forever in another thread.
        process.terminationHandler = { _ in }
        try process.run()
        let watchdog = Self.watchdog(for: process)

        let result: Result<Void, Error>
        var hasStarted = false
        do {
            try await withTaskCancellationHandler {
                try await waitUntilReady(port, process, model)
                hasStarted = true
                try await ask(port, key, process, model, weights, messages, image, added, effort, start, yield)
            } onCancel: { process.terminate() }
            result = .success(())
        } catch { result = .failure(error) }

        let died = !process.isRunning
        process.terminate()
        // The next model has to wait until this one's memory is free. The task may be cancelled, and
        // then a stream would not wait.
        await withCheckedContinuation { done in
            DispatchQueue.global().async {
                let limit = Date.now.addingTimeInterval(5)
                while process.isRunning, Date.now < limit { usleep(20_000) }
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                process.waitUntilExit()
                done.resume()
            }
        }
        watchdog?.terminate()
        try Task.checkCancellation()
        guard case .failure(let error) = result else { return }
        let text = await log.text()
        if !hasStarted, text.contains("couldn't bind") { throw PortTaken() }
        if died || !hasStarted || ErrorLog.isAboutMemory(text) { throw Self.failure(died ? process : nil, text, hadStarted: hasStarted) }
        throw error
    }

    private static func localSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        // Without the GPU, reading a whole screen takes minutes.
        configuration.timeoutIntervalForRequest = 900
        return URLSession(configuration: configuration)
    }

    /// Seconds that a model has to load: two minutes, and ten seconds more for each GB.
    static func patience(_ model: LocalModel) -> Double { 120 + Double(model.bytes) / 100_000_000 }

    private func waitUntilReady(_ port: UInt16, _ process: Process, _ model: LocalModel) async throws {
        let session = Self.localSession(), start = Date.now
        defer { session.invalidateAndCancel() }
        // It may accept the connection and not answer.
        let health = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/health")!, timeoutInterval: 3)
        while true {
            try Task.checkCancellation()
            guard process.isRunning, Date.now.timeIntervalSince(start) < Self.patience(model) else { throw AIError.localNotStarted }
            if let (_, r) = try? await session.data(for: health), (r as? HTTPURLResponse)?.statusCode == 200 { return }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    private func ask(_ port: UInt16, _ key: String, _ process: Process, _ model: LocalModel, _ weights: URL, _ messages: [ChatMessage],
                     _ image: ImageAttachment?, _ added: AddedImages, _ effort: Effort, _ start: Date, _ yield: (WireFormat.Event) -> Void) async throws {
        let session = Self.localSession()
        defer { session.invalidateAndCancel() }
        let base = URL(string: "http://127.0.0.1:\(port)")!

        let request = if let image, LocalModel.readers.contains(model) {
            try WireFormat.reading(model.id, key: key, image: image, base: base)
        } else {
            try WireFormat.local(model.id, key: key, messages: messages, image: image, added: added, effort: effort, base: base)
        }
        let (bytes, response) = try await session.bytes(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        var first: Double?, end: WireFormat.Event?, speed = 0.0
        for try await line in bytes.textLines {
            guard status == 200 else {
                let json = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? WireFormat.JSON
                throw AIError.http(status: status, message: json.flatMap(WireFormat.errorMessage) ?? "")
            }
            for event in try WireFormat.events(.local, line: line) {
                if case .end = event { end = event; continue }
                first = first ?? Date.now.timeIntervalSince(start)
                yield(event)
            }
            speed = WireFormat.llamaSpeed(line) ?? speed
        }
        guard let end else { throw AIError.interrupted }
        let total = Date.now.timeIntervalSince(start)
        // The weights are read straight from the file, and the system does not count them as the server's.
        let mapped = (try? weights.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        yield(.stats(LocalStats(firstWord: first ?? total, total: total, tokensPerSecond: speed,
                                memoryMB: (Self.peakMemory(process.processIdentifier) + mapped) >> 20)))
        yield(end)
    }

    // MARK: Processes

    /// Whatever the program does, nothing of the capture can leave the Mac: it has no network, or only
    /// connections from this same Mac.
    private static func isolate(_ process: Process, _ program: URL, _ arguments: [String], listens: Bool = false) {
        let rules = "(version 1)(allow default)(deny network*)" + (listens ? "(allow network-bind network-inbound (local ip \"localhost:*\"))" : "")
        process.executableURL = URL(filePath: "/usr/bin/sandbox-exec")
        process.arguments = ["-p", rules, program.path] + arguments
    }

    /// Why a program did not finish. What it wrote is only searched, never shown or kept.
    private static func failure(_ process: Process?, _ text: String, hadStarted: Bool) -> AIError {
        // When there is no memory left, macOS kills the biggest ones without a word.
        let wasKilled = process.map { !$0.isRunning && $0.terminationReason == .uncaughtSignal && $0.terminationStatus == SIGKILL } ?? false
        if wasKilled || ErrorLog.isAboutMemory(text) { return .localNoMemory }
        return hadStarted ? .localStopped : .localNotStarted
    }

    /// The end of what a program writes as errors.
    final class ErrorLog: @unchecked Sendable {
        let pipe = Pipe()
        private let lock = NSLock()
        private var data = Data()
        private let closed = DispatchSemaphore(value: 0)

        init() {
            // It has to be read even if nobody wants it: with a full pipe, the program would wait forever.
            pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let new = handle.availableData
                guard !new.isEmpty else {
                    handle.readabilityHandler = nil
                    self?.closed.signal()
                    return
                }
                self?.add(new)
            }
        }
        private func add(_ new: Data) { lock.withLock { data = Data((data + new).suffix(16_384)) } }

        /// Once the program has ended.
        func text() async -> String {
            await withCheckedContinuation { done in
                DispatchQueue.global().async { [self] in
                    _ = closed.wait(timeout: .now() + 1)
                    done.resume(returning: lock.withLock { String(decoding: data, as: UTF8.self) })
                }
            }
        }

        static func isAboutMemory(_ text: String) -> Bool {
            let signs = ["insufficient memory", "outofmemory", "out of memory", "failed to allocate", "unable to allocate", "attempting to allocate"]
            return signs.contains { text.localizedCaseInsensitiveContains($0) }
        }
    }

    /// If Vistazo ends without closing the program, the pipe closes and this ends it.
    private static func watchdog(for process: Process) -> Process? {
        let dog = Process()
        dog.executableURL = URL(filePath: "/bin/sh")
        dog.arguments = ["-c", "cat >/dev/null; kill \(process.processIdentifier); sleep 1; kill -9 \(process.processIdentifier)"]
        dog.standardInput = Pipe()
        return (try? dog.run()) == nil ? nil : dog
    }

    private static func freePort() throws -> UInt16 {
        let s = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(s) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, size) == 0 && getsockname(s, $0, &size) == 0 }
        }
        guard ok else { throw POSIXError(.EADDRNOTAVAIL) }
        return UInt16(bigEndian: address.sin_port)
    }

    private static func peakMemory(_ pid: pid_t) -> Int {
        var info = rusage_info_v4()
        let ok = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) == 0 }
        }
        return ok ? Int(info.ri_lifetime_max_phys_footprint) : 0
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

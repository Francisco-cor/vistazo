import Foundation

/// llama.cpp's server, which runs the GGUF models. It is not part of the app: it is downloaded with
/// the first of those models and deleted with the last one.
struct LlamaEngine {
    /// To update it, change both and run the `realModels` test again.
    static let version = "b12977"
    var sha256 = "3eca6041c3a4e1a42c56136c34b88c55f5dc52028b8947f3e688548de1d7b1c9"
    var root = URL.applicationSupportDirectory.appending(path: "Vistazo/Engines")
    var session = URLSession(configuration: .ephemeral)

    static var isSupported: Bool {
        #if arch(arm64)
        true
        #else
        false
        #endif
    }
    var folder: URL { root.appending(path: "llama-\(Self.version)") }
    var server: URL { folder.appending(path: "llama-server") }
    var isInstalled: Bool { FileManager.default.isExecutableFile(atPath: server.path) }

    func install() async throws {
        guard !isInstalled else { return }
        let url = URL(string: "https://github.com/ggml-org/llama.cpp/releases/download/\(Self.version)/llama-\(Self.version)-bin-macos-arm64.tar.gz")!
        let (archive, response) = try await session.download(from: url)
        defer { try? FileManager.default.removeItem(at: archive) }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw AIError.http(status: status, message: "llama.cpp") }
        // Nothing from the archive is unpacked, let alone run, unless it is the exact file that was tested.
        guard try await LocalModels.sha256(archive) == sha256 else { throw AIError.badDownload }

        let files = FileManager.default
        let partial = root.appending(path: UUID().uuidString + ".partial")
        defer { try? files.removeItem(at: partial) }
        try files.createDirectory(at: partial, withIntermediateDirectories: true)
        let tar = Process()
        tar.executableURL = URL(filePath: "/usr/bin/tar")
        tar.arguments = ["-xzf", archive.path, "-C", partial.path, "--strip-components", "1"]
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            tar.terminationHandler = { $0.terminationStatus == 0 ? done.resume() : done.resume(throwing: AIError.badDownload) }
            do { try tar.run() } catch {
                tar.terminationHandler = nil
                done.resume(throwing: error)
            }
        }
        try Task.checkCancellation()
        // Another download may have finished first.
        guard !isInstalled else { return }
        // Versions that an older Vistazo left.
        for old in (try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        where old.lastPathComponent.hasPrefix("llama-") { try files.removeItem(at: old) }
        try files.moveItem(at: partial, to: folder)
        guard isInstalled else { throw AIError.badDownload }
    }

    func uninstall() { try? FileManager.default.removeItem(at: root) }
}

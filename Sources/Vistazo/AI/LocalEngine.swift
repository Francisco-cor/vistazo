import Foundation

/// A program or library that runs local models. It is not part of the app: it is downloaded with the
/// first model that needs it and deleted with the last one.
struct LocalEngine {
    var name, version: String
    var url: URL
    var sha256: String
    /// Room it needs on the disk while it is installed, with the archive.
    var bytes: Int64
    /// What is used of it, inside its folder.
    var file: String
    /// The only files that are unpacked; nil takes them all.
    var members: [String]?
    var root = URL.applicationSupportDirectory.appending(path: "Vistazo/Engines")
    var session = URLSession(configuration: .ephemeral)

    /// llama.cpp's server, for the GGUF models. To update it, run the `realModels` test again.
    static let llama = LocalEngine(
        name: "llama", version: "b12977",
        url: URL(string: "https://github.com/ggml-org/llama.cpp/releases/download/b12977/llama-b12977-bin-macos-arm64.tar.gz")!,
        sha256: "3eca6041c3a4e1a42c56136c34b88c55f5dc52028b8947f3e688548de1d7b1c9", bytes: 70_000_000, file: "llama-server")
    /// Microsoft's ONNX Runtime, for PP-OCRv6. From 1.29 on, its builds for macOS send usage data to
    /// Microsoft; this one cannot, and `vistazo-ocr` also blocks the network.
    static let onnx = LocalEngine(
        name: "onnxruntime", version: "1.28.3",
        url: URL(string: "https://github.com/microsoft/onnxruntime/releases/download/v1.28.3/onnxruntime-osx-arm64-1.28.3.tgz")!,
        sha256: "c436bd9f47dbce6f6311ccc21de97f829b3c862c09d24aa321958cb72f0a1d32", bytes: 100_000_000, file: "lib/libonnxruntime.1.28.3.dylib",
        members: ["*/lib/libonnxruntime.1.28.3.dylib", "*/LICENSE", "*/ThirdPartyNotices.txt"])

    static var isSupported: Bool {
        #if arch(arm64)
        true
        #else
        false
        #endif
    }
    var folder: URL { root.appending(path: "\(name)-\(version)") }
    var main: URL { folder.appending(path: file) }
    var isInstalled: Bool { FileManager.default.isExecutableFile(atPath: main.path) }

    func install() async throws {
        guard !isInstalled else { return }
        let (archive, response) = try await session.download(from: url)
        defer { try? FileManager.default.removeItem(at: archive) }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw AIError.http(status: status, message: name) }
        // Nothing from the archive is unpacked, let alone run, unless it is the exact file that was tested.
        guard try await LocalModels.sha256(archive) == sha256 else { throw AIError.badDownload }

        let files = FileManager.default
        let partial = root.appending(path: UUID().uuidString + ".partial")
        defer { try? files.removeItem(at: partial) }
        try files.createDirectory(at: partial, withIntermediateDirectories: true)
        let tar = Process()
        tar.executableURL = URL(filePath: "/usr/bin/tar")
        tar.arguments = ["-xzf", archive.path, "-C", partial.path, "--strip-components", "1"] + (members ?? [])
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            tar.terminationHandler = { $0.terminationStatus == 0 ? done.resume() : done.resume(throwing: AIError.notUnpacked) }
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
        where old.lastPathComponent.hasPrefix(name + "-") { try files.removeItem(at: old) }
        try files.moveItem(at: partial, to: folder)
        guard isInstalled else { throw AIError.notUnpacked }
    }

    func uninstall() {
        try? FileManager.default.removeItem(at: folder)
        // Fails if there is another engine, which is what it should do.
        rmdir(root.path)
    }
}

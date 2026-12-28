import CoreGraphics
import Foundation

/// What reads the text of a capture. All of them work on this Mac.
enum TextReader: String, CaseIterable, Codable, Identifiable {
    /// Part of macOS.
    case vision
    case paddle, miniCPM

    var id: String { rawValue }
    /// What has to be downloaded.
    var model: LocalModel? {
        switch self {
        case .vision: nil
        case .paddle: LocalModel.readers.first { $0.engine == .onnx }
        case .miniCPM: LocalModel.readers.first { $0.engine == .llama }
        }
    }
    var name: String { model?.name ?? "Apple Vision" }

    /// Until its model is on the Mac, macOS reads.
    @MainActor func ready(_ local: LocalModels) -> TextReader {
        model.map { local.installed.contains($0.id) } ?? true ? self : .vision
    }

    func read(_ image: CGImage, runner: LocalRunner = .init()) async throws -> String {
        guard let model else { return try await TextRecognition.read(image) }
        return try await runner.read(image, with: model)
    }
}

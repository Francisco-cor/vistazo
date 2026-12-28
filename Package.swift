// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Vistazo",
    defaultLocalization: "en",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(name: "Vistazo", dependencies: ["SwiftMath"]),
        // Draws formulas. A copy of github.com/mgriebling/SwiftMath 1.8.1 with one font.
        .target(name: "SwiftMath", exclude: ["LICENSE"]),
        // Reads text with PP-OCRv6, in a program of its own.
        .executableTarget(name: "vistazo-ocr", dependencies: ["PaddleOCR"]),
        .target(name: "PaddleOCR", dependencies: ["COnnx"]),
        .target(name: "COnnx", exclude: ["onnxruntime/LICENSE"]),
        .testTarget(name: "VistazoTests", dependencies: ["Vistazo", "PaddleOCR", "SwiftMath"]),
    ],
    swiftLanguageModes: [.v5]
)

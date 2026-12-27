// swift-tools-version: 6.2
// Helper that runs local MLX models. It is a package of its own because MLX needs xcodebuild
// (for the Metal shaders) and takes minutes to compile; the app does not depend on it.
import PackageDescription

let package = Package(
    name: "VistazoLocal",
    platforms: [.macOS(.v15)],
    products: [.executable(name: "vistazo-mlx", targets: ["vistazo-mlx"])],
    dependencies: [
        // After 3.33.0, which cannot read images with LFM3-VL.
        .package(url: "https://github.com/ml-explore/mlx-swift-lm", revision: "e1862000dc1abe22317b907bf56ca84e1d23ee01"),
        .package(url: "https://github.com/huggingface/swift-transformers", from: "1.3.0"),
    ],
    targets: [
        .executableTarget(name: "vistazo-mlx", dependencies: [
            .product(name: "MLXLLM", package: "mlx-swift-lm"),
            .product(name: "MLXVLM", package: "mlx-swift-lm"),
            .product(name: "MLXLMCommon", package: "mlx-swift-lm"),
            .product(name: "Tokenizers", package: "swift-transformers"),
        ]),
    ],
    swiftLanguageModes: [.v5]
)

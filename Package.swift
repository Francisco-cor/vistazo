// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Vistazo",
    defaultLocalization: "en",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(name: "Vistazo"),
        .testTarget(name: "VistazoTests", dependencies: ["Vistazo"]),
    ],
    swiftLanguageModes: [.v5]
)

// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MacPass",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "MacPass", targets: ["MacPass"]),
        .library(name: "PassCore", targets: ["PassCore"]),
    ],
    targets: [
        // UI-free logic: tool discovery, store scanning, decryption, parsing, diagnostics.
        .target(name: "PassCore"),
        .executableTarget(name: "MacPass", dependencies: ["PassCore"]),
        .testTarget(name: "PassCoreTests", dependencies: ["PassCore"]),
    ]
)

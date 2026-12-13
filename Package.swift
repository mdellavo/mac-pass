// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PassForMacOS",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "PassForMacOS", targets: ["PassForMacOS"]),
        .library(name: "PassCore", targets: ["PassCore"]),
    ],
    targets: [
        // UI-free logic: tool discovery, store scanning, decryption, parsing, diagnostics.
        .target(name: "PassCore"),
        .executableTarget(name: "PassForMacOS", dependencies: ["PassCore"]),
        .testTarget(name: "PassCoreTests", dependencies: ["PassCore"]),
    ]
)

// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "WaveKit",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "WaveCore", targets: ["WaveCore"]),
    ],
    targets: [
        .target(name: "WaveCore"),
        .testTarget(name: "WaveCoreTests", dependencies: ["WaveCore"]),
    ]
)

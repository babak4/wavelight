// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "WaveKit",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "WaveCore", targets: ["WaveCore"]),
        .library(name: "WaveAnalysis", targets: ["WaveAnalysis"]),
        .library(name: "WaveScene", targets: ["WaveScene"]),
        .library(name: "WavePlayers", targets: ["WavePlayers"]),
        .executable(name: "wave-preview", targets: ["wave-preview"]),
    ],
    targets: [
        .target(name: "WaveCore"),
        .testTarget(name: "WaveCoreTests", dependencies: ["WaveCore"]),
        .target(name: "WaveAnalysis", dependencies: ["WaveCore"]),
        .testTarget(name: "WaveAnalysisTests", dependencies: ["WaveAnalysis", "WaveTestSupport"],
                    resources: [.copy("Fixtures")]),
        // The shaders are copied as text, not compiled: they are compiled at launch.
        .target(name: "WaveScene", dependencies: ["WaveCore"], resources: [.copy("Shaders"), .copy("Fonts")]),
        .testTarget(name: "WaveSceneTests", dependencies: ["WaveScene", "WaveCore"]),
        .target(name: "WavePlayers", dependencies: ["WaveAnalysis", "WaveCore", "WaveScene"]),
        .testTarget(name: "WavePlayersTests", dependencies: [
            "WavePlayers", "WaveAnalysis", "WaveCore", "WaveScene", "WaveTestSupport",
        ]),
        .executableTarget(name: "wave-preview", dependencies: ["WaveAnalysis", "WaveCore", "WavePlayers"]),
        .target(name: "WaveTestSupport", dependencies: ["WaveCore"]),
        .testTarget(name: "WaveTestSupportTests", dependencies: ["WaveTestSupport"]),
    ]
)

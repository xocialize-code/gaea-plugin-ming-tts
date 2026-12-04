// swift-tools-version: 6.2
import PackageDescription

// gaea-plugin-ming-tts: Ant Group's Ming TTS family (inclusionAI's weights: Ming-3.0-tts-0.5B under MIT, Ming-omni-tts-0.5B
// and Ming-omni-tts-16.8B-A3B under Apache-2.0; the MLX port, mlx-ming-tts-swift, is MIT) as a Gaea plugin on MES Audio
// 0.1. One worker executable built on GaeaPluginKit, packaged as a signed .gaeaplugin by scripts/build-plugin.sh.
//
// ming-tts-inproc is not part of the plugin: it runs the same packages in-process through MLXServeEngine, with the same
// dependency resolution, requests and seeding, as the reference a run through Gaea is compared against.
//
// GAEA_PLUGIN_KIT_PATH points the kit at a local checkout while you work on both.
let kitPath = Context.environment["GAEA_PLUGIN_KIT_PATH"]

let package = Package(
    name: "gaea-plugin-ming-tts",
    platforms: [.macOS(.v26)], // mlx-engine-swift's MLXToolKit requires macOS 26
    dependencies: [
        kitPath.map { .package(path: $0) }
            ?? .package(url: "https://github.com/xocialize-code/gaea-plugin-kit.git", from: "0.16.0"),
        // v0.2.0 (1f74967): Ming3Package, MingOmniPackage and MingOmniLargePackage (AB-A-0356).
        .package(url: "https://github.com/xocialize/mlx-ming-tts-swift.git", exact: "0.2.0"),
        // The engine release the package was validated on (contract 1.68.0), kept within 0.84: 0.85.0 adds the fleet
        // GPU-lock announcements no plugin worker has shipped with, and Gaea 1.13.0 itself is on 0.83.0.
        .package(url: "https://github.com/xocialize/mlx-engine-swift.git", .upToNextMinor(from: "0.84.0")),
        // The fleet's mlx-swift fork (AB-D-0264): a root line naming ml-explore's URL would win and drop its patch.
        // mlx-audio-dsp still names ml-explore's URL; this line keeps the fork.
        .package(url: "https://github.com/xocialize/mlx-swift", from: "0.33.1"),
    ],
    targets: [
        .target(
            name: "MingTTSPlugin",
            dependencies: [
                .product(name: "GaeaPluginKit", package: "gaea-plugin-kit"),
                .product(name: "MLXMingTTS", package: "mlx-ming-tts-swift"),
                .product(name: "MLXToolKit", package: "mlx-engine-swift"),
                .product(name: "MLX", package: "mlx-swift"),
            ]
        ),
        .executableTarget(
            name: "gaea-ming-tts-worker",
            dependencies: [
                "MingTTSPlugin",
                .product(name: "GaeaPluginKit", package: "gaea-plugin-kit"),
            ]
        ),
        .executableTarget(
            name: "ming-tts-inproc",
            dependencies: [
                "MingTTSPlugin",
                .product(name: "GaeaProtocol", package: "gaea-plugin-kit"),
                .product(name: "MLXMingTTS", package: "mlx-ming-tts-swift"),
                .product(name: "MLXToolKit", package: "mlx-engine-swift"),
                .product(name: "MLXServeCore", package: "mlx-engine-swift"),
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(name: "MingTTSPluginTests", dependencies: [
            "MingTTSPlugin",
            .product(name: "MLXMingTTS", package: "mlx-ming-tts-swift"),
        ]),
    ]
)

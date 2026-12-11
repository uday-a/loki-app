// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "Loki",
    platforms: [
        .macOS(.v14)
    ],
    dependencies: [
        // Parakeet speech recognition (CoreML, on-device).
        // traits: [] = speech recognition only (no text-to-speech, speaker labels or number formatting engine).
        .package(url: "https://github.com/FluidInference/FluidAudio.git", from: "0.18.4", traits: []),
        // App updates outside the App Store (signed appcast, asks before checking).
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.6.0"),
        .package(url: "https://github.com/getsentry/sentry-cocoa", from: "9.37.0"),
        // Gemma on the GPU (MLX), in the LokiModel process. traits: [] leaves out the FoundationModels adapter.
        .package(url: "https://github.com/ml-explore/mlx-swift-lm", .upToNextMinor(from: "3.32.3"), traits: []),
        // Model downloads into the Hugging Face cache, and the model's tokenizer.
        .package(url: "https://github.com/huggingface/swift-huggingface", from: "0.13.0"),
        .package(url: "https://github.com/huggingface/swift-transformers", from: "1.4.0"),
    ],
    targets: [
        .executableTarget(
            name: "Loki",
            dependencies: ["LokiFanKit", "LokiGrammar", .product(name: "FluidAudio", package: "FluidAudio"),
                           .product(name: "Sparkle", package: "Sparkle"), "LokiModelKit",
                           .product(name: "Sentry", package: "sentry-cocoa"),
                           .product(name: "HuggingFace", package: "swift-huggingface")],
            resources: [.copy("Resources/GoogleG.png")],
            swiftSettings: [
                .enableUpcomingFeature("ApproachableConcurrency"),
            ],
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-platform_version", "-Xlinker", "macos", "-Xlinker", "14.0", "-Xlinker", "26.2"]),
                // Sparkle.framework ships in Loki.app/Contents/Frameworks.
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
            ]
        ),
        .target(name: "LokiFanKit"),
        // Loki ↔ model process protocol, and Loki's side of it.
        .target(name: "LokiModelKit"),
        // The model process (Contents/MacOS/LokiModel): Loki starts it when Gemma is
        // needed and ends it when idle, so the model's memory all goes back to macOS.
        .executableTarget(
            name: "LokiModel",
            dependencies: ["LokiModelKit",
                           .product(name: "MLXLLM", package: "mlx-swift-lm"),
                           .product(name: "MLXLMCommon", package: "mlx-swift-lm"),
                           .product(name: "MLXHuggingFace", package: "mlx-swift-lm"),
                           .product(name: "Tokenizers", package: "swift-transformers")],
            linkerSettings: [
                // libswiftCompatibilitySpan.dylib (macOS 14 and 15) ships in Loki.app/Contents/Frameworks.
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
            ]
        ),
        // Native English grammar rules (LanguageTool's rule files as data + idiom rules).
        .target(name: "LokiGrammar", swiftSettings: [.enableUpcomingFeature("ApproachableConcurrency")]),
        // Build-time tool: LanguageTool / idiom rule sources → the compiled files Loki ships.
        .executableTarget(name: "GrammarDataBuilder", dependencies: ["LokiGrammar"]),
        .executableTarget(name: "LokiFanHelper", dependencies: ["LokiFanKit"]),
        .testTarget(name: "LokiFanHelperTests", dependencies: ["LokiFanHelper"]),
        .testTarget(
            name: "LokiTests",
            dependencies: ["Loki", "LokiFanKit", "LokiGrammar", "LokiModelKit"]
        ),
    ]
)

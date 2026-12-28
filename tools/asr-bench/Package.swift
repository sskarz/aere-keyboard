// swift-tools-version: 6.0
import PackageDescription

// Runs one speech engine over a manifest of 16 kHz WAV files and writes hypotheses and timings as JSONL.
// FluidAudio is pinned to the same version the Aere app uses (Aere.xcodeproj). Scoring is in score.py.
let package = Package(
    name: "asr-bench",
    platforms: [.macOS("26.0")],
    dependencies: [
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.15.5"),
    ],
    targets: [
        .executableTarget(
            name: "asr-bench",
            dependencies: [.product(name: "FluidAudio", package: "FluidAudio")],
            path: "Sources/asr-bench",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)

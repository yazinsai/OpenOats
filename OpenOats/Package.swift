// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "OpenOats",
    platforms: [.macOS("14.2")],
    products: [
        .library(name: "OatsCore", targets: ["OatsCore"]),
        .library(name: "OatsOnDevice", targets: ["OatsOnDevice"]),
        .library(name: "OatsCapture", targets: ["OatsCapture"]),
        .executable(name: "oats", targets: ["oats"]),
        .executable(name: "OpenOats", targets: ["OpenOats"]),
    ],
    dependencies: [
        // FluidAudio breaks source in patch releases; pin exactly. No traits: ASR only, without TTS, diarizer or text normalizer.
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.8", traits: []),
        .package(url: "https://github.com/argmaxinc/WhisperKit.git", .upToNextMinor(from: "0.17.0")),
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.7.0"),
    ],
    targets: [
        .target(name: "OatsCore"),
        .target(
            name: "OatsOnDevice",
            dependencies: [
                "OatsCore",
                .product(name: "FluidAudio", package: "FluidAudio"),
                .product(name: "WhisperKit", package: "WhisperKit"),
            ]
        ),
        .target(name: "OatsObjC"),
        .target(name: "OatsCapture", dependencies: ["OatsCore", "OatsObjC"]),
        .executableTarget(name: "oats", dependencies: ["OatsCore", "OatsOnDevice", "OatsCapture"]),
        .executableTarget(
            name: "OpenOats",
            dependencies: ["OatsCore", "OatsCapture", .product(name: "Sparkle", package: "Sparkle")],
            exclude: ["Info.plist", "OpenOats.entitlements", "Assets"]
        ),
        .testTarget(name: "OatsCoreTests", dependencies: ["OatsCore"]),
        .testTarget(name: "OatsCaptureTests", dependencies: ["OatsCapture", "OatsObjC"]),
        .testTarget(name: "OnDeviceGoldenTests", dependencies: ["OatsCore", "OatsOnDevice"]),
    ]
)

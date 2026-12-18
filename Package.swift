// swift-tools-version: 6.0
// SpectraEQ — system-wide parametric equalizer for macOS
import PackageDescription

let package = Package(
    name: "SpectraEQ",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "SpectraEQCore", targets: ["SpectraEQCore"]),
        .library(name: "SpectraEQAudio", targets: ["SpectraEQAudio"]),
        .executable(name: "SpectraEQ", targets: ["SpectraEQ"]),
        .executable(name: "spectraeq-verify", targets: ["SpectraEQVerify"]),
    ],
    targets: [
        // Pure DSP, profile and presentation model. No Core Audio, no UI — fully unit tested.
        .target(name: "SpectraEQAtomics"),
        .target(
            name: "SpectraEQCore",
            dependencies: ["SpectraEQAtomics"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // Core Audio HAL access shared by the app and the verification tool.
        .target(
            name: "SpectraEQAudio",
            dependencies: ["SpectraEQCore"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
            ]
        ),
        .executableTarget(
            name: "SpectraEQ",
            dependencies: ["SpectraEQCore", "SpectraEQAudio"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("Accelerate"),
                .linkedFramework("AppKit"),
            ]
        ),
        .executableTarget(
            name: "SpectraEQVerify",
            dependencies: ["SpectraEQCore", "SpectraEQAudio"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("Accelerate"),
            ]
        ),
        .testTarget(
            name: "SpectraEQCoreTests",
            dependencies: ["SpectraEQCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)

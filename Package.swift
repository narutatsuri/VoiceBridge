// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "VoiceBridge",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.3", traits: [])
    ],
    targets: [
        .executableTarget(name: "VoiceBridge", dependencies: ["FluidAudio"], path: "Sources/VoiceBridge")
    ],
    swiftLanguageModes: [.v5]
)

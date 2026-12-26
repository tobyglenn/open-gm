// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "OpenGMVoice",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "OpenGMVoiceCore", targets: ["OpenGMVoiceCore"])
    ],
    targets: [
        .target(
            name: "OpenGMVoiceCore",
            path: "Sources/OpenGMVoiceCore"
        ),
        .testTarget(
            name: "OpenGMVoiceCoreTests",
            dependencies: ["OpenGMVoiceCore"],
            path: "Tests/OpenGMVoiceCoreTests"
        )
    ]
)

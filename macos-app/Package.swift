// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "OpenGMApp",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(path: "../mobile-ios")
    ],
    targets: [
        .executableTarget(
            name: "OpenGMApp",
            dependencies: [
                .product(name: "OpenGMVoiceCore", package: "mobile-ios")
            ],
            path: "Sources/OpenGMApp"
        ),
        .testTarget(name: "OpenGMAppTests", dependencies: ["OpenGMApp"], path: "Tests/OpenGMAppTests")
    ]
)

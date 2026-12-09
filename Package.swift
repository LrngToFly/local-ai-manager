// swift-tools-version:5.10
// Build the app with scripts/build-app.sh, or open this folder in Xcode.
import PackageDescription

let package = Package(
    name: "LocalAIManager",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "LocalAIManager",
            path: "Sources/LocalAIManager"
        ),
        // `swift test` (with Xcode's toolchain). The tests use their own temporary folder, never the real files.
        .testTarget(
            name: "LocalAIManagerTests",
            dependencies: ["LocalAIManager"],
            path: "Tests/LocalAIManagerTests"
        )
    ]
)

// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "ShuttlePackages",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "ShuttleCore", targets: ["ShuttleCore"]),
        .library(name: "ClaudeEngine", targets: ["ClaudeEngine"]),
    ],
    targets: [
        .target(name: "ShuttleCore"),
        .target(name: "ClaudeEngine", dependencies: ["ShuttleCore"]),
        .testTarget(name: "ShuttleCoreTests", dependencies: ["ShuttleCore"]),
        .testTarget(
            name: "ClaudeEngineTests",
            dependencies: ["ClaudeEngine", "ShuttleCore"],
            resources: [.copy("Fixtures")]
        ),
    ],
    swiftLanguageModes: [.v6]
)

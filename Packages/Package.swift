// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "ShuttlePackages",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "ShuttleCore", targets: ["ShuttleCore"]),
        .library(name: "ClaudeEngine", targets: ["ClaudeEngine"]),
        .library(name: "CodexEngine", targets: ["CodexEngine"]),
        .library(name: "ShuttleUI", targets: ["ShuttleUI"]),
    ],
    targets: [
        .target(name: "ShuttleCore"),
        .target(name: "ClaudeEngine", dependencies: ["ShuttleCore"]),
        .target(name: "CodexEngine", dependencies: ["ShuttleCore"]),
        .target(
            name: "ShuttleUI",
            dependencies: ["ShuttleCore"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        .testTarget(name: "ShuttleCoreTests", dependencies: ["ShuttleCore"]),
        .testTarget(
            name: "ClaudeEngineTests",
            dependencies: ["ClaudeEngine", "ShuttleCore"],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(
            name: "CodexEngineTests",
            dependencies: ["CodexEngine", "ShuttleCore"],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(name: "MacAppsTests", dependencies: ["ClaudeEngine", "CodexEngine", "ShuttleCore"]),
        .testTarget(name: "ShuttleUITests", dependencies: ["ShuttleUI", "ShuttleCore", "ClaudeEngine"]),
    ],
    swiftLanguageModes: [.v6]
)

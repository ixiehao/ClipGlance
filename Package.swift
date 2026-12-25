// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "NextFramePlayer",
    defaultLocalization: "en",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "NextFramePlayerKit", targets: ["NextFramePlayerKit"]),
        .library(name: "VideoLocatorBridge", targets: ["VideoLocatorBridge"]),
        .executable(name: "NextFramePlayer", targets: ["NextFramePlayerApp"])
    ],
    targets: [
        .target(name: "NextFrameMediaPlayback", path: "Vendor/MediaPlayback/Sources"),
        .target(name: "NextFramePlayerKit", dependencies: ["NextFrameMediaPlayback"],
                resources: [.copy("Resources/Tabler"), .process("Resources/en.lproj"), .process("Resources/zh-Hans.lproj")]),
        .target(name: "VideoLocatorBridge", dependencies: ["NextFramePlayerKit"], linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(name: "NextFramePlayerApp", dependencies: ["NextFramePlayerKit", "VideoLocatorBridge"]),
        .testTarget(name: "NextFramePlayerKitTests", dependencies: ["NextFramePlayerKit", "NextFrameMediaPlayback"]),
        .testTarget(name: "VideoLocatorBridgeTests", dependencies: ["VideoLocatorBridge"]),
        .testTarget(name: "NextFramePlayerAppTests", dependencies: ["NextFramePlayerApp", "NextFramePlayerKit"])
    ]
)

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
        // Kit uses its own timeline-wheel routing. Exclude the vendor View
        // extension from the runtime dependency so hosts can keep their own
        // MediaPlayback.playbackWheelSeek without an ambiguous overload.
        .target(name: "NextFrameMediaPlayback", path: "Vendor/MediaPlayback/Sources", exclude: ["PlaybackWheel.swift"]),
        .target(name: "NextFrameMediaPlaybackWheelTestSupport", path: "Vendor/MediaPlayback/Sources",
                exclude: ["PlaybackSeek.swift", "PlaybackTime.swift"]),
        // The compatibility engine is loaded only from a separately verified runtime.
        .target(name: "NextFramePlayerCompatibilityCore", publicHeadersPath: "include",
                linkerSettings: [.linkedFramework("Security"), .linkedFramework("CoreFoundation")]),
        .target(name: "NextFramePlayerKit", dependencies: ["NextFrameMediaPlayback", "NextFramePlayerCompatibilityCore"],
                resources: [.copy("Resources/Tabler"), .process("Resources/en.lproj"), .process("Resources/zh-Hans.lproj"), .process("Resources/zh-Hant.lproj"), .process("Resources/ja.lproj")]),
        .target(name: "VideoLocatorBridge", dependencies: ["NextFramePlayerKit"], linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(name: "NextFramePlayerApp", dependencies: ["NextFramePlayerKit", "VideoLocatorBridge"]),
        .testTarget(name: "NextFramePlayerKitTests", dependencies: ["NextFramePlayerKit", "NextFrameMediaPlaybackWheelTestSupport"]),
        .testTarget(name: "VideoLocatorBridgeTests", dependencies: ["VideoLocatorBridge"]),
        .testTarget(name: "NextFramePlayerAppTests", dependencies: ["NextFramePlayerApp", "NextFramePlayerKit"])
    ]
)

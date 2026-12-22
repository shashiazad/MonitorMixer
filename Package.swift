// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MonitorMixer",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "MonitorMixer", targets: ["MonitorMixer"]),
        .executable(name: "MonitorMixerControls", targets: ["MonitorMixerControls"])
    ],
    targets: [
        .target(name: "MonitorMixerCore"),
        .target(name: "PrivateDDC", linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("CoreFoundation")]),
        .target(name: "PrivateOSD", linkerSettings: [.linkedFramework("Foundation"), .linkedFramework("AppKit")]),
        .executableTarget(name: "MonitorMixer", dependencies: ["MonitorMixerCore", "PrivateDDC", "PrivateOSD"],
                          linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("ApplicationServices"),
                                           .linkedFramework("CoreAudio")]),
        .executableTarget(name: "MonitorMixerControls",
                          linkerSettings: [.linkedFramework("AppIntents"), .linkedFramework("SwiftUI"),
                                           .linkedFramework("WidgetKit")]),
        .testTarget(name: "MonitorMixerCoreTests", dependencies: ["MonitorMixerCore"]),
        .testTarget(name: "MonitorMixerTests", dependencies: ["MonitorMixer"])
    ]
)

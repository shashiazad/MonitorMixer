// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MonitorMixer",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "MonitorMixer", targets: ["MonitorMixer"])],
    targets: [
        .target(name: "MonitorMixerCore"),
        .target(name: "PrivateDDC", linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("CoreFoundation")]),
        .target(name: "PrivateOSD", linkerSettings: [.linkedFramework("Foundation"), .linkedFramework("AppKit")]),
        .executableTarget(name: "MonitorMixer", dependencies: ["MonitorMixerCore", "PrivateDDC", "PrivateOSD"],
                          linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("ApplicationServices"),
                                           .linkedFramework("CoreAudio")]),
        .testTarget(name: "MonitorMixerCoreTests", dependencies: ["MonitorMixerCore"])
    ]
)

// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MenuMonitor",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "MenuMonitor", targets: ["MenuMonitor"])
    ],
    targets: [
        .executableTarget(
            name: "MenuMonitor",
            path: "Sources/MenuMonitor",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("IOKit"),
                .linkedFramework("Metal")
            ]
        ),
        .testTarget(name: "MenuMonitorTests", dependencies: ["MenuMonitor"])
    ]
)

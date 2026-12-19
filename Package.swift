// swift-tools-version:5.9
// Mecres Resource Monitor for Mac. Copyright (C) 2026 Mecres LLC. GNU AGPL 3.0.
import PackageDescription

let strict: [SwiftSetting] = [.enableExperimentalFeature("StrictConcurrency")]

let package = Package(
    name: "MecresResourceMonitor",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "ResourceMonitor", targets: ["ResourceMonitor"]),
    ],
    targets: [
        // All the logic, with no AppKit, so it is unit tested on its own.
        .target(name: "MonitorCore", swiftSettings: strict),
        .executableTarget(
            name: "ResourceMonitor",
            dependencies: ["MonitorCore"],
            swiftSettings: strict,
            linkerSettings: [.linkedFramework("Carbon"), .linkedFramework("UserNotifications"), .linkedFramework("ServiceManagement")]
        ),
        .testTarget(name: "MonitorCoreTests", dependencies: ["MonitorCore"]),
    ]
)

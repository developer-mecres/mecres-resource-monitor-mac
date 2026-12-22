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
    dependencies: [
        // Automatic updates from GitHub Releases (EdDSA-signed appcast).
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.9.6"),
    ],
    targets: [
        // All the logic, with no AppKit, so it is unit tested on its own.
        .target(name: "MonitorCore", swiftSettings: strict),
        .executableTarget(
            name: "ResourceMonitor",
            dependencies: ["MonitorCore", .product(name: "Sparkle", package: "Sparkle")],
            swiftSettings: strict,
            linkerSettings: [.linkedFramework("Carbon"), .linkedFramework("UserNotifications"), .linkedFramework("ServiceManagement"),
                             .linkedFramework("IOKit")]
        ),
        .testTarget(name: "MonitorCoreTests", dependencies: ["MonitorCore"], exclude: ["fixtures"]),
    ]
)

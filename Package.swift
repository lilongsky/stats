// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "StatNext",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Stat", targets: ["StatApp"]),
        .executable(name: "statctl", targets: ["statctl"]),
        .executable(name: "StatFanHelper", targets: ["StatFanHelper"]),
        .library(name: "StatCore", targets: ["StatCore"]),
        .library(name: "StatProbes", targets: ["StatProbes"]),
        .library(name: "StatAPI", targets: ["StatAPI"]),
        .library(name: "StatFanControl", targets: ["StatFanControl"]),
        .library(name: "StatUI", targets: ["StatUI"]),
    ],
    targets: [
        .target(
            name: "CTelemetryBridge",
            path: "Sources/CTelemetryBridge",
            publicHeadersPath: "include",
            cSettings: [
                .unsafeFlags(["-fobjc-arc"]),
            ],
            linkerSettings: [
                .linkedLibrary("IOReport"),
                .linkedFramework("IOKit"),
                .linkedFramework("CoreFoundation"),
                .linkedFramework("Foundation"),
            ]
        ),
        .target(
            name: "StatCore",
            dependencies: ["CTelemetryBridge"],
            path: "Sources/StatCore",
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedFramework("Foundation"),
                .linkedFramework("UserNotifications"),
            ]
        ),
        .target(
            name: "StatProbes",
            dependencies: ["StatCore", "CTelemetryBridge"],
            path: "Sources/StatProbes",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("SystemConfiguration"),
                .linkedFramework("DiskArbitration"),
                .linkedFramework("CoreWLAN"),
                .linkedFramework("CoreLocation"),
                .linkedFramework("IOBluetooth"),
                .linkedFramework("Foundation"),
            ]
        ),
        .target(
            name: "StatAPI",
            dependencies: ["StatCore"],
            path: "Sources/StatAPI",
            linkerSettings: [
                .linkedFramework("Network"),
                .linkedFramework("Foundation"),
            ]
        ),
        .target(
            name: "StatFanControl",
            dependencies: ["StatCore", "CTelemetryBridge"],
            path: "Sources/StatFanControl",
            linkerSettings: [
                .linkedFramework("ServiceManagement"),
                .linkedFramework("AppKit"),
                .linkedFramework("Foundation"),
            ]
        ),
        .executableTarget(
            name: "StatFanHelper",
            dependencies: ["CTelemetryBridge"],
            path: "Sources/StatFanHelper",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("Foundation"),
            ]
        ),
        .target(
            name: "StatUI",
            dependencies: ["StatCore", "StatProbes", "StatAPI", "StatFanControl"],
            path: "Sources/StatUI",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreText"),
                .linkedFramework("QuartzCore"),
            ]
        ),
        .executableTarget(
            name: "StatApp",
            dependencies: ["StatCore", "StatProbes", "StatAPI", "StatFanControl", "StatUI"],
            path: "Sources/StatApp",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Foundation"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("UserNotifications"),
            ]
        ),
        .executableTarget(
            name: "statctl",
            dependencies: [],
            path: "Sources/statctl",
            linkerSettings: [
                .linkedFramework("Foundation"),
            ]
        ),
        .testTarget(
            name: "StatTests",
            dependencies: ["StatCore", "StatProbes", "StatAPI", "StatFanControl", "StatUI"],
            path: "Tests/StatTests"
        ),
    ],
    swiftLanguageModes: [.v5]
)

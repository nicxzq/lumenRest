// swift-tools-version: 5.7
import PackageDescription

let package = Package(
    name: "LumenRest",
    platforms: [
        .macOS(.v12)
    ],
    products: [
        .library(name: "LumenCore", targets: ["LumenCore"]),
        .library(name: "LumenDisplay", type: .static, targets: ["LumenDisplay"]),
        .library(name: "LumenSensors", type: .static, targets: ["LumenSensors"]),
        .executable(name: "LumenApp", targets: ["LumenApp"]),
        .executable(name: "CoreChecks", targets: ["CoreChecks"]),
        .executable(name: "LumenSpike", targets: ["LumenSpike"])
    ],
    targets: [
        .target(
            name: "LumenCore",
            dependencies: []
        ),
        .target(
            name: "LumenDisplay",
            dependencies: ["LumenCore"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("Carbon")
            ]
        ),
        .target(
            name: "LumenSensors",
            dependencies: ["LumenCore"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("CoreMediaIO")
            ]
        ),
        .executableTarget(
            name: "LumenApp",
            dependencies: ["LumenCore", "LumenDisplay", "LumenSensors", "LumenInstanceLock"],
            exclude: ["SingleInstanceGuard.swift"],
            linkerSettings: [
                .linkedFramework("AppKit"), .linkedFramework("QuartzCore"), .linkedFramework("ImageIO")
            ]
        ),
        .target(
            name: "LumenInstanceLock",
            path: "Sources/LumenApp",
            sources: ["SingleInstanceGuard.swift"],
            linkerSettings: [.linkedFramework("AppKit")]
        ),
        .executableTarget(
            name: "CoreChecks",
            dependencies: ["LumenCore", "LumenDisplay", "LumenInstanceLock"]
        ),
        .executableTarget(
            name: "LumenSpike",
            dependencies: ["LumenCore"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("CoreMediaIO"),
                .linkedFramework("QuartzCore")
            ]
        )
    ]
)

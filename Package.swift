// swift-tools-version: 5.7
import PackageDescription

let package = Package(
    name: "LumenRest",
    platforms: [
        .macOS(.v12)
    ],
    products: [
        .library(name: "LumenCore", targets: ["LumenCore"]),
        .library(name: "LumenDisplay", targets: ["LumenDisplay"]),
        .library(name: "LumenSensors", targets: ["LumenSensors"]),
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
            dependencies: ["LumenCore"]
        ),
        .target(
            name: "LumenSensors",
            dependencies: ["LumenCore"]
        ),
        .executableTarget(
            name: "LumenApp",
            dependencies: ["LumenCore", "LumenDisplay", "LumenSensors"]
        ),
        .executableTarget(
            name: "CoreChecks",
            dependencies: ["LumenCore"]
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

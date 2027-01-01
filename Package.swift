// swift-tools-version: 5.7
import PackageDescription

#if os(Windows)
let package = Package(
    name: "LumenRest",
    products: [
        .library(name: "LumenCore", targets: ["LumenCore"]),
        .executable(name: "CoreChecks", targets: ["CoreChecks"]),
        .executable(name: "LumenWindows", targets: ["LumenWindows"])
    ],
    targets: [
        .target(name: "LumenCore"),
        .executableTarget(name: "CoreChecks", dependencies: ["LumenCore"]),
        .target(name: "LumenWindowsAudio", linkerSettings: [.linkedLibrary("ole32"), .linkedLibrary("advapi32")]),
        .target(name: "LumenWindowsLocation", linkerSettings: [.linkedLibrary("runtimeobject"), .linkedLibrary("winhttp")]),
        .target(name: "LumenWindowsSystem", linkerSettings: [.linkedLibrary("user32"), .linkedLibrary("kernel32"), .linkedLibrary("dwmapi")]),
        .target(name: "LumenWindowsImages", linkerSettings: [
            .linkedLibrary("ole32"), .linkedLibrary("windowscodecs"), .linkedLibrary("gdi32"),
            .linkedLibrary("user32")
        ]),
        .executableTarget(
            name: "LumenWindows",
            dependencies: ["LumenCore", "LumenWindowsAudio", "LumenWindowsLocation", "LumenWindowsImages", "LumenWindowsSystem"],
            exclude: ["README.md"],
            linkerSettings: [
                .linkedLibrary("user32"), .linkedLibrary("gdi32"),
                .linkedLibrary("shell32"), .linkedLibrary("advapi32"),
                .linkedLibrary("comdlg32"),
                .unsafeFlags(["-Xlinker", "/SUBSYSTEM:WINDOWS", "-Xlinker", "/ENTRY:mainCRTStartup"])
            ]
        )
    ],
    cxxLanguageStandard: .cxx17
)
#else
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
                .linkedFramework("AppKit"), .linkedFramework("QuartzCore"), .linkedFramework("ImageIO"),
                .linkedFramework("LocalAuthentication")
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
#endif

import AppKit

let smoke = CommandLine.arguments.contains("--ui-smoke")
let dryDisplay = ProcessInfo.processInfo.environment["LUMEN_DRY_DISPLAY"] == "1"
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let coordinator = AppCoordinator(smoke: smoke, dryDisplay: dryDisplay)
app.delegate = coordinator
app.run()

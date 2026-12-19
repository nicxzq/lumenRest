import AppKit
#if canImport(LumenInstanceLock)
import LumenInstanceLock
#endif

let smoke = CommandLine.arguments.contains("--ui-smoke")
let dryDisplay = ProcessInfo.processInfo.environment["LUMEN_DRY_DISPLAY"] == "1"
if !smoke {
    let directory = Persistence.defaultSupportDirectory
    do {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    } catch {
        NSLog("LumenRest: cannot create support directory: %@", error.localizedDescription)
    }
    guard SingleInstanceGuard.shared.acquireOrNotifyPrimary(lockDirectory: directory) else {
        exit(EXIT_SUCCESS)
    }
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let coordinator = AppCoordinator(smoke: smoke, dryDisplay: dryDisplay)
app.delegate = coordinator
app.run()

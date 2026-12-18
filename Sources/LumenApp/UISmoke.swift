import AppKit
import Darwin
import LumenCore

final class UISmoke {
    private unowned let app: AppCoordinator
    private var samples: [Double] = []
    private var failures: [String] = []

    init(app: AppCoordinator) { self.app = app }

    func start() {
        let screens = NSScreen.screens.count
        print("[ui-smoke] dry display, screens=\(screens)")
        guard screens > 0 else { fail("No WindowServer screens"); finish(); return }
        later(0.5) { self.openConsole() }
    }

    private func openConsole() {
        measure("resident")
        app.smokePopover()
        later(0.35) {
            self.expect(self.app.smokeStatus.popover, "Popover did not open")
            self.measure("popover")
            self.app.smokeOpenPreferences()
            self.later(0.35) { self.checkPreferences() }
        }
    }

    private func checkPreferences() {
        expect(!app.smokeStatus.popover, "Popover remained open behind Preferences")
        expect(app.preferencesCount == 1, "Preferences window count did not reach 1")
        guard let preferences = app.smokePreferences else { finish(); return }
        weak var releasedController = preferences
        weak var releasedWindow = preferences.window
        expect(preferences.window?.isKeyWindow == true, "Preferences did not acquire keyboard focus")
        app.smokeAdvance(1)
        let remaining = app.smokeFocusSeconds
        let counts = app.sensorWhitelistCounts
        for index in 0..<4 {
            preferences.selectTab(at: index)
            expect(preferences.selectedTabIndex == index, "Preferences tab \(index) did not select")
            if index == 0 { preferences.submitIdleAndPreBreak(t1Minutes: 4, preBreakSeconds: 7) }
            if index == 2 {
                preferences.submitBundleID("com.lumenrest.ui-smoke.fullscreen")
                preferences.submitBundleID("com.lumenrest.ui-smoke.color", color: true)
            }
        }
        expect(app.sensorWhitelistCounts.fullscreen == counts.fullscreen + 1 &&
               app.sensorWhitelistCounts.color == counts.color + 1, "Preferences did not hot-update sensor whitelists")
        expect(app.engineSettings.idle.shortIdleThresholdSeconds == 240 &&
               app.engineSettings.preBreak == 7, "Preferences did not hot-update engine timing")
        expect(app.smokeFocusSeconds == remaining && remaining < 6, "Editing Preferences reset the focus timer")
        preferences.submitLaunchAtLogin(true)
        expect(preferences.launchAtLogin, "Dry-run login startup did not enable")
        preferences.submitResetDefaults()
        expect(preferences.launchAtLogin, "Resetting defaults cleared launchAtLogin")
        expect(app.sensorWhitelistCounts == counts, "Resetting defaults did not clear custom whitelists")
        expect(app.engineSettings.idle.shortIdleThresholdSeconds == 180 &&
               app.engineSettings.preBreak == 10, "Resetting defaults did not restore engine timing")
        preferences.submitLaunchAtLogin(false)
        expect(!preferences.launchAtLogin, "Dry-run login startup did not disable")
        app.smokeRestoreTiming()
        measure("preferences")
        preferences.close()
        expect(app.preferencesCount == 0, "Preferences window count did not return to 0")
        later(0.35) {
            self.expect(releasedController == nil && releasedWindow == nil, "Preferences window or controller remained retained")
            self.measure("preferences released")
            self.app.smokeAdvance(2)
            self.later(0.35) { self.checkBlink() }
        }
    }

    private func checkBlink() {
        expect(app.smokeStatus.blink, "Blink prompt did not open")
        measure("blink")
        app.smokeAdvance(2)
        later(0.35) {
            self.expect(self.app.smokeStatus.blinkWindows == 0, "Blink window remained after fade")
            self.measure("blink released")
            self.app.smokeAdvance(2)
            self.later(0.35) { self.checkPreview() }
        }
    }

    private func checkPreview() {
        expect(app.smokeStatus.capsule, "Pre-break capsule did not open")
        measure("pre-break")
        app.smokeAdvance(10)
        later(0.6) { self.checkFullOverlay() }
    }

    private func checkFullOverlay() {
        let state = app.smokeStatus
        expect(!state.capsule, "Pre-break capsule remained during rest")
        expect(state.visibleOverlays == NSScreen.screens.count, "Full overlay missing on one or more screens")
        expect(state.key, "Primary overlay did not acquire nonactivating keyboard focus")
        measure("full overlay")
        app.smokeFinish()
        later(0.6) {
            self.expect(self.app.smokeStatus.completed == 1, "Early finish did not record a completed rest")
            self.expect(self.app.smokeStatus.overlays == 0, "Full overlay windows remained after fade")
            self.measure("full overlay released")
            self.app.smokeSetEnforced()
            self.app.smokeAdvance(6)
            self.app.smokeAdvance(10)
            self.later(0.5) { self.checkLongOverlay() }
        }
    }

    private func checkLongOverlay() {
        expect(app.smokeStatus.visibleOverlays == NSScreen.screens.count, "Enforced long overlay did not open")
        measure("enforced long overlay")
        app.smokeReset()
        expect(app.smokeStatus.overlays == 0, "Emergency reset left overlay windows")
        app.smokeSetCornerHUD()
        let fullscreen = SensorSnapshot(isFullscreenApp: true, isFrontmostExcluded: true)
        app.smokeAdvance(0, snapshot: fullscreen)
        app.smokeAdvance(6, snapshot: fullscreen)
        app.smokeAdvance(10, snapshot: fullscreen)
        later(0.4) {
            self.expect(self.app.smokeStatus.visibleOverlays == 1 && !self.app.smokeStatus.key,
                        "Corner HUD did not open as a single non-key window")
            self.measure("corner HUD")
            self.app.smokeAdvance(300)
            self.later(1) {
                self.expect(self.app.smokeStatus.overlays == 0, "Corner HUD remained after fade")
                self.measure("all windows released")
                self.finish()
            }
        }
    }

    private func later(_ seconds: Double, _ block: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: block)
    }

    private func measure(_ stage: String) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { fail("task_info failed with \(result) at \(stage)"); return }
        let memory = Double(info.phys_footprint) / 1_048_576
        samples.append(memory)
        print(String(format: "[ui-smoke] %@ phys_footprint: %.2f MB", stage, memory))
    }

    private func expect(_ condition: Bool, _ message: String) {
        if !condition { fail(message) }
    }

    private func fail(_ message: String) {
        failures.append(message)
        print("[ui-smoke] FAIL: \(message)")
    }

    private func finish() {
        if let resident = samples.first, let peak = samples.max() {
            expect(resident < 30, "Resident footprint exceeded 30 MB budget")
            expect(peak < 45, "Peak footprint exceeded 45 MB budget")
            if let released = samples.last {
                expect(released < 30, "Footprint after window release exceeded 30 MB budget")
            }
            print(String(format: "[ui-smoke] sampled peak: %.2f MB", peak))
        }
        print(failures.isEmpty ? "[ui-smoke] PASS" : "[ui-smoke] FAILED (\(failures.count))")
        fflush(stdout)
        if failures.isEmpty { NSApp.terminate(nil) }
        else { exit(EXIT_FAILURE) }
    }
}

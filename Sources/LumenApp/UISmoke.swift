import AppKit
import Darwin
import ImageIO
import IOKit
import UniformTypeIdentifiers
import LumenCore

final class UISmoke {
    private unowned let app: AppCoordinator
    private var samples: [Double] = []
    private var failures: [String] = []
    private var fixture: URL?
    private var footprintPeak = 0.0

    private var screenLocked: Bool {
        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        guard root != 0 else { return false }
        defer { IOObjectRelease(root) }
        let users = IORegistryEntryCreateCFProperty(root, "IOConsoleUsers" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? [[String: Any]]
        return users?.contains {
            ($0["kCGSSessionOnConsoleKey"] as? Bool) == true && ($0["CGSSessionScreenIsLocked"] as? Bool) == true
        } ?? false
    }

    init(app: AppCoordinator) { self.app = app }

    func start() {
        let screens = NSScreen.screens.count
        print("[ui-smoke] dry display, screens=\(screens), screenLocked=\(screenLocked)")
        guard screens > 0 else { fail("No WindowServer screens"); finish(); return }
        later(0.5) { self.openConsole() }
    }

    private func openConsole() {
        measure("resident")
        let originalLanguage = app.smokeLanguage
        app.smokeSelectLanguage(.en)
        app.smokeSetOnboarding(completed: false)
        app.smokePopover()
        checkOnboarding(language: .en) {
            self.app.smokeSelectLanguage(.zhHans)
            self.app.smokeSetOnboarding(completed: false)
            self.app.smokeConsole?.smokeLimitHeight(420)
            self.checkOnboarding(language: .zhHans) {
                self.app.smokeSelectLanguage(originalLanguage)
                self.app.smokeRestoreTiming()
                weak var releasedConsole = self.app.smokeConsole
                self.app.smokePopover()
                self.later(0.35) {
                    self.expect(releasedConsole == nil, "Popover controller remained after close")
                    self.measure("popover released")
                    self.expect((self.samples.last ?? .infinity) < 30, "Released popover exceeded 30 MB")
                    self.app.smokeOpenPreferences()
                    self.later(0.35) { self.checkPreferences() }
                }
            }
        }
    }

    private func checkOnboarding(language: AppLanguage, then completion: @escaping () -> Void) {
        later(0.35) {
            self.expect(self.app.smokeStatus.popover, "Popover did not open")
            guard let console = self.app.smokeConsole else { self.finish(); return }
            self.checkGuideLayout(step: 0, language: language)
            console.smokeSelectPreset(at: 3)
            self.expect(console.smokeCustomExpanded, "Custom duration form did not expand")
            self.checkGuideLayout(step: 0, language: language)

            if language == .en { console.smokeSelectPreset(at: 0) }
            else { console.smokeApplyCustomPreset() }
            self.later(0.35) {
                self.checkGuideLayout(step: 1, language: language)
                if language == .zhHans {
                    self.expect(console.smokeScrollOffset > 8, "Eye Shield did not scroll into the short viewport")
                }
                console.smokeSelectScene()
                self.later(0.35) {
                    self.checkGuideLayout(step: 2, language: language)
                    self.measure("onboarding \(language.rawValue)")
                    self.expect((self.samples.last ?? .infinity) < 30, "Active onboarding exceeded 30 MB")
                    self.app.smokeSkipOnboarding()
                    self.later(0.25) {
                        self.checkGuideLayout(step: nil, language: language)
                        self.expect(self.app.smokeOnboarding.completed,
                                    "Skipping onboarding did not persist completion")
                        print("[ui-smoke] onboarding \(language.rawValue) checked")
                        completion()
                    }
                }
            }
        }
    }

    private func checkGuideLayout(step: Int?, language: AppLanguage) {
        let state = app.smokeOnboarding
        let stage = "\(language.rawValue) onboarding \(step.map(String.init) ?? "hidden")"
        expect(state.visible == (step != nil) && (step == nil || state.step == step),
               "Unexpected state for \(stage)")
        expect(app.smokeLanguage == language, "Wrong language for \(stage)")
        for issue in app.smokeConsole?.smokeLayoutIssues() ?? ["missing console"] {
            fail("\(stage): \(issue)")
        }
    }

    private func checkPreferences() {
        expect(!app.smokeStatus.popover, "Popover remained open behind Preferences")
        expect(app.preferencesCount == 1, "Preferences window count did not reach 1")
        guard let preferences = app.smokePreferences else { finish(); return }
        weak var releasedController = preferences
        weak var releasedWindow = preferences.window
        let wasKey = preferences.window?.isKeyWindow == true
        if !screenLocked {
            expect(wasKey, "Preferences did not acquire keyboard focus")
        }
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
            for issue in preferences.smokeLayoutIssues() { fail("Preferences tab \(index): \(issue)") }
        }
        expect(app.sensorWhitelistCounts.fullscreen == counts.fullscreen + 1 &&
               app.sensorWhitelistCounts.color == counts.color + 1, "Preferences did not hot-update sensor whitelists")
        expect(app.engineSettings.idle.shortIdleThresholdSeconds == 240 &&
               app.engineSettings.preBreak == 7, "Preferences did not hot-update engine timing")
        expect(app.smokeFocusSeconds == remaining && remaining < 6, "Editing Preferences reset the focus timer")
        let originalLanguage = app.smokeLanguage
        preferences.smokeSelectLanguage(.en)
        expect(preferences.window?.title == "LumenRest Settings", "Preferences title did not switch to English")
        for issue in preferences.smokeLayoutIssues() { fail("English General preferences: \(issue)") }
        let tooltip = app.smokeStatusToolTip
        expect(tooltip == app.smokeExpectedStatusToolTip && tooltip?.contains("Focusing") == true,
               "Status bar tooltip did not switch to English")
        if wasKey || !screenLocked {
            expect(preferences.window?.isKeyWindow == true, "Language change lost Preferences keyboard focus")
        }
        expect(preferences.window === releasedWindow && preferences.selectedTabIndex == 3,
               "Language change rebuilt Preferences or changed the selected page")
        preferences.smokeSelectLanguage(.zhHans)
        expect(preferences.window?.title == "LumenRest 偏好设置", "Preferences title did not switch to Chinese")
        for issue in preferences.smokeLayoutIssues() { fail("Chinese General preferences: \(issue)") }
        print("[ui-smoke] live English/Chinese checked")
        preferences.submitLaunchAtLogin(true)
        expect(preferences.launchAtLogin, "Dry-run login startup did not enable")
        preferences.submitResetDefaults()
        expect(preferences.launchAtLogin, "Resetting defaults cleared launchAtLogin")
        expect(app.smokeLanguage == .zhHans && app.smokeOnboarding.completed,
               "Resetting defaults cleared the chosen language or onboarding completion")
        preferences.smokeSelectLanguage(originalLanguage)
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
            self.expect((self.samples.last ?? .infinity) < 30, "Released Preferences exceeded 30 MB")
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
        do {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("lumenrest-4k-\(UUID().uuidString).png")
            fixture = url
            try makeWallpaper(at: url)
            try app.smokeImportWallpaper(url: url)
            measure("4K wallpaper imported")
        } catch {
            fail("4K wallpaper fixture/import failed: \(error)")
        }
        app.smokeAdvance(10)
        later(0.6) { self.checkFullOverlay() }
    }

    private func checkFullOverlay() {
        let state = app.smokeStatus
        expect(!state.capsule, "Pre-break capsule remained during rest")
        expect(state.visibleOverlays == NSScreen.screens.count, "Full overlay missing on one or more screens")
        if !screenLocked {
            expect(state.key, "Primary overlay did not acquire nonactivating keyboard focus")
        }
        expect(app.smokeDisplayedBackground == .customImage, "Imported wallpaper did not render")
        for issue in app.smokeOverlayLayoutIssues { fail("Full overlay: \(issue)") }
        measure("full overlay")
        checkBackgrounds(index: 0, panels: app.smokeOverlayPanelIDs, wasKey: state.key)
    }

    private func checkBackgrounds(index: Int, panels: Set<ObjectIdentifier>, wasKey: Bool) {
        let styles = BreakBackgroundStyle.allCases
        guard styles.indices.contains(index) else { finishFullOverlay(); return }
        let style = styles[index]
        app.smokeSetBackground(style)
        later(0.3) {
            let state = self.app.smokeStatus
            let screens = NSScreen.screens.count
            self.expect(state.visibleOverlays == screens && state.overlays == screens,
                        "Window count changed for \(style.rawValue)")
            self.expect(self.app.smokeOverlayPanelIDs == panels, "Overlay panels were recreated for \(style.rawValue)")
            self.expect(self.app.smokeDisplayedBackground == style, "Backdrop did not render: \(style.rawValue)")
            if wasKey { self.expect(state.key, "Background switch lost Esc focus for \(style.rawValue)") }
            self.measure(style == .customImage ? "full overlay custom wallpaper" : "full overlay \(style.rawValue)")
            self.checkBackgrounds(index: index + 1, panels: panels, wasKey: wasKey)
        }
    }

    private func finishFullOverlay() {
        app.smokeFinish()
        later(0.6) {
            self.expect(self.app.smokeStatus.completed == 1, "Early finish did not record a completed rest")
            self.expect(self.app.smokeStatus.overlays == 0, "Full overlay windows remained after fade")
            self.measure("full overlay released")
            self.expect((self.samples.last ?? .infinity) < 30, "Footprint after wallpaper release exceeded 30 MB")
            self.app.smokeSetBackground(.dynamicSky)
            self.app.smokeSetEnforced()
            self.app.smokeAdvance(6)
            self.app.smokeAdvance(10)
            self.later(0.5) { self.checkLongOverlay() }
        }
    }

    private func checkLongOverlay() {
        expect(app.smokeStatus.visibleOverlays == NSScreen.screens.count, "Enforced long overlay did not open")
        for issue in app.smokeOverlayLayoutIssues { fail("Enforced long overlay: \(issue)") }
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

    private func makeWallpaper(at url: URL) throws {
        // Use a 1-bit indexed sRGB PNG to keep 4K color fixture generation within the process peak budget.
        try autoreleasepool {
            let width = 3840
            let height = 2160
            let bytesPerRow = width / 8
            var bytes = Data(count: bytesPerRow * height)
            bytes.withUnsafeMutableBytes { buffer in
                guard let pointer = buffer.baseAddress else { return }
                for band in 0..<12 {
                    memset(pointer.advanced(by: band * 180 * bytesPerRow), band % 2 == 0 ? 0x00 : 0xFF, 180 * bytesPerRow)
                }
            }
            let palette: [UInt8] = [24, 48, 96, 212, 162, 84]
            guard let provider = CGDataProvider(data: bytes as CFData),
                  let rgb = CGColorSpace(name: CGColorSpace.sRGB),
                  let indexed = palette.withUnsafeBufferPointer({ colors in
                      colors.baseAddress.flatMap { CGColorSpace(indexedBaseSpace: rgb, last: 1, colorTable: $0) }
                  }),
                  let image = CGImage(width: width, height: height, bitsPerComponent: 1, bitsPerPixel: 1,
                                      bytesPerRow: bytesPerRow, space: indexed, bitmapInfo: [],
                                      provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
                  let output = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
            else { throw CocoaError(.fileWriteUnknown) }
            CGImageDestinationAddImage(output, image, nil)
            guard CGImageDestinationFinalize(output) else { throw CocoaError(.fileWriteUnknown) }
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
        footprintPeak = max(footprintPeak, Double(info.ledger_phys_footprint_peak) / 1_048_576)
        print(String(format: "[ui-smoke] %@ phys_footprint: %.2f MB (hw: %.2f MB)",
                     stage, memory, footprintPeak))
    }

    private func expect(_ condition: Bool, _ message: String) {
        if !condition { fail(message) }
    }

    private func fail(_ message: String) {
        failures.append(message)
        print("[ui-smoke] FAIL: \(message)")
    }

    private func finish() {
        if let fixture = fixture { try? FileManager.default.removeItem(at: fixture) }
        app.cleanupSmokeWallpaper()
        if let resident = samples.first, let peak = samples.max() {
            expect(resident < 30, "Resident footprint exceeded 30 MB budget")
            expect(peak < 45, "Peak footprint exceeded 45 MB budget")
            expect(footprintPeak < 45, "Process high-water footprint exceeded 45 MB budget")
            if let released = samples.last {
                expect(released < 30, "Footprint after window release exceeded 30 MB budget")
            }
            print(String(format: "[ui-smoke] sampled peak: %.2f MB, process high-water: %.2f MB", peak, max(peak, footprintPeak)))
        }
        print(failures.isEmpty ? "[ui-smoke] PASS" : "[ui-smoke] FAILED (\(failures.count))")
        fflush(stdout)
        if failures.isEmpty { NSApp.terminate(nil) }
        else { exit(EXIT_FAILURE) }
    }
}

import AppKit
import LumenCore
import LumenDisplay
import LumenSensors

final class AppCoordinator: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let launchAgent: LaunchAgentManager
    private let smoke: Bool
    private let dryDisplay: Bool
    private let smokeClock: ManualClock?
    private let clock: SessionClock
    private let persistence: Persistence?
    private let previousStats: StatsStore?
    private let engine: FocusEngine
    private let sensors: SensorHub
    private let display: DisplayController?
    private let status = StatusBarController()
    private var popover: NSPopover?
    private var console: PopoverViewController? { popover?.contentViewController as? PopoverViewController }
    private let capsule = PreBreakCapsuleController()
    private let blink = BlinkPromptController()
    private let overlay = BreakOverlayController()
    private var timer: Timer?
    private var screenObserver: NSObjectProtocol?
    private var settings: LumenSettings
    private var sleeping = false
    private var locked = false
    private var emergency = false
    private var frontmostBundleID: String?
    private var snapshot = SensorSnapshot()
    private var lastDay: String?
    private var lastSave = 0.0
    private var lastPhase: StatusReading.Kind?
    private var presentingBreak = false
    private var settingsSave: DispatchWorkItem?
    private var calibrationSave: DispatchWorkItem?
    private var preferencesWindowController: PreferencesWindowController?
    private var smokeRunner: UISmoke?

    init(smoke: Bool, dryDisplay: Bool) {
        let launchAgent = LaunchAgentManager(dryRun: smoke)
        self.launchAgent = launchAgent
        self.smoke = smoke
        self.dryDisplay = smoke || dryDisplay
        let testClock = smoke ? ManualClock(currentDate: Date(), calendar: .current) : nil
        smokeClock = testClock
        let clock = SessionClock(base: testClock ?? SystemLumenClock())
        self.clock = clock
        let disk = smoke ? nil : Persistence()
        persistence = disk
        previousStats = disk?.loadStats(clock: clock)
        var config = disk?.loadSettings() ?? LumenSettings()
        if smoke {
            config.preset = .custom(focusSeconds: 6, shortBreakSeconds: 20, longBreakSeconds: 300,
                                    roundsBeforeLongBreak: 2)
            config.blinkConfig = BlinkConfig(intervalSeconds: 2)
        }
        config.launchAtLogin = launchAgent.isEnabled
        settings = config
        engine = FocusEngine(clock: clock, preset: config.preset, blinkConfig: config.blinkConfig,
                             idleConfig: config.idleConfig, arbiterConfig: config.arbiterConfig,
                             preBreakDurationSeconds: config.preBreakDurationSeconds)
        sensors = SensorHub(settings: config)
        display = self.dryDisplay ? nil : DisplayController()
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMainMenu()
        status.onClick = { [weak self] in self?.togglePopover() }
        capsule.onAction = { [weak self] in self?.breakAction($0) }
        overlay.onAction = { [weak self] in self?.breakAction($0) }
        engine.onPreBreakEnded = { [weak self] in self?.capsule.close() }

        if let display = display {
            display.restore(forceSystemReset: true)
            if let url = persistence?.calibrationsURL {
                do {
                    try display.loadCalibrations(from: url)
                } catch CocoaError.fileReadNoSuchFile {
                    // A new installation has no per-screen offsets.
                } catch {
                    NSLog("LumenRest: cannot read calibrations: %@", error.localizedDescription)
                }
            }
            configureEmergencyReset()
        }

        if !smoke {
            sensors.lifecycle.onEvent = { [weak self] in self?.lifecycle($0) }
            sensors.startMonitoring()
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
            timer.tolerance = 0.1
            self.timer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.refreshPreferences()
            self?.render()
        }
        tick()
        if smoke {
            let runner = UISmoke(app: self)
            smokeRunner = runner
            runner.start()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
        if let screenObserver = screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        settingsSave?.cancel()
        persistence?.saveSettings(settings)
        saveStats()
        persistence?.flush()
        if calibrationSave != nil {
            calibrationSave?.cancel()
            saveCalibrations()
        }
        sensors.stopMonitoring()
        display?.shutdown()
        closePresentation()
    }

    private func tick() {
        guard !sleeping && !locked else { return }
        if smoke {
            engine.tick(idleSeconds: 0)
        } else {
            let input = sensors.sample()
            frontmostBundleID = input.frontmostBundleID
            snapshot = input.snapshot
            engine.tick(idleSeconds: input.idleSeconds, sensorSnapshot: snapshot)
        }
        render()
    }

    private func lifecycle(_ event: SystemLifecycleEvent) {
        let wasSuspended = sleeping || locked
        switch event {
        case .willSleep: sleeping = true
        case .screenLocked: locked = true
        case .didWake: sleeping = false
        case .screenUnlocked: locked = false
        }
        if sleeping || locked {
            if !wasSuspended {
                engine.handleSystemLockOrSleep()
                display?.restore()
                closePresentation()
                saveStats()
                persistence?.flush()
                render()
            }
        } else if wasSuspended {
            engine.handleSystemUnlockOrWake()
            frontmostBundleID = sensors.sample().frontmostBundleID
            render()
        }
    }

    private func emergencyReset() {
        emergency = true
        engine.reset()
        capsule.close()
        blink.close(animated: false)
        overlay.close(animated: false)
        render()
    }

    private func closePresentation() {
        popover?.close()
        capsule.close()
        blink.close(animated: false)
        overlay.close(animated: false)
    }

    private var desiredColor: EyeShieldOutput {
        var config = settings.eyeShieldConfig
        config.isEnabled = true
        // Manual controls display their selected values. The color model still enforces dark-room coupling.
        if case .manual = config.mode { config.darkRoomCouplingEnabled = false }
        return EyeShieldModel(config: config).evaluate(at: clock.currentDate, calendar: clock.calendar)
    }

    private func render() {
        if case .onBreak = engine.phase, !sleeping && !locked {
            if !presentingBreak {
                presentingBreak = true
                preferencesWindowController?.window?.endEditing(for: nil)
            }
        } else {
            presentingBreak = false
        }
        let reading = StatusReading(engine: engine)
        let model = EyeShieldModel(config: settings.eyeShieldConfig)
        let nightShift = display?.nightShiftMonitor.isNightShiftActive ?? false
        let output: EyeShieldOutput?
        if !sleeping && !locked && !emergency {
            output = display?.update(model: model, at: clock.currentDate, calendar: clock.calendar,
                                     frontmostBundleID: frontmostBundleID,
                                     excludedColorBundleIDs: settings.excludedColorBundleIDs,
                                     yieldToNightShift: settings.yieldToNightShift)
        } else {
            output = nil
        }
        status.update(reading, mode: settings.statusBarMode)
        if let console = console {
            let suppression: String?
            switch output?.suppressedReason {
            case "Night Shift": suppression = "已暂避 Night Shift"
            case .some(let reason) where reason.hasPrefix("Color-sensitive app:"):
                let name = NSWorkspace.shared.frontmostApplication?.localizedName ?? frontmostBundleID ?? ""
                suppression = "当前前台 \(name) 已自动退避原厂色"
            default:
                if let output = output, output.active, output.brightness + 0.005 < desiredColor.brightness {
                    suppression = "暗室联动 · 实际亮度 \(Int((output.brightness * 100).rounded()))%"
                } else {
                    suppression = nil
                }
            }
            console.update(reading: reading, settings: settings, values: desiredColor, suppression: suppression,
                           stats: combinedStats.currentDay, nightShift: nightShift, emergency: emergency)
        }

        if !sleeping && !locked {
            if case .preBreak(let kind, let remaining, let presentation) = engine.phase {
                capsule.update(kind: kind, remaining: remaining, presentation: presentation,
                               mode: settings.arbiterConfig.enforcementMode)
            } else {
                capsule.close()
            }
            if settings.blinkConfig.enabled && engine.isBlinkPromptActive { blink.show() } else { blink.close() }
            if case .onBreak(let kind, let remaining, let total, let presentation, let controls) = engine.phase {
                popover?.close()
                overlay.update(kind: kind, remaining: remaining, total: total, presentation: presentation,
                               controls: controls, date: clock.currentDate, calendar: clock.calendar)
            } else {
                overlay.close()
            }
        }
        let day = engine.stats.currentDay.dayKey
        if reading.kind != lastPhase || day != lastDay || clock.monotonicSeconds - lastSave >= 30 {
            lastDay = day
            lastPhase = reading.kind
            saveStats()
        }
    }

    private func togglePopover() {
        if let popover = popover {
            popover.close()
            return
        }
        guard let button = status.button else { return }
        if case .onBreak = engine.phase { return }

        let popover = NSPopover()
        let console = PopoverViewController()
        popover.behavior = .transient
        popover.delegate = self
        popover.contentViewController = console
        console.onSizeChange = { [weak popover] size in
            guard let popover = popover, popover.contentSize != size else { return }
            popover.contentSize = size
        }
        console.onCommand = { [weak self] in self?.command($0) }
        self.popover = popover
        render()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        console.view.window?.makeKey()
    }

    func popoverDidClose(_ notification: Notification) {
        if notification.object as? NSPopover === popover { popover = nil }
    }

    private var combinedStats: StatsStore {
        let session = engine.stats
        guard let previousStats = previousStats else { return session }
        var days = Dictionary(previousStats.history.map { ($0.dayKey, $0) }, uniquingKeysWith: { _, last in last })
        days[previousStats.currentDay.dayKey] = previousStats.currentDay
        for activity in session.history + [session.currentDay] {
            guard var saved = days[activity.dayKey] else { days[activity.dayKey] = activity; continue }
            saved.firstActivityTimestamp = saved.firstActivityTimestamp ?? activity.firstActivityTimestamp
            saved.totalFocusSeconds += activity.totalFocusSeconds
            saved.completedBreaks += activity.completedBreaks
            saved.skippedBreaks += activity.skippedBreaks
            saved.naturalBreaks += activity.naturalBreaks
            saved.blinkPromptsShown += activity.blinkPromptsShown
            days[activity.dayKey] = saved
        }
        var result = session
        result.currentDay = days.removeValue(forKey: session.currentDay.dayKey) ?? session.currentDay
        result.maxHistoryDays = previousStats.maxHistoryDays
        result.history = Array(days.values.sorted { $0.dayKey < $1.dayKey }.suffix(result.maxHistoryDays))
        return result
    }

    private func saveStats() {
        lastSave = clock.monotonicSeconds
        if let persistence = persistence { persistence.saveStats(combinedStats) }
    }

    private func breakAction(_ action: BreakAction) {
        switch action {
        case .start:
            if case .onBreak = engine.phase { return }
            if case .preBreak(let kind, _, _) = engine.phase { engine.startBreakNow(kind: kind) }
            else { engine.startBreakNow() }
            engine.handleSystemUnlockOrWake()
        case .snooze(let seconds):
            guard engine.snoozeBreak(seconds: seconds) else { reportBreak("已达延后上限，请继续休息"); return }
        case .skip:
            guard engine.skipBreak() else { reportBreak("当前休息不可跳过"); return }
        case .finish:
            guard case .onBreak(_, let remaining, _, _, .skippable) = engine.phase else { return }
            // Use the engine's normal completion path for counting long-break cycles and daily totals.
            clock.finishBreak(remaining: remaining) { engine.tick(idleSeconds: 0, sensorSnapshot: snapshot) }
            engine.handleSystemUnlockOrWake()
        case .escape(let held):
            guard engine.emergencyEscapeBreak(heldSeconds: held) else { return }
        case .lockScreen:
            guard !dryDisplay else { return }
            let process = Process()
            let session = "/System/Library/CoreServices/Menu Extras/User.menu/Contents/Resources/CGSession"
            let canLock = FileManager.default.isExecutableFile(atPath: session)
            process.executableURL = URL(fileURLWithPath: canLock ? session : "/usr/bin/pmset")
            process.arguments = [canLock ? "-suspend" : "displaysleepnow"]
            process.terminationHandler = { [weak self] process in
                if process.terminationStatus != 0 {
                    DispatchQueue.main.async { self?.reportBreak("请使用系统锁屏快捷键") }
                }
            }
            do { try process.run() }
            catch { reportBreak("请使用系统锁屏快捷键") }
            return
        }
        render()
    }

    private func reportBreak(_ message: String) {
        if capsule.isShowing { capsule.report(message) }
        else { overlay.report(message) }
    }

    private func command(_ command: PopoverViewController.Command) {
        console?.report(nil)
        var next = settings
        switch command {
        case .preset(let preset):
            next.preset = preset
        case .eyeShield(let enabled):
            next.eyeShieldConfig.isEnabled = enabled
        case .kelvin(let kelvin):
            next.eyeShieldConfig.mode = .manual(kelvin: kelvin, brightness: desiredColor.brightness)
        case .brightness(let brightness):
            next.eyeShieldConfig.mode = .manual(kelvin: desiredColor.kelvin, brightness: brightness)
        case .scene(let kelvin, let brightness):
            next.eyeShieldConfig.mode = .manual(kelvin: kelvin, brightness: brightness)
        case .schedule(let index):
            next.applyEyeShieldScheduleKind(index, fallbackManual: (desiredColor.kelvin, desiredColor.brightness))
        case .enforcement(let mode):
            next.arbiterConfig.enforcementMode = mode
        case .fullscreen(let policy):
            next.arbiterConfig.fullscreenPolicy = policy
        case .statusBar(let mode):
            next.statusBarMode = mode
        case .openPreferences:
            popover?.animates = false
            popover?.close()
            openPreferences()
            return
        case .takeOver:
            if display?.nightShiftMonitor.setNightShiftEnabled(false) == true {
                next.yieldToNightShift = false
            } else {
                console?.report("无法关闭 Night Shift，可选择暂避")
            }
        case .yield:
            next.yieldToNightShift = true
        case .resumeColor:
            emergency = false
            display?.resumeAfterEmergencyReset()
        case .breakNow:
            breakAction(.start)
            return
        case .pause:
            if case .pausedByUser = engine.phase { engine.resume() }
            else { engine.pause(durationSeconds: 3600) }
        case .quit:
            NSApp.terminate(nil)
            return
        }
        applySettings(next)
    }

    func applySettings(_ next: LumenSettings, calibrations: [UUID: DisplayCalibrationOffset]? = nil) {
        let previous = settings
        var updated = next
        if next.launchAtLogin != previous.launchAtLogin {
            do {
                try launchAgent.setEnabled(next.launchAtLogin)
                preferencesWindowController?.reportStartup(nil)
            } catch {
                preferencesWindowController?.reportStartup(error.localizedDescription)
            }
            updated.launchAtLogin = launchAgent.isEnabled
        }
        settings = updated
        if updated.preset != previous.preset { engine.setPreset(updated.preset) }
        engine.blinkConfig = updated.blinkConfig
        if !updated.blinkConfig.enabled { blink.close(animated: false) }
        engine.idleConfig = updated.idleConfig
        engine.arbiterConfig = updated.arbiterConfig
        engine.preBreakDurationSeconds = max(1, updated.preBreakDurationSeconds)
        sensors.updateSettings(updated)
        if updated.globalResetHotkeyEnabled != previous.globalResetHotkeyEnabled {
            configureEmergencyReset()
        }
        if let display = display, let calibrations = calibrations, display.calibrations != calibrations {
            display.calibrations = calibrations
            calibrationSave?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.saveCalibrations() }
            calibrationSave = work
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(300), execute: work)
        }
        if settings != previous {
            settingsSave?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self = self else { return }
                self.persistence?.saveSettings(self.settings)
            }
            settingsSave = work
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(300), execute: work)
        }
        refreshPreferences()
        render()
    }

    private func installMainMenu() {
        guard NSApp.mainMenu == nil else { return }
        let menu = NSMenu()
        func add(_ title: String, _ items: [(String, Selector, String)]) -> NSMenu {
            let root = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let submenu = NSMenu(title: title)
            for (name, action, key) in items {
                submenu.addItem(withTitle: name, action: action, keyEquivalent: key)
            }
            root.submenu = submenu
            menu.addItem(root)
            return submenu
        }
        _ = add("LumenRest", [("退出 LumenRest", #selector(NSApplication.terminate(_:)), "q")])
        _ = add("编辑", [
            ("撤销", Selector(("undo:")), "z"), ("重做", Selector(("redo:")), "Z"),
            ("剪切", #selector(NSText.cut(_:)), "x"), ("复制", #selector(NSText.copy(_:)), "c"),
            ("粘贴", #selector(NSText.paste(_:)), "v"), ("全选", #selector(NSText.selectAll(_:)), "a")
        ])
        NSApp.windowsMenu = add("窗口", [("关闭", #selector(NSWindow.performClose(_:)), "w")])
        NSApp.mainMenu = menu
    }

    private func configureEmergencyReset() {
        guard let display = display else { return }
        let result = display.configureEmergencyReset(enabled: settings.globalResetHotkeyEnabled) { [weak self] in
            self?.emergencyReset()
        }
        if result != 0 { NSLog("LumenRest: cannot register emergency hotkey (%d)", result) }
    }

    private func saveCalibrations() {
        calibrationSave = nil
        guard let display = display, let url = persistence?.calibrationsURL else { return }
        do { try display.saveCalibrations(to: url) }
        catch { NSLog("LumenRest: cannot save calibrations: %@", error.localizedDescription) }
    }

    private func openPreferences() {
        if preferencesWindowController == nil {
            let controller = PreferencesWindowController(dryDisplay: dryDisplay, configDirectory: persistence?.calibrationsURL.deletingLastPathComponent())
            controller.onChange = { [weak self] in self?.applySettings($0, calibrations: $1) }
            controller.onClose = { [weak self] in self?.preferencesWindowController = nil }
            preferencesWindowController = controller
        }
        settings.launchAtLogin = launchAgent.isEnabled
        refreshPreferences()
        preferencesWindowController?.open()
    }

    private func refreshPreferences() {
        preferencesWindowController?.update(settings, calibrations: display?.calibrations ?? [:],
                                            manualColor: desiredColor)
    }

    var preferencesCount: Int { preferencesWindowController == nil ? 0 : 1 }
    var sensorWhitelistCounts: (fullscreen: Int, color: Int) {
        (sensors.appContext.excludedFullscreenBundleIDs.count, sensors.appContext.excludedColorBundleIDs.count)
    }
    var engineSettings: (idle: IdleConfig, preBreak: Double, blink: BlinkConfig, arbiter: ArbiterConfig) {
        (engine.idleConfig, engine.preBreakDurationSeconds, engine.blinkConfig, engine.arbiterConfig)
    }
    var smokeFocusSeconds: Double { engine.focusRemainingSeconds }
    var smokePreferences: PreferencesWindowController? { preferencesWindowController }
    func smokeOpenPreferences() { command(.openPreferences) }
    func smokeRestoreTiming() {
        var next = settings
        next.preset = .custom(focusSeconds: 6, shortBreakSeconds: 20, longBreakSeconds: 300, roundsBeforeLongBreak: 2)
        next.blinkConfig = BlinkConfig(intervalSeconds: 2)
        applySettings(next)
    }

    // Smoke drives the same tick, action, and rendering paths with a deterministic clock.
    func smokeAdvance(_ seconds: Double, snapshot: SensorSnapshot = SensorSnapshot()) {
        smokeClock?.advance(by: seconds)
        self.snapshot = snapshot
        engine.tick(idleSeconds: 0, sensorSnapshot: snapshot)
        render()
    }

    func smokeSetEnforced() { command(.enforcement(.defaultEnforced)) }
    func smokeSetCornerHUD() { command(.fullscreen(.cornerHUDForExcluded)) }
    func smokePopover() { togglePopover() }
    func smokeFinish() { breakAction(.finish) }
    func smokeReset() { emergencyReset() }
    var smokeStatus: (popover: Bool, capsule: Bool, blink: Bool, blinkWindows: Int, overlays: Int,
                      visibleOverlays: Int, key: Bool, completed: Int) {
        (popover?.isShown == true, capsule.isShowing, blink.isShowing, blink.windowCount, overlay.windowCount,
         overlay.visibleCount, overlay.canReceiveEscape, engine.stats.currentDay.completedBreaks)
    }
}

private final class SessionClock: LumenClock {
    private let base: LumenClock
    private var completionOffset = 0.0

    init(base: LumenClock) { self.base = base }
    var monotonicSeconds: Double { base.monotonicSeconds + completionOffset }
    var currentDate: Date { base.currentDate }
    var calendar: Calendar { base.calendar }

    func finishBreak(remaining: Double, tick: () -> Void) {
        // Leave wall time untouched and advance only the single on-break tick.
        completionOffset = remaining + 0.001
        defer { completionOffset = 0 }
        tick()
    }
}

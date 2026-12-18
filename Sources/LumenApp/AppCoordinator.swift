import AppKit
import LumenCore
import LumenDisplay
import LumenSensors

final class AppCoordinator: NSObject, NSApplicationDelegate {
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
    private let console = PopoverViewController()
    private let popover = NSPopover()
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
    private var lastSize = NSSize.zero
    private var settingsSave: DispatchWorkItem?
    private var smokeRunner: UISmoke?

    init(smoke: Bool, dryDisplay: Bool) {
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
        settings = config
        engine = FocusEngine(clock: clock, preset: config.preset, blinkConfig: config.blinkConfig,
                             idleConfig: config.idleConfig, arbiterConfig: config.arbiterConfig)
        sensors = SensorHub(settings: config)
        display = self.dryDisplay ? nil : DisplayController()
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        popover.behavior = .transient
        popover.contentViewController = console
        console.onSizeChange = { [weak self] size in
            guard let self = self, self.lastSize != size else { return }
            self.lastSize = size
            self.popover.contentSize = size
        }
        console.onCommand = { [weak self] in self?.command($0) }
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
            let result = display.configureEmergencyReset(enabled: settings.globalResetHotkeyEnabled) { [weak self] in
                self?.emergencyReset()
            }
            if result != 0 { NSLog("LumenRest: cannot register emergency hotkey (%d)", result) }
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
        ) { [weak self] _ in self?.render() }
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
        if let display = display, let url = persistence?.calibrationsURL {
            do { try display.saveCalibrations(to: url) }
            catch { NSLog("LumenRest: cannot save calibrations: %@", error.localizedDescription) }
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
        popover.close()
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
        if popover.isShown || openingPopover {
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
            if engine.isBlinkPromptActive { blink.show() } else { blink.close() }
            if case .onBreak(let kind, let remaining, let total, let presentation, let controls) = engine.phase {
                popover.close()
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

    private var openingPopover = false

    private func togglePopover() {
        if popover.isShown {
            popover.close()
        } else if let button = status.button {
            if case .onBreak = engine.phase { return }
            openingPopover = true
            render()
            openingPopover = false
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            console.view.window?.makeKey()
        }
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
        console.report(nil)
        let previous = settings
        switch command {
        case .preset(let preset):
            settings.preset = preset
            engine.setPreset(preset)
        case .eyeShield(let enabled):
            settings.eyeShieldConfig.isEnabled = enabled
        case .kelvin(let kelvin):
            settings.eyeShieldConfig.mode = .manual(kelvin: kelvin, brightness: desiredColor.brightness)
        case .brightness(let brightness):
            settings.eyeShieldConfig.mode = .manual(kelvin: desiredColor.kelvin, brightness: brightness)
        case .scene(let kelvin, let brightness):
            settings.eyeShieldConfig.mode = .manual(kelvin: kelvin, brightness: brightness)
        case .schedule(let index):
            switch index {
            case 0: settings.eyeShieldConfig.mode = EyeShieldConfig().mode
            case 1:
                settings.eyeShieldConfig.mode = .scheduled(
                    dayKelvin: 6500, dayBrightness: 1, nightKelvin: 2700, nightBrightness: 0.8,
                    nightStartMinute: 22 * 60, nightEndMinute: 7 * 60, transitionMinutes: 120)
            default:
                let value = desiredColor
                settings.eyeShieldConfig.mode = .manual(kelvin: value.kelvin, brightness: value.brightness)
            }
        case .enforcement(let mode):
            settings.arbiterConfig.enforcementMode = mode
            engine.arbiterConfig = settings.arbiterConfig
        case .fullscreen(let policy):
            settings.arbiterConfig.fullscreenPolicy = policy
            engine.arbiterConfig = settings.arbiterConfig
        case .statusBar(let mode):
            settings.statusBarMode = mode
        case .takeOver:
            if display?.nightShiftMonitor.setNightShiftEnabled(false) == true {
                settings.yieldToNightShift = false
            } else {
                console.report("无法关闭 Night Shift，可选择暂避")
            }
        case .yield:
            settings.yieldToNightShift = true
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
        if settings != previous {
            settingsSave?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self = self else { return }
                self.persistence?.saveSettings(self.settings)
            }
            settingsSave = work
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(300), execute: work)
        }
        render()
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
        (popover.isShown, capsule.isShowing, blink.isShowing, blink.windowCount, overlay.windowCount,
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

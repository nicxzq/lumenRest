import AppKit
import LumenCore
import LumenDisplay
import LumenSensors
import UniformTypeIdentifiers

final class AppCoordinator: NSObject, NSApplicationDelegate {
    private let launchAgent: LaunchAgentManager
    private let smoke: Bool
    private let dryDisplay: Bool
    private let smokeClock: ManualClock?
    private let clock: SessionClock
    let solarLocation: SolarLocation
    private let persistence: Persistence?
    private let wallpaperStore: WallpaperStore
    private let smokeWallpaperDirectory: URL?
    private var localeObserver: NSObjectProtocol?
    private var timeZoneObserver: NSObjectProtocol?
    private var onboardingStep = 0
    private var wallpaperPicker: NSOpenPanel?
    private let previousStats: StatsStore?
    private let engine: FocusEngine
    private let sensors: SensorHub
    private let display: DisplayController?
    private let status = StatusBarController()
    private var popoverPanel: PopoverPanel?
    private var console: PopoverViewController? { popoverPanel?.console }
    private let capsule = PreBreakCapsuleController()
    private let blink = BlinkPromptController()
    private let overlay: BreakOverlayController
    private let parentLock: ParentLockController
    private var timer: Timer?
    private var screenObserver: NSObjectProtocol?
    private var powerOffObserver: NSObjectProtocol?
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
    private var authorizedTermination = false
    private var systemPoweringOff = false
    private var preferencesUnlockedSession = false
    private var savedBreakCheckpointKind: BreakKind?
    private var settingsSave: DispatchWorkItem?
    private var calibrationSave: DispatchWorkItem?
    private var preferencesWindowController: PreferencesWindowController?
    private var smokeRunner: UISmoke?
    private var smokeCalibrations: [UUID: DisplayCalibrationOffset] = [:]

    init(smoke: Bool, dryDisplay: Bool) {
        let launchAgent = LaunchAgentManager(dryRun: smoke)
        self.launchAgent = launchAgent
        self.smoke = smoke
        self.overlay = BreakOverlayController(allowSystemPresentationLock: !smoke)
        self.parentLock = ParentLockController(smoke: smoke)
        solarLocation = SolarLocation(dryRun: smoke)
        self.dryDisplay = smoke || dryDisplay
        let testClock = smoke ? ManualClock(currentDate: Date(), calendar: .current) : nil
        smokeClock = testClock
        let clock = SessionClock(base: testClock ?? SystemLumenClock())
        self.clock = clock
        let disk = smoke ? nil : Persistence()
        persistence = disk
        let temporary = smoke
            ? FileManager.default.temporaryDirectory.appendingPathComponent("lumenrest-smoke-wallpapers-\(getpid())")
            : nil
        smokeWallpaperDirectory = temporary
        let directory = temporary ?? (disk?.supportDirectory ?? Persistence.defaultSupportDirectory)
            .appendingPathComponent("Wallpapers")
        wallpaperStore = WallpaperStore(directory: directory)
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
        L10n.current = config.language.resolved()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        rebuildMainMenu()
        localeObserver = NotificationCenter.default.addObserver(
            forName: NSLocale.currentLocaleDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self = self else { return }
            if self.refreshLanguage() { self.render() }
        }
        timeZoneObserver = NotificationCenter.default.addObserver(
            forName: .NSSystemTimeZoneDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            self?.refreshPreferences()
            self?.render()
        }
        solarLocation.clockProvider = { [weak self] in
            guard let self = self else { return (Date(), .autoupdatingCurrent) }
            return (self.clock.currentDate, self.clock.calendar)
        }
        solarLocation.onChange = { [weak self] in self?.render() }
        solarLocation.onAutoDetected = { [weak self] coords in
            guard let self = self, self.settings.solarCoordinates == nil else { return }
            var next = self.settings
            next.solarCoordinates = coords
            self.applySettings(next)
        }
        solarLocation.setSavedCoordinates(settings.solarCoordinates)
        status.onClick = { [weak self] in self?.togglePopover() }
        capsule.onAction = { [weak self] in self?.breakAction($0) }
        overlay.onAction = { [weak self] in self?.breakAction($0) }
        overlay.onChangeBackground = { [weak self] in self?.command(.background($0)) }
        overlay.onPickWallpaper = { [weak self] in self?.chooseWallpaper(fromBreak: true) }
        parentLock.onSuspendBreakOverlay = { [weak self] in self?.overlay.setAuthOverlaySuspended($0) }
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
            SingleInstanceGuard.shared.observeActivation { [weak self] in self?.showPopover() }
            if settings.parentLock.isEffectivelyActive, let checkpoint = persistence?.loadActiveBreak() {
                let remaining = checkpoint.endsAt.timeIntervalSince(clock.currentDate)
                if (2.0...3600.0).contains(remaining) {
                    engine.resumeBreak(kind: checkpoint.kind, remainingSeconds: remaining, totalSeconds: checkpoint.totalSeconds)
                } else {
                    persistence?.clearActiveBreak()
                }
            } else {
                persistence?.clearActiveBreak()
            }
            if !settings.hasCompletedOnboarding {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                    guard let self = self, !self.settings.hasCompletedOnboarding else { return }
                    self.showPopover()
                }
            }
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
        powerOffObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.systemPoweringOff = true
            self?.persistence?.clearActiveBreak()
        }
        tick()
        if smoke {
            let runner = UISmoke(app: self)
            smokeRunner = runner
            runner.start()
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if smoke || systemPoweringOff || authorizedTermination || !settings.parentLock.isEffectivelyActive {
            persistence?.clearActiveBreak()
            return .terminateNow
        }
        let duringBreak: Bool
        if case .onBreak = engine.phase { duringBreak = true } else { duringBreak = false }
        parentLock.authenticate(reason: L10n.parentAuthQuitReason, config: settings.parentLock, duringBreak: duringBreak) { [weak self] approved in
            guard let self = self else {
                NSApp.reply(toApplicationShouldTerminate: false)
                return
            }
            if approved {
                self.authorizedTermination = true
                self.persistence?.clearActiveBreak()
                NSApp.reply(toApplicationShouldTerminate: true)
            } else {
                self.recordBlockedExitAttempt()
                NSApp.reply(toApplicationShouldTerminate: false)
            }
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
        if let localeObserver = localeObserver { NotificationCenter.default.removeObserver(localeObserver) }
        if let timeZoneObserver = timeZoneObserver { NotificationCenter.default.removeObserver(timeZoneObserver) }
        if let powerOffObserver = powerOffObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(powerOffObserver)
        }
        solarLocation.setEnabled(false)
        if !smoke { SingleInstanceGuard.shared.stopObserving() }
        cleanupSmokeWallpaper()
        if let screenObserver = screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        settingsSave?.cancel()
        persistence?.saveSettings(settings)
        persistence?.clearActiveBreak()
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
        if settings.parentLock.isEffectivelyActive && settings.parentLock.lockBreakEscape,
           case .onBreak = engine.phase {
            render()
            return
        }
        engine.reset()
        capsule.close()
        blink.close(animated: false)
        overlay.close(animated: false)
        render()
    }

    private func closePresentation() {
        closePopover()
        capsule.close()
        blink.close(animated: false)
        overlay.close(animated: false)
    }

    private var desiredColor: EyeShieldOutput {
        var config = effectiveEyeShieldConfig
        config.isEnabled = true
        // Manual controls display their selected values. The color model still enforces dark-room coupling.
        if case .manual = config.mode { config.darkRoomCouplingEnabled = false }
        return EyeShieldModel(config: config).evaluate(at: clock.currentDate, calendar: clock.calendar)
    }

    private var effectiveEyeShieldConfig: EyeShieldConfig {
        var config = settings.eyeShieldConfig
        if tracksSun,
           case let .ready(sunrise, sunset, _) = solarLocation.status(at: clock.currentDate, calendar: clock.calendar) {
            var schedule = settings.timedSchedule
            schedule.nightStartMinute = sunset
            schedule.nightEndMinute = sunrise
            config.mode = schedule.mode
        }
        return config
    }

    private var tracksSun: Bool {
        settings.eyeShieldConfig.isEnabled && SolarLocation.usesSolarSchedule(settings)
    }

    private func render() {
        solarLocation.setEnabled(tracksSun)
        preferencesWindowController?.refreshSolarStatus()
        if case .onBreak = engine.phase, !sleeping && !locked {
            if !presentingBreak {
                presentingBreak = true
                preferencesWindowController?.window?.endEditing(for: nil)
            }
        } else {
            presentingBreak = false
        }
        let reading = StatusReading(engine: engine)
        let model = EyeShieldModel(config: effectiveEyeShieldConfig)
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
            case "Night Shift": suppression = L10n.yieldingToNightShift
            case .some(let reason) where reason.hasPrefix("Color-sensitive app:"):
                let name = NSWorkspace.shared.frontmostApplication?.localizedName ?? frontmostBundleID ?? ""
                suppression = L10n.foregroundSuppression(name)
            default:
                if let output = output, output.active, output.brightness + 0.005 < desiredColor.brightness {
                    suppression = L10n.darkRoomBrightness(percent: Int((output.brightness * 100).rounded()))
                } else {
                    suppression = nil
                }
            }
            console.update(reading: reading, settings: settings, values: desiredColor, suppression: suppression,
                           stats: combinedStats.currentDay, nightShift: nightShift, emergency: emergency,
                           onboardingStep: onboardingStep)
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
                closePopover()
                let parentLocked = settings.parentLock.isEffectivelyActive && settings.parentLock.lockBreakEscape
                if settings.parentLock.isEffectivelyActive && savedBreakCheckpointKind != kind {
                    savedBreakCheckpointKind = kind
                    persistence?.saveActiveBreak(
                        Persistence.ActiveBreakCheckpoint(
                            kind: kind,
                            endsAt: clock.currentDate.addingTimeInterval(remaining),
                            totalSeconds: total
                        )
                    )
                } else if !settings.parentLock.isEffectivelyActive && savedBreakCheckpointKind != nil {
                    savedBreakCheckpointKind = nil
                    persistence?.clearActiveBreak()
                }
                overlay.update(kind: kind, remaining: remaining, total: total, presentation: presentation,
                               controls: controls, parentLockProtected: parentLocked,
                               date: clock.currentDate, calendar: clock.calendar,
                               backgroundStyle: settings.breakBackgroundStyle,
                               wallpaperFilename: settings.customBreakImageFilename,
                               maxPixelSize: settings.breakBackgroundStyle == .customImage ? wallpaperRenderPixels : 0,
                               wallpaperLoader: wallpaperStore.loadCGImage)
            } else {
                if savedBreakCheckpointKind != nil {
                    savedBreakCheckpointKind = nil
                    persistence?.clearActiveBreak()
                }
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
        if let panel = popoverPanel, panel.isVisible { closePopover() }
        else { showPopover() }
    }

    private func closePopover() {
        guard let panel = popoverPanel else { return }
        popoverPanel = nil
        panel.dispose()
    }

    private func showPopover() {
        guard !sleeping, !locked, let button = status.button else { return }
        if case .onBreak = engine.phase { return }
        if let panel = popoverPanel, panel.isVisible {
            panel.makeKeyAndOrderFront(nil)
            return
        }

        let console = PopoverViewController()
        let panel = PopoverPanel(console: console, anchor: button)
        panel.onDismiss = { [weak self, weak panel] in
            guard let self = self, let panel = panel, self.popoverPanel === panel else { return }
            self.closePopover()
        }
        console.onSizeChange = { [weak panel] size in
            panel?.updateSize(size)
        }
        console.onCommand = { [weak self] in self?.command($0) }
        popoverPanel = panel
        render()
        console.view.layoutSubtreeIfNeeded()
        panel.show(observeExternalDismissal: !smoke)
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
            saved.blockedExitAttempts += activity.blockedExitAttempts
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

    private func recordBlockedExitAttempt() {
        engine.recordBlockedExitAttempt()
        saveStats()
        render()
    }

    private func withParentAuth(reason: String, duringBreak: Bool = false, action: @escaping () -> Void) {
        guard settings.parentLock.isEffectivelyActive else {
            action()
            return
        }
        parentLock.authenticate(reason: reason, config: settings.parentLock, duringBreak: duringBreak) { [weak self] approved in
            guard let self = self else { return }
            if approved {
                action()
            } else {
                self.recordBlockedExitAttempt()
                if duringBreak { self.reportBreak { L10n.parentAuthCancelled } }
                else { self.console?.report { L10n.parentAuthCancelled } }
            }
        }
    }

    private func breakAction(_ action: BreakAction) {
        let breakLocked = settings.parentLock.isEffectivelyActive && settings.parentLock.lockBreakEscape
        switch action {
        case .start:
            if case .onBreak = engine.phase { return }
            if case .preBreak(let kind, _, _) = engine.phase { engine.startBreakNow(kind: kind) }
            else { engine.startBreakNow() }
            engine.handleSystemUnlockOrWake()
            render()
        case .snooze(let seconds):
            let run = { [weak self] in
                guard let self = self else { return }
                guard self.engine.snoozeBreak(seconds: seconds) else {
                    self.reportBreak { L10n.breakDeferralLimit }
                    return
                }
                self.render()
            }
            if breakLocked { withParentAuth(reason: L10n.parentAuthBreakReason, duringBreak: true, action: run) }
            else { run() }
        case .skip:
            let run = { [weak self] in
                guard let self = self else { return }
                guard self.engine.skipBreak() else {
                    self.reportBreak { L10n.breakCannotSkip }
                    return
                }
                self.render()
            }
            if breakLocked { withParentAuth(reason: L10n.parentAuthBreakReason, duringBreak: true, action: run) }
            else { run() }
        case .finish:
            guard case .onBreak(_, let remaining, _, _, .skippable) = engine.phase else { return }
            let run = { [weak self] in
                guard let self = self else { return }
                // Use the engine's normal completion path for counting long-break cycles and daily totals.
                self.clock.finishBreak(remaining: remaining) {
                    self.engine.tick(idleSeconds: 0, sensorSnapshot: self.snapshot)
                }
                self.engine.handleSystemUnlockOrWake()
                self.render()
            }
            if breakLocked { withParentAuth(reason: L10n.parentAuthBreakReason, duringBreak: true, action: run) }
            else { run() }
        case .escape(let held):
            if breakLocked {
                withParentAuth(reason: L10n.parentAuthBreakReason, duringBreak: true) { [weak self] in
                    guard let self = self else { return }
                    if case .onBreak(_, _, _, _, .enforced) = self.engine.phase {
                        _ = self.engine.emergencyEscapeBreak(heldSeconds: .infinity)
                    } else if case .onBreak(_, _, _, _, .skippable) = self.engine.phase {
                        _ = self.engine.skipBreak()
                    }
                    self.render()
                }
            } else {
                guard engine.emergencyEscapeBreak(heldSeconds: held) else { return }
                render()
            }
        case .lockScreen:
            guard !dryDisplay else { return }
            let process = Process()
            let session = "/System/Library/CoreServices/Menu Extras/User.menu/Contents/Resources/CGSession"
            let canLock = FileManager.default.isExecutableFile(atPath: session)
            process.executableURL = URL(fileURLWithPath: canLock ? session : "/usr/bin/pmset")
            process.arguments = [canLock ? "-suspend" : "displaysleepnow"]
            process.terminationHandler = { [weak self] process in
                if process.terminationStatus != 0 {
                    DispatchQueue.main.async { self?.reportBreak { L10n.lockScreenHint } }
                }
            }
            do { try process.run() }
            catch { reportBreak { L10n.lockScreenHint } }
        }
    }

    private func reportBreak(_ message: @escaping () -> String) {
        if capsule.isShowing { capsule.report(message) }
        else { overlay.report(message) }
    }

    private func command(_ command: PopoverViewController.Command) {
        console?.report(nil)
        var next = settings
        switch command {
        case .preset(let preset):
            if settings.parentLock.isEffectivelyActive {
                withParentAuth(reason: L10n.parentAuthModifyReason) { [weak self] in
                    guard let self = self else { return }
                    var updated = self.settings
                    updated.preset = preset
                    if self.onboardingStep == 0 && !updated.hasCompletedOnboarding { self.onboardingStep = 1 }
                    self.applySettings(updated)
                }
                return
            }
            next.preset = preset
            if onboardingStep == 0 && !next.hasCompletedOnboarding { onboardingStep = 1 }
        case .eyeShield(let enabled):
            next.eyeShieldConfig.isEnabled = enabled
        case .kelvin(let kelvin):
            next.useSolarSchedule = nil
            next.eyeShieldConfig.mode = .manual(kelvin: kelvin, brightness: desiredColor.brightness)
            if onboardingStep == 1 && !next.hasCompletedOnboarding { onboardingStep = 2 }
        case .brightness(let brightness):
            next.useSolarSchedule = nil
            next.eyeShieldConfig.mode = .manual(kelvin: desiredColor.kelvin, brightness: brightness)
            if onboardingStep == 1 && !next.hasCompletedOnboarding { onboardingStep = 2 }
        case .scene(let kelvin, let brightness):
            next.useSolarSchedule = nil
            next.eyeShieldConfig.mode = .manual(kelvin: kelvin, brightness: brightness)
            if onboardingStep == 1 && !next.hasCompletedOnboarding { onboardingStep = 2 }
        case .schedule(let index):
            next.applyEyeShieldScheduleKind(index, fallbackManual: (desiredColor.kelvin, desiredColor.brightness))
            if onboardingStep == 1 && !next.hasCompletedOnboarding { onboardingStep = 2 }
        case .enforcement(let mode):
            if mode == .skippable && settings.parentLock.isEffectivelyActive {
                withParentAuth(reason: L10n.parentAuthModifyReason) { [weak self] in
                    guard let self = self else { return }
                    var updated = self.settings
                    updated.arbiterConfig.enforcementMode = mode
                    self.applySettings(updated)
                }
                return
            }
            next.arbiterConfig.enforcementMode = mode
        case .fullscreen(let policy):
            if policy != .overlayThrough && settings.parentLock.isEffectivelyActive {
                withParentAuth(reason: L10n.parentAuthModifyReason) { [weak self] in
                    guard let self = self else { return }
                    var updated = self.settings
                    updated.arbiterConfig.fullscreenPolicy = policy
                    self.applySettings(updated)
                }
                return
            }
            next.arbiterConfig.fullscreenPolicy = policy
        case .statusBar(let mode):
            next.statusBarMode = mode
        case .language(let language):
            next.language = language
        case .background(let style):
            next.breakBackgroundStyle = style
        case .onboardingStep(let step):
            onboardingStep = min(2, max(0, step))
        case .completeOnboarding:
            next.hasCompletedOnboarding = true
        case .revisitOnboarding:
            onboardingStep = 0
            next.hasCompletedOnboarding = false
        case .openPreferences:
            closePopover()
            if settings.parentLock.isEffectivelyActive && !preferencesUnlockedSession {
                withParentAuth(reason: L10n.parentAuthPreferencesReason) { [weak self] in
                    self?.preferencesUnlockedSession = true
                    self?.openPreferences()
                }
            } else {
                openPreferences()
            }
            return
        case .takeOver:
            if display?.nightShiftMonitor.setNightShiftEnabled(false) == true {
                next.yieldToNightShift = false
            } else {
                console?.report { L10n.nightShiftDisableFailed }
            }
        case .yield:
            next.yieldToNightShift = true
        case .resumeColor:
            emergency = false
            display?.resumeAfterEmergencyReset()
        case .breakNow:
            if !next.hasCompletedOnboarding && onboardingStep == 2 {
                next.hasCompletedOnboarding = true
                applySettings(next)
            }
            breakAction(.start)
            return
        case .pause:
            if case .pausedByUser = engine.phase {
                engine.resume()
            } else if settings.parentLock.isEffectivelyActive {
                withParentAuth(reason: L10n.parentAuthModifyReason) { [weak self] in
                    self?.engine.pause(durationSeconds: 3600)
                    self?.render()
                }
                return
            } else {
                engine.pause(durationSeconds: 3600)
            }
        case .quit:
            NSApp.terminate(nil)
            return
        }
        applySettings(next)
    }

    func applySettings(_ next: LumenSettings, calibrations: [UUID: DisplayCalibrationOffset]? = nil) {
        let previous = settings
        var updated = next
        if updated.parentLock.keepAliveOnForceQuit && !previous.parentLock.keepAliveOnForceQuit && !updated.launchAtLogin {
            updated.launchAtLogin = true
        }
        let previousKeepAlive = previous.launchAtLogin
            && previous.parentLock.isEffectivelyActive
            && previous.parentLock.keepAliveOnForceQuit
        let nextKeepAlive = updated.launchAtLogin
            && updated.parentLock.isEffectivelyActive
            && updated.parentLock.keepAliveOnForceQuit
        if updated.launchAtLogin != previous.launchAtLogin || nextKeepAlive != previousKeepAlive {
            do {
                try launchAgent.setEnabled(updated.launchAtLogin, keepAliveOnAbnormalExit: nextKeepAlive)
                preferencesWindowController?.reportStartup(nil)
            } catch {
                preferencesWindowController?.reportStartup(error)
            }
            updated.launchAtLogin = launchAgent.isEnabled
        }
        settings = updated
        solarLocation.setSavedCoordinates(updated.solarCoordinates)
        refreshLanguage(force: updated.language != previous.language)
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
        if smoke, let calibrations = calibrations { smokeCalibrations = calibrations }
        if let display = display, let calibrations = calibrations, display.calibrations != calibrations {
            display.calibrations = calibrations
            calibrationSave?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.saveCalibrations() }
            calibrationSave = work
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(300), execute: work)
        }
        if settings != previous {
            settingsSave?.cancel()
            if updated.customBreakImageFilename != previous.customBreakImageFilename {
                persistence?.saveSettings(updated)
                persistence?.flush()
                if updated.customBreakImageFilename == nil {
                    wallpaperStore.removeImage(filename: previous.customBreakImageFilename)
                }
            } else {
                scheduleSettingsSave()
            }
        }
        refreshPreferences()
        render()
    }

    private func scheduleSettingsSave() {
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.persistence?.saveSettings(self.settings)
        }
        settingsSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(300), execute: work)
    }

    @discardableResult
    private func refreshLanguage(force: Bool = false) -> Bool {
        let resolved = settings.language.resolved()
        guard force || L10n.current != resolved else { return false }
        L10n.current = resolved
        rebuildMainMenu()
        console?.relocalize()
        preferencesWindowController?.relocalize()
        capsule.relocalize()
        blink.relocalize()
        overlay.relocalize()
        return true
    }

    private func rebuildMainMenu() {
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
        _ = add(L10n.appName, [(L10n.quit, #selector(NSApplication.terminate(_:)), "q")])
        _ = add(L10n.edit, [
            (L10n.undo, Selector(("undo:")), "z"), (L10n.redo, Selector(("redo:")), "Z"),
            (L10n.cut, #selector(NSText.cut(_:)), "x"), (L10n.copy, #selector(NSText.copy(_:)), "c"),
            (L10n.paste, #selector(NSText.paste(_:)), "v"), (L10n.selectAll, #selector(NSText.selectAll(_:)), "a")
        ])
        let windows = add(L10n.window, [
            (L10n.closeWindow, #selector(NSWindow.performClose(_:)), "w"),
            (L10n.minimizeWindow, #selector(NSWindow.performMiniaturize(_:)), "m"),
            (L10n.zoomWindow, #selector(NSWindow.performZoom(_:)), ""),
            (L10n.bringAllToFront, #selector(NSApplication.arrangeInFront(_:)), "")
        ])
        NSApp.mainMenu = menu
        NSApp.windowsMenu = windows
        if let window = preferencesWindowController?.window, window.isVisible {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            window.makeKey()
        }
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
            let controller = PreferencesWindowController(dryDisplay: dryDisplay, configDirectory: persistence?.supportDirectory,
                                                         wallpaperStore: wallpaperStore, clock: clock,
                                                         solarLocation: solarLocation, smoke: smoke)
            controller.onChange = { [weak self] in self?.applySettings($0, calibrations: $1) }
            controller.onPickWallpaper = { [weak self] in self?.chooseWallpaper(fromBreak: false) }
            controller.onRemoveWallpaper = { [weak self] in self?.removeWallpaper() }
            controller.onRevisitOnboarding = { [weak self] in
                self?.command(.revisitOnboarding)
                self?.showPopover()
            }
            controller.onConfigurePin = { [weak self] window, completion in
                self?.parentLock.presentPinSetup(from: window, completion: completion)
            }
            controller.onClose = { [weak self] in
                self?.preferencesUnlockedSession = false
                self?.preferencesWindowController = nil
                DispatchQueue.main.async { reclaimFreedMemory() }
            }
            preferencesWindowController = controller
        }
        settings.launchAtLogin = launchAgent.isEnabled
        refreshPreferences()
        preferencesWindowController?.open()
    }

    private func refreshPreferences() {
        preferencesWindowController?.update(settings, calibrations: display?.calibrations ?? smokeCalibrations,
                                            manualColor: desiredColor)
    }

    private var maxScreenPixels: Int {
        NSScreen.screens.map { screen in
            Int(ceil(max(screen.frame.width, screen.frame.height) * screen.backingScaleFactor))
        }.max() ?? 1920
    }

    private var wallpaperRenderPixels: Int {
        // Core Animation can make its own upload copy of the decoded image.
        min(maxScreenPixels, 1280)
    }

    private func importWallpaper(_ url: URL) throws {
        let filename = try wallpaperStore.importImage(from: url, screenMaxPixelDimension: wallpaperRenderPixels)
        var next = settings
        next.customBreakImageFilename = filename
        next.breakBackgroundStyle = .customImage
        applySettings(next)
    }

    private func removeWallpaper() {
        var next = settings
        next.customBreakImageFilename = nil
        if next.breakBackgroundStyle == .customImage { next.breakBackgroundStyle = .dynamicSky }
        preferencesWindowController?.reportWallpaper(nil)
        applySettings(next)
    }

    private func chooseWallpaper(fromBreak: Bool) {
        guard wallpaperPicker == nil else { return }
        if fromBreak {
            guard case .onBreak(_, _, _, _, .skippable) = engine.phase else { return }
        }
        let panel = NSOpenPanel()
        panel.title = L10n.wallpaperPickerTitle
        panel.allowedContentTypes = [.image]
        panel.canChooseDirectories = false
        // The chooser must appear above any screen-saver-level break panels.
        if fromBreak { panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1) }
        wallpaperPicker = panel
        let completion: (NSApplication.ModalResponse) -> Void = { [weak self, weak panel] response in
            guard let self = self, let panel = panel else { return }
            self.wallpaperPicker = nil
            if response == .OK, let url = panel.url {
                do {
                    try self.importWallpaper(url)
                    self.preferencesWindowController?.reportWallpaper(nil)
                } catch {
                    if fromBreak { self.overlay.report { L10n.wallpaperImportFailed(error.localizedDescription) } }
                    else { self.preferencesWindowController?.reportWallpaper(error) }
                }
            }
            if fromBreak { self.overlay.restoreKeyboardFocus() }
        }
        if !fromBreak, let window = preferencesWindowController?.window {
            panel.beginSheetModal(for: window, completionHandler: completion)
        } else {
            NSApp.activate(ignoringOtherApps: true)
            panel.begin(completionHandler: completion)
        }
    }

    var preferencesCount: Int { preferencesWindowController == nil ? 0 : 1 }
    var sensorWhitelistCounts: (fullscreen: Int, color: Int) {
        (sensors.appContext.excludedFullscreenBundleIDs.count, sensors.appContext.excludedColorBundleIDs.count)
    }
    var engineSettings: (idle: IdleConfig, preBreak: Double, blink: BlinkConfig, arbiter: ArbiterConfig) {
        (engine.idleConfig, engine.preBreakDurationSeconds, engine.blinkConfig, engine.arbiterConfig)
    }
    var smokeFocusSeconds: Double { engine.focusRemainingSeconds }
    var smokeSettings: LumenSettings { settings }
    var smokeEffectiveMode: EyeShieldMode { effectiveEyeShieldConfig.mode }
    var smokeDisplayScale: Double? { smokeCalibrations.values.first?.brightnessScale }
    func smokeChangeTimeZone(_ timeZone: TimeZone) {
        smokeClock?.calendar.timeZone = timeZone
        NotificationCenter.default.post(name: .NSSystemTimeZoneDidChange, object: nil)
    }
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

    var smokeLanguage: AppLanguage { settings.language }
    var smokeStatusToolTip: String? { status.button?.toolTip }
    var smokeExpectedStatusToolTip: String { L10n.statusToolTip(StatusReading(engine: engine)) }
    var smokeOnboarding: (completed: Bool, visible: Bool, step: Int?) {
        (settings.hasCompletedOnboarding, console?.onboardingVisible == true, console?.onboardingStep)
    }
    var smokeOverlayPanelIDs: Set<ObjectIdentifier> { overlay.panelIDs }
    var smokeDisplayedBackground: BreakBackgroundStyle? { overlay.displayedBackground }
    var smokeOverlayLayoutIssues: [String] { overlay.smokeLayoutIssues() }
    func smokeSetOnboarding(completed: Bool) { command(completed ? .completeOnboarding : .revisitOnboarding) }
    var smokeConsole: PopoverViewController? { console }
    func smokeSelectLanguage(_ language: AppLanguage) { command(.language(language)) }
    func smokeSkipOnboarding() { console?.skipOnboarding() }
    func smokeSetBackground(_ style: BreakBackgroundStyle) { command(.background(style)) }
    func smokeImportWallpaper(url: URL) throws { try importWallpaper(url) }
    func cleanupSmokeWallpaper() {
        if let directory = smokeWallpaperDirectory { try? FileManager.default.removeItem(at: directory) }
    }

    func smokeSetEnforced() { command(.enforcement(.defaultEnforced)) }
    func smokeSetCornerHUD() { command(.fullscreen(.cornerHUDForExcluded)) }
    func smokePopover() { togglePopover() }
    func smokeFinish() { breakAction(.finish) }
    func smokeReset() { emergencyReset() }
    var smokeOverlaySystemLocked: Bool { overlay.isSystemPresentationLocked }
    var smokeKeepAliveEnabled: Bool { launchAgent.isKeepAliveEnabled }
    var smokeBlockedExitAttempts: Int { combinedStats.currentDay.blockedExitAttempts }
    func smokeSetParentAuthResult(_ result: Bool?) {
        parentLock.smokeAuthHandler = result.map { approved in { _ in approved } }
    }
    func smokeApplyParentLock(_ config: ParentLockConfig, launchAtLogin: Bool? = nil) {
        var next = settings
        next.parentLock = config
        if let launchAtLogin = launchAtLogin { next.launchAtLogin = launchAtLogin }
        applySettings(next)
    }
    func smokeAttemptTermination() -> Bool {
        if !settings.parentLock.isEffectivelyActive { return true }
        var approved = false
        parentLock.authenticate(reason: L10n.parentAuthQuitReason, config: settings.parentLock) { result in
            approved = result
            if !result { self.recordBlockedExitAttempt() }
        }
        return approved
    }
    func smokeAttemptPause() { command(.pause) }
    func smokeAttemptEscapeBreak() { breakAction(.escape(.infinity)) }
    var smokeStatus: (popover: Bool, capsule: Bool, blink: Bool, blinkWindows: Int, overlays: Int,
                      visibleOverlays: Int, key: Bool, completed: Int) {
        (popoverPanel?.isVisible == true, capsule.isShowing, blink.isShowing, blink.windowCount, overlay.windowCount,
         overlay.visibleCount, overlay.canReceiveEscape, engine.stats.currentDay.completedBreaks)
    }
}

private final class PopoverPanel: NSPanel {
    let console: PopoverViewController
    private weak var anchor: NSView?
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var resignObserver: NSObjectProtocol?
    var onDismiss: () -> Void = {}

    override var canBecomeKey: Bool { true }

    init(console: PopoverViewController, anchor: NSView) {
        self.console = console
        self.anchor = anchor
        super.init(contentRect: NSRect(origin: .zero, size: console.view.frame.size),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .popUpMenu
        collectionBehavior = [.transient, .ignoresCycle, .moveToActiveSpace]
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        contentView = console.view
    }

    func show(observeExternalDismissal: Bool) {
        updateSize(console.view.frame.size)
        makeKeyAndOrderFront(nil)
        makeKey()
        // Scripted smoke actions own panel dismissal, independently of desktop input.
        if observeExternalDismissal { installMonitors() }
    }

    func updateSize(_ size: NSSize) {
        guard size.width > 0, size.height > 0 else { return }
        let origin = targetOrigin(for: size)
        let target = NSRect(origin: origin, size: size)
        if frame != target { setFrame(target, display: isVisible) }
    }

    func dispose() {
        removeMonitors()
        orderOut(nil)
        contentView = nil
        close()
        reclaimFreedMemory()
    }

    private func targetOrigin(for size: NSSize) -> NSPoint {
        guard let anchor = anchor, let buttonWindow = anchor.window else {
            let visible = primaryScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
            return NSPoint(x: visible.maxX - size.width - 12, y: visible.maxY - size.height - 6)
        }
        let rect = buttonWindow.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let screenFrame = buttonWindow.screen?.visibleFrame ?? primaryScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let x = min(max(screenFrame.minX + 8, rect.midX - size.width / 2), screenFrame.maxX - size.width - 8)
        let y = max(screenFrame.minY + 8, rect.minY - size.height - 4)
        return NSPoint(x: floor(x), y: floor(y))
    }

    private func installMonitors() {
        removeMonitors()
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.onDismiss()
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            guard let self = self else { return event }
            if event.type == .keyDown, event.keyCode == 53 {
                self.onDismiss()
                return nil
            }
            if event.type == .leftMouseDown || event.type == .rightMouseDown {
                if let eventWindow = event.window, eventWindow !== self, eventWindow !== self.anchor?.window,
                   eventWindow.level.rawValue < self.level.rawValue {
                    self.onDismiss()
                }
            }
            return event
        }
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.onDismiss()
        }
    }

    private func removeMonitors() {
        if let monitor = globalMonitor { NSEvent.removeMonitor(monitor); globalMonitor = nil }
        if let monitor = localMonitor { NSEvent.removeMonitor(monitor); localMonitor = nil }
        if let observer = resignObserver { NotificationCenter.default.removeObserver(observer); resignObserver = nil }
    }

    deinit {
        removeMonitors()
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

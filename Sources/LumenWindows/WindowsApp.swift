import Foundation
import LumenCore
import LumenWindowsImages
import LumenWindowsSystem
import WinSDK

let trayWindowClass = "LumenRest.Tray"
let restWindowClass = "LumenRest.Rest"
let trayMessage = UInt32(WM_APP) + 1
let reopenMessage = UInt32(WM_APP) + 2
let resetHotkey: Int32 = 1
private let defaultColorExclusions: Set<String> = [
    "photoshop.exe", "lightroom.exe", "lightroomclassic.exe", "resolve.exe"
]

// With TPM_RETURNCMD the native return value is a command ID. WinSDK imports
// TrackPopupMenu as Bool, so call its original 32-bit ABI to preserve that ID.
private func trackPopupMenuCommand(_ menu: HMENU, _ flags: UINT, _ x: Int32, _ y: Int32,
                                  _ reserved: Int32, _ owner: HWND, _ bounds: UnsafePointer<RECT>?) -> Int32 {
    typealias Native = @convention(c) (HMENU?, UINT, Int32, Int32, Int32, HWND?, UnsafePointer<RECT>?) -> Int32
    guard let user32 = wide("user32.dll", GetModuleHandleW),
          let entry = GetProcAddress(user32, "TrackPopupMenu") else { return 0 }
    return unsafeBitCast(entry, to: Native.self)(menu, flags, x, y, reserved, owner, bounds)
}

final class WindowsApp {
    let clock: SessionClock
    let rest: RestWindows
    private let store: SessionStore
    private let launchSmoke: Bool
    private let parentPIN = WindowsParentPIN()
    private let crashRestartEligibleAt: Double
    private var crashRestartRegistered = false
    private var crashRestartFailed = false
    private var protectedBreakStage = 0
    private var breakGeneration = 0
    private let sensors = WindowsSensors()
    private let meetingSensor = WindowsMeetingSensor()
    private let nightLight = WindowsNightLight()
    private var nightLightActive: Bool?
    private let eyeShield = WindowsEyeShield()
    private let engine: FocusEngine
    private let previousStats: StatsStore?
    private var canSaveStats = true
    private var canEditSettings = true
    private var settings: LumenSettings
    private let instance: HINSTANCE
    private lazy var preferencesWindow = WindowsPreferences(instance: instance)
    private var window: HWND?
    private var notifications: SessionNotifications?
    private var rawInputAvailable = false
    private var hotkeyRegistered = false
    private var trayAdded = false
    private var promptedOnboarding = false
    private var tooltip = ""
    private var iconProgress: Int?
    private var trayIcon: HICON?
    private var lastStatsSave = 0.0
    private var savedStats: StatsStore?
    private var sleeping = false
    private var locked = false
    private var disconnected = false
    private var meeting = false
    private var colorReset = false
    private let solarLocation = WindowsSolarLocation()
    private var solarSource = WindowsSolarLocation.Source.disabled
    private var solarTimes: (sunrise: Int, sunset: Int)?
    private var displayRefreshAt: Double?
    private var menuOpen = false
    private var lastEscape = -Double.infinity
    private var snapshot = SensorSnapshot()
    private var notice: (message: String, expires: Double)?
    private var storageIssue: String?
    private(set) var taskbarCreated: UInt32 = 0

    private var suspended: Bool { sleeping || locked || disconnected }
    private var zh: Bool { settings.language.resolved() == .zhHans }

    init(instance: HINSTANCE, launchSmoke: Bool = false) {
        let clock = SessionClock()
        self.clock = clock
        self.instance = instance
        self.launchSmoke = launchSmoke
        crashRestartEligibleAt = CommandLine.arguments.contains("--crash-restarted")
            ? clock.monotonicSeconds + 300 : -.infinity
        if launchSmoke {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("LumenRest-Smoke-\(UUID().uuidString)", isDirectory: true)
            store = SessionStore(directory: directory)
        } else {
            store = SessionStore()
        }
        var loaded = LumenSettings()
        var problem: String?
        var validSettings = true
        do { loaded = try store.loadSettings() }
        catch {
            validSettings = false
            problem = "Unable to read settings.json."
        }
        var history: StatsStore?
        var validStats = true
        do { history = try store.loadStats() }
        catch {
            validStats = false
            problem = "Unable to read stats.json."
        }
        settings = loaded
        previousStats = history
        canSaveStats = validStats
        canEditSettings = validSettings
        storageIssue = problem
        engine = FocusEngine(clock: clock, preset: loaded.preset, blinkConfig: loaded.blinkConfig,
                             idleConfig: loaded.idleConfig, arbiterConfig: loaded.arbiterConfig,
                             preBreakDurationSeconds: loaded.preBreakDurationSeconds)
        rest = RestWindows(instance: instance)
        rest.onAction = { [weak self] action, duration in self?.handle(action, held: duration) }
    }

    func start() -> Bool {
        guard registerWindowClass(trayWindowClass, instance: instance, procedure: trayProcedure),
              registerWindowClass(restWindowClass, instance: instance, procedure: restProcedure)
        else { return false }
        taskbarCreated = wide("TaskbarCreated", RegisterWindowMessageW)
        window = wide(trayWindowClass) {
            CreateWindowExW(DWORD(WS_EX_TOOLWINDOW), $0, nil, DWORD(WS_POPUP),
                            0, 0, 0, 0, nil, nil, instance, nil)
        }
        guard let window = window else { return false }
        if launchSmoke {
            guard SetTimer(window, 1, 250, nil) != 0,
                  let rawIcon = lumen_windows_create_tray_icon(0.5),
                  let icon = HICON(bitPattern: Int(bitPattern: rawIcon)) else { return false }
            return DestroyIcon(icon) && lumen_windows_pin_smoke(UnsafeMutableRawPointer(window))
                && preferencesWindow.runSmoke(owner: window)
        }
        updateSolarLocation()
        do { eyeShield.calibrations = try store.loadDisplayCalibrations() }
        catch { storageIssue = tr("Could not read display calibration", "无法读取屏幕校准") }
        notifications = SessionNotifications(window: window)
        rawInputAvailable = sensors.registerKeyboard(window: window)
        configureHotkey()
        guard SetTimer(window, 1, 250, nil) != 0 else { return false }
        tick()
        return true
    }

    func stop() {
        parentPIN.cancel()
        if crashRestartRegistered {
            _ = lumen_windows_set_crash_restart(false)
            crashRestartRegistered = false
        }
        solarLocation.configure(enabled: false, manual: nil, allowIP: false, now: 0)
        if !launchSmoke { preferencesWindow.close() }
        eyeShield.restore()
        rest.close()
        if !launchSmoke { saveStats() }
        guard let window = window else { return }
        notifications = nil
        if hotkeyRegistered { UnregisterHotKey(window, resetHotkey) }
        KillTimer(window, 1)
        if trayAdded {
            var data = trayData(window)
            Shell_NotifyIconW(DWORD(NIM_DELETE), &data)
        }
        if let trayIcon = trayIcon { DestroyIcon(trayIcon) }
        trayIcon = nil
        iconProgress = nil
        self.window = nil
        DestroyWindow(window)
    }

    func tick() {
        let now = clock.monotonicSeconds
        updateCrashRestart(at: now)
        if !suspended {
            let mediaCaptureActive = meetingSensor.isMeetingCaptureActive(at: now)
            snapshot = sensors.sample(settings: settings, meeting: meeting || mediaCaptureActive, now: now)
            engine.tick(idleSeconds: sensors.idleSeconds(), sensorSnapshot: snapshot)
            rest.checkPress(now: now)
        }
        if now - lastStatsSave >= 30 {
            lastStatsSave = now
            saveStats()
        }
        let refreshDisplays = displayRefreshAt.map { now >= $0 } ?? false
        if refreshDisplays { displayRefreshAt = nil }
        render(rebuild: refreshDisplays)
    }

    func lifecycle(sleeping: Bool? = nil, locked: Bool? = nil, disconnected: Bool? = nil) {
        let wasSuspended = suspended
        self.sleeping = sleeping ?? self.sleeping
        self.locked = locked ?? self.locked
        self.disconnected = disconnected ?? self.disconnected
        guard wasSuspended != suspended else { return }
        sensors.clearKeyboard()
        lastEscape = -.infinity
        if suspended {
            parentPIN.cancel()
            engine.handleSystemLockOrSleep()
            saveStats()
        } else {
            engine.handleSystemUnlockOrWake()
            displayChanged()
        }
        render()
    }

    func keyboard(_ parameter: LPARAM) {
        guard !suspended else { return }
        let now = clock.monotonicSeconds
        guard sensors.receiveKeyboard(parameter, at: now), !menuOpen,
              case .onBreak(_, _, _, _, .skippable) = engine.phase, !parentPIN.prompting else { return }
        if rest.interactivePanelIsCloaked {
            lastEscape = -.infinity
            return
        }
        if now - lastEscape <= 0.5 {
            handle(.skip)
        } else {
            lastEscape = now
        }
    }

    func reset(suspendColor: Bool = false) {
        if suspendColor {
            parentPIN.cancel()
            colorReset = true
        }
        engine.reset()
        lastEscape = -.infinity
        render()
    }

    func restoreTray() {
        trayAdded = false
        updateTray()
    }

    func displayChanged() {
        eyeShield.restore()
        displayRefreshAt = clock.monotonicSeconds + 0.5
    }

    private func configureHotkey() {
        guard let window = window else { return }
        if hotkeyRegistered { UnregisterHotKey(window, resetHotkey) }
        hotkeyRegistered = settings.globalResetHotkeyEnabled &&
            RegisterHotKey(window, resetHotkey, UINT(MOD_CONTROL | MOD_ALT | MOD_SHIFT | MOD_NOREPEAT), 0x52)
    }

    private func saveStats() {
        guard canSaveStats, engine.stats != savedStats else { return }
        do {
            try store.saveStats(mergedStats(previous: previousStats, session: engine.stats))
            savedStats = engine.stats
        } catch {
            storageIssue = tr("Could not save statistics", "无法保存统计")
        }
    }

    private func tr(_ english: String, _ chinese: String) -> String { zh ? chinese : english }

    private func report(_ message: String) {
        notice = (message, clock.monotonicSeconds + 3)
        render()
    }

    private func handle(_ action: RestAction, held: Double = 0) {
        guard !suspended else { return }
        switch action {
        case .skip, .finish, .snoozeMinute, .snoozeFive:
            let generation = breakGeneration
            guard authorizeProtectedAction(), generation == breakGeneration, !suspended else { return }
        case .start, .lock, .escape:
            break
        }
        switch action {
        case .start:
            if case .onBreak = engine.phase { return }
            if case .preBreak(let kind, _, _) = engine.phase { engine.startBreakNow(kind: kind) }
            else { engine.startBreakNow() }
            engine.handleSystemUnlockOrWake()
        case .snoozeMinute, .snoozeFive:
            guard engine.snoozeBreak(seconds: action == .snoozeMinute ? 60 : 300) else {
                report(tr("Deferral limit reached", "已达到延后上限")); return
            }
            engine.handleSystemUnlockOrWake()
        case .skip:
            guard engine.skipBreak() else {
                report(tr("This break cannot be skipped", "本次休息不可跳过")); return
            }
            engine.handleSystemUnlockOrWake()
        case .finish:
            clock.finishBreak(in: engine, snapshot: snapshot)
        case .lock:
            if !LockWorkStation() { report(tr("Unable to lock Windows", "无法锁定 Windows")) }
        case .escape:
            parentPIN.cancel()
            guard engine.emergencyEscapeBreak(heldSeconds: held) else { return }
            engine.handleSystemUnlockOrWake()
        }
        lastEscape = -.infinity
        notice = nil
        render()
    }

    private var activeNotice: String? {
        guard let notice = notice, notice.expires > clock.monotonicSeconds else { return nil }
        return notice.message
    }

    private var status: String {
        if suspended { return tr("Session inactive", "会话未启用") }
        switch engine.phase {
        case .idleWaitingFirstActivity: return tr("Waiting for activity", "等待键鼠活动")
        case .focusing: return tr("Focus remaining ", "专注剩余 ") + countdown(engine.focusRemainingSeconds)
        case .awayPaused: return tr("Away · timer paused", "离开 · 计时暂停")
        case .preBreak(_, let remaining, _): return tr("Rest starts in ", "即将休息 ") + countdown(remaining)
        case .onBreak(_, let remaining, _, _, _): return tr("Rest remaining ", "休息剩余 ") + countdown(remaining)
        case .meetingSuspended: return tr("Meeting deferral", "会议暂缓")
        case .pausedByUser(let until):
            guard let until = until else { return tr("Paused", "已暂停") }
            return tr("Paused · ", "已暂停 · ") + countdown(until - clock.monotonicSeconds)
        }
    }

    private func render(rebuild: Bool = false) {
        let stage: Int
        switch engine.phase {
        case .preBreak: stage = 1
        case .onBreak: stage = 2
        default: stage = 0
        }
        if stage != protectedBreakStage {
            protectedBreakStage = stage
            breakGeneration += 1
        }
        updateSolarSchedule()
        updateEyeShield(rebuild: rebuild)
        updateTray()
        guard !suspended else { rest.close(); return }
        let content: RestContent?
        switch engine.phase {
        case let .preBreak(kind, _, presentation):
            var actions: [(RestAction, String)] = [
                (.start, tr("Rest now", "立即休息")),
                (.snoozeMinute, tr("+1 min", "延后 1 分钟")),
                (.snoozeFive, tr("+5 min", "延后 5 分钟"))
            ]
            if settings.arbiterConfig.enforcementMode == .skippable {
                actions.append((.skip, tr("Skip", "跳过")))
            }
            let detail = kind == .long ? tr("Get ready to stand up", "准备起身活动") :
                tr("Get ready to look away", "准备远眺")
            content = RestContent(layout: .capsule, title: status, detail: activeNotice ?? detail,
                                  urgent: presentation == .urgentFullOverlay, actions: actions)

        case let .onBreak(kind, remaining, total, presentation, controls):
            var actions: [(RestAction, String)]
            var hold: Double?
            switch controls {
            case .skippable:
                actions = [(.snoozeMinute, tr("+1 min", "延后 1 分钟")), (.skip, tr("Skip", "跳过")),
                           (.finish, tr("Finish early", "提前结束"))]
            case .enforced(let duration):
                hold = duration
                actions = [(.escape, tr("Hold \(Int(min(duration.rounded(.up), 999)))s to exit",
                                       "长按 \(Int(min(duration.rounded(.up), 999))) 秒退出"))]
            }
            if kind == .long { actions.append((.lock, tr("Lock screen", "锁屏"))) }
            let title = kind == .long ? tr("Stand up and stretch", "起身活动一下") :
                tr("Look at something far away", "将目光投向远方")
            var detail = countdown(remaining)
            var breathExpansion: Double?
            if presentation != .cornerHUD {
                detail += "   ·   " + DateFormatter.localizedString(from: clock.currentDate, dateStyle: .none, timeStyle: .short)
                if kind == .long {
                    let cycle = max(0, total - remaining).truncatingRemainder(dividingBy: 10)
                    let inhale = cycle < 4
                    let expansion = inhale ? cycle / 4 : (10 - cycle) / 6
                    breathExpansion = expansion * expansion * (3 - 2 * expansion)
                    detail += "   ·   " + (inhale ? tr("Breathe in", "吸气") : tr("Breathe out", "呼气"))
                }
            }
            let full = presentation != .cornerHUD
            let backdrop = full ? settings.breakBackgroundStyle : .dynamicSky
            content = RestContent(layout: full ? .full : .corner,
                                  title: title, detail: activeNotice ?? detail,
                                  urgent: presentation == .urgentFullOverlay, holdSeconds: hold, actions: actions,
                                  backdrop: backdrop, backdropPath: full ? customBackdropPath : nil,
                                  breathExpansion: breathExpansion,
                                  backgroundMotion: full && settings.windowsBreakBackgroundMotionEnabled
                                      && backdrop.supportsWindowsBackgroundMotion,
                                  chineseLabels: zh)

        default:
            lastEscape = -.infinity
            content = engine.isBlinkPromptActive
                ? RestContent(layout: .blink, title: tr("Blink gently", "轻轻眨眼"), detail: "")
                : nil
        }
        rest.show(content, rebuild: rebuild)
    }

    private func updateEyeShield(rebuild: Bool) {
        if suspended || colorReset || displayRefreshAt != nil {
            eyeShield.restore()
            return
        }
        switch engine.phase {
        case .preBreak, .onBreak:
            eyeShield.restore()
            return
        default:
            break
        }
        if let foreground = GetForegroundWindow(),
           let name = sensors.executableName(of: foreground),
           defaultColorExclusions.contains(name.lowercased()) ||
               settings.excludedColorBundleIDs.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
            eyeShield.restore()
            return
        }
        nightLightActive = settings.eyeShieldConfig.isEnabled ? nightLight.isActive(at: clock.monotonicSeconds) : nil
        if nightLightActive == true && settings.yieldToNightShift {
            eyeShield.restore()
            return
        }
        if rebuild { eyeShield.restore() }
        let date = clock.currentDate
        let calendar = clock.calendar
        let model = EyeShieldModel(config: effectiveEyeShieldConfig())
        eyeShield.apply(model.evaluate(at: date, calendar: calendar))
    }

    private var usesSolarSchedule: Bool {
        guard case .scheduled = settings.eyeShieldConfig.mode else { return false }
        return settings.useSolarSchedule == true
    }

    private func updateSolarLocation() {
        solarLocation.configure(enabled: !launchSmoke && usesSolarSchedule && settings.eyeShieldConfig.isEnabled,
                                manual: settings.solarCoordinates, allowIP: settings.windowsSolarIPFallbackEnabled,
                                now: clock.monotonicSeconds)
    }

    private func updateSolarSchedule() {
        (solarTimes, solarSource) = solarLocation.resolve(at: clock.currentDate, calendar: clock.calendar,
                                                           now: clock.monotonicSeconds, active: !suspended)
        if preferencesWindow.isOpen {
            preferencesWindow.updateSolarSource(solarSource.label(in: settings.language.resolved()))
        }
    }

    private func effectiveEyeShieldConfig() -> EyeShieldConfig {
        var config = settings.eyeShieldConfig
        if let times = solarTimes, usesSolarSchedule, config.isEnabled {
            var schedule = settings.timedSchedule
            schedule.nightStartMinute = times.sunset
            schedule.nightEndMinute = times.sunrise
            config.mode = schedule.mode
        }
        return config
    }

    private func trayData(_ owner: HWND) -> NOTIFYICONDATAW {
        var data = NOTIFYICONDATAW()
        data.cbSize = DWORD(MemoryLayout<NOTIFYICONDATAW>.size)
        data.hWnd = owner
        data.uID = 1
        return data
    }

    private func updateTray() {
        guard let window = window else { return }
        let text = settings.statusBarMode == .ringAndCountdown ? "LumenRest · " + status : "LumenRest"
        let progress: Int
        if settings.statusBarMode == .iconOnly {
            progress = -1
        } else if case .onBreak(_, let remaining, let total, _, _) = engine.phase {
            progress = progressStep(1 - remaining / max(1, total))
        } else {
            progress = progressStep(1 - engine.focusRemainingSeconds / settings.preset.focusSeconds)
        }
        guard !trayAdded || text != tooltip || progress != iconProgress else { return }
        if progress != iconProgress {
            if let trayIcon = trayIcon { DestroyIcon(trayIcon) }
            trayIcon = lumen_windows_create_tray_icon(Double(progress) / 20)
                .flatMap { HICON(bitPattern: Int(bitPattern: $0)) }
            iconProgress = progress
        }
        var data = trayData(window)
        data.uCallbackMessage = trayMessage
        data.uFlags = UINT(NIF_ICON | NIF_MESSAGE | NIF_TIP | NIF_SHOWTIP)
        // IDI_APPLICATION is a MAKEINTRESOURCE pointer macro.
        data.hIcon = trayIcon ?? LoadIconW(nil, UnsafePointer<WCHAR>(bitPattern: 32512))
        let tip = Array(text.utf16.prefix(127))
        withUnsafeMutableBytes(of: &data.szTip) { bytes in
            let units = bytes.bindMemory(to: WCHAR.self)
            for (index, unit) in tip.enumerated() { units[index] = unit }
        }
        if trayAdded {
            trayAdded = Shell_NotifyIconW(DWORD(NIM_MODIFY), &data)
        } else {
            trayAdded = Shell_NotifyIconW(DWORD(NIM_ADD), &data)
            if trayAdded {
                data.uVersion = UINT(NOTIFYICON_VERSION_4)
                _ = Shell_NotifyIconW(DWORD(NIM_SETVERSION), &data)
            }
        }
        if trayAdded {
            tooltip = text
            showOnboardingNotice(on: window)
        }
    }

    private func progressStep(_ progress: Double) -> Int {
        guard progress.isFinite else { return 0 }
        return Int((min(1, max(0, progress)) * 20).rounded(.down))
    }

    private func showOnboardingNotice(on window: HWND) {
        guard !settings.hasCompletedOnboarding, !promptedOnboarding else { return }
        var data = trayData(window)
        data.uFlags = UINT(NIF_INFO)
        data.dwInfoFlags = DWORD(NIIF_INFO)
        withUnsafeMutableBytes(of: &data.szInfoTitle) { bytes in
            let units = bytes.bindMemory(to: WCHAR.self)
            for (index, unit) in "LumenRest".utf16.enumerated() { units[index] = unit }
        }
        let message = tr("Open the LumenRest tray icon to choose a rest rhythm and configure the eye shield.",
                         "点击通知区域的 LumenRest 图标，可以选择休息节律并设置护眼滤镜。")
        withUnsafeMutableBytes(of: &data.szInfo) { bytes in
            let units = bytes.bindMemory(to: WCHAR.self)
            for (index, unit) in message.utf16.prefix(units.count - 1).enumerated() { units[index] = unit }
        }
        promptedOnboarding = Shell_NotifyIconW(DWORD(NIM_MODIFY), &data)
    }

    func reopen() {
        var point = POINT()
        if GetCursorPos(&point) { showMenu(at: point) }
    }

    func processPreferencesMessage(_ message: inout MSG) -> Bool {
        preferencesWindow.processMessage(&message)
    }

    private func showPreferences(guidedSetup: Bool = false) {
        guard canEditSettings, preferencesWindow.isOpen || authorizeProtectedAction() else { return }
        if case .onBreak = engine.phase { return }
        let original = settings
        var draft = original
        draft.launchAtLogin = WindowsStartup.isEnabled
        let opened = preferencesWindow.show(settings: draft, owner: window, guidedSetup: guidedSetup) { [weak self] updated in
            guard let self = self else { return }
            if case .onBreak = self.engine.phase {
                throw self.settingsError(self.tr("Save these settings after the current break.",
                                                 "请在本次休息结束后保存设置。"))
            }
            guard self.settings == original else {
                throw self.settingsError(self.tr("Settings changed in the tray. Reopen this window to edit the latest values.",
                                                 "托盘设置已更改，请重新打开此窗口编辑最新设置。"))
            }
            try self.commitSettings(updated)
        }
        if opened { preferencesWindow.updateSolarSource(solarSource.label(in: settings.language.resolved())) }
        else { report(tr("Could not open settings", "无法打开设置窗口")) }
    }

    func trayEvent(_ location: WPARAM, _ parameter: LPARAM) {
        guard !menuOpen else { return }
        switch UInt32(UInt16(truncatingIfNeeded: parameter)) {
        case UInt32(WM_CONTEXTMENU), UInt32(WM_USER), UInt32(WM_USER) + 1: // NIN_SELECT / NIN_KEYSELECT
            var point = mousePoint(LPARAM(truncatingIfNeeded: location))
            if point.x == -1 && point.y == -1 { GetCursorPos(&point) }
            showMenu(at: point)
        case UInt32(WM_USER) + 5: // NIN_BALLOONUSERCLICK
            reopen()
        case UInt32(WM_LBUTTONUP), UInt32(WM_RBUTTONUP):
            // Version 4 uses the events above. This also handles older shells.
            if parameter == LPARAM(WM_LBUTTONUP) || parameter == LPARAM(WM_RBUTTONUP) {
                var point = POINT()
                if GetCursorPos(&point) { showMenu(at: point) }
            }
        default: break
        }
    }

    func showMenu(at point: POINT) {
        guard !menuOpen, !parentPIN.prompting, let window = window, let menu = CreatePopupMenu() else { return }
        menuOpen = true
        defer {
            menuOpen = false
            DestroyMenu(menu)
            _ = PostMessageW(window, UINT(WM_NULL), 0, 0)
        }
        var commands: [() -> Void] = []
        var protectedMenus: Set<HMENU> = []
        func item(_ parent: HMENU, _ label: String, enabled: Bool = true, checked: Bool = false, pinRequired: Bool = false,
                  action: (() -> Void)? = nil) {
            let flags = UINT(MF_STRING) | (enabled && action != nil ? 0 : UINT(MF_GRAYED))
                | (checked ? UINT(MF_CHECKED) : 0)
            let id = action == nil ? 0 : commands.count + 1
            if let action = action {
                let requiresAuth = pinRequired || protectedMenus.contains(parent)
                commands.append { [weak self] in
                    guard let self = self else { return }
                    let generation = self.breakGeneration
                    if requiresAuth && (!self.authorizeProtectedAction() || generation != self.breakGeneration) { return }
                    action()
                }
            }
            _ = wide(label) { AppendMenuW(parent, flags, UINT_PTR(id), $0) }
        }
        func submenu(_ label: String, parent: HMENU? = nil, pinRequired: Bool = false) -> HMENU? {
            guard let child = CreatePopupMenu() else { return nil }
            let result = wide(label) { AppendMenuW(parent ?? menu, UINT(MF_POPUP), UINT_PTR(UInt(bitPattern: child)), $0) }
            guard result else { DestroyMenu(child); return nil }
            if pinRequired || protectedMenus.contains(parent ?? menu) { protectedMenus.insert(child) }
            return child
        }

        item(menu, status)
        if let notice = activeNotice { item(menu, notice) }
        if !settings.hasCompletedOnboarding {
            item(menu, tr("Get started", "开始使用"), enabled: canEditSettings) {
                self.showPreferences(guidedSetup: true)
            }
        }
        let totals = mergedStats(previous: previousStats, session: engine.stats).currentDay
        item(menu, tr("Today · \(countdown(totals.totalFocusSeconds)) focus · \(totals.completedBreaks) rests · \(totals.naturalBreaks) away",
                      "今日 · 专注 \(countdown(totals.totalFocusSeconds)) · 休息 \(totals.completedBreaks) 次 · 离开 \(totals.naturalBreaks) 次"))
        if let issue = storageIssue { item(menu, issue) }
        if settings.eyeShieldConfig.isEnabled && nightLightActive == true {
            item(menu, settings.yieldToNightShift
                 ? tr("Eye shield paused for Windows Night light", "已为 Windows 夜间模式暂停护眼滤镜")
                 : tr("Windows Night light is also active", "Windows 夜间模式也在运行"))
        }
        switch eyeShield.status {
        case .unavailable:
            item(menu, tr("Eye shield unavailable", "护眼滤镜不可用"))
        case .dimmingOnly:
            item(menu, tr("Dimming only · color adjustment unavailable", "仅软件暗化 · 色温调节不可用"))
        case .applied(_, let skipped) where skipped > 0:
            item(menu, tr("Eye shield unavailable on \(skipped) display(s)", "有 \(skipped) 块屏幕无法应用护眼滤镜"))
        default:
            break
        }
        if crashRestartFailed {
            item(menu, tr("Windows crash restart registration could not be changed", "无法修改 Windows 崩溃重启注册"))
        }
        if !rawInputAvailable { item(menu, tr("Keyboard timing unavailable", "键盘计时不可用")) }
        if notifications == nil { item(menu, tr("Lock notifications unavailable", "锁屏通知不可用")) }
        if settings.globalResetHotkeyEnabled && !hotkeyRegistered {
            item(menu, tr("Reset hotkey unavailable", "复位快捷键不可用"))
        }
        AppendMenuW(menu, UINT(MF_SEPARATOR), 0, nil)
        var resting = false
        if case .onBreak = engine.phase { resting = true }
        let availableRestActions = rest.trayActions
        if availableRestActions.isEmpty {
            item(menu, tr("Rest now", "立即休息"), enabled: !suspended && !resting) { self.handle(.start) }
        } else {
            for (action, label) in availableRestActions {
                item(menu, label, enabled: !suspended) {
                    guard self.rest.trayActions.contains(where: { $0.0 == action }) else { return }
                    self.handle(action)
                }
            }
        }
        if case .pausedByUser = engine.phase {
            item(menu, tr("Resume", "继续"), enabled: !suspended) {
                self.engine.resume()
                self.render()
            }
        } else {
            item(menu, tr("Pause for one hour", "暂停一小时"), enabled: !suspended && !resting, pinRequired: true) {
                self.engine.pause(durationSeconds: 3600)
                self.render()
            }
        }
        item(menu, tr("Meeting mode", "会议模式"), enabled: !suspended, checked: meeting, pinRequired: true) {
            self.meeting.toggle()
            self.tick()
        }
        item(menu, tr("Open preferences", "打开偏好设置"), enabled: canEditSettings && !resting) {
            self.showPreferences()
        }
        if let preferences = submenu(tr("Settings", "设置"), pinRequired: true) {
            let editable = canEditSettings && !resting && !preferencesWindow.isOpen
            item(preferences, tr("Eye shield", "护眼滤镜"), enabled: editable,
                 checked: settings.eyeShieldConfig.isEnabled && !colorReset) {
                let activate = self.colorReset || !self.settings.eyeShieldConfig.isEnabled
                self.colorReset = false
                self.changeSettings { $0.eyeShieldConfig.isEnabled = activate }
                self.render()
            }
            if let color = submenu(tr("Color and brightness", "色温与亮度"), parent: preferences) {
                var displayConfig = effectiveEyeShieldConfig()
                displayConfig.isEnabled = true
                if case .manual = displayConfig.mode { displayConfig.darkRoomCouplingEnabled = false }
                let reading = EyeShieldModel(config: displayConfig)
                    .evaluate(at: clock.currentDate, calendar: clock.calendar)
                item(color, "\(reading.kelvin) K · \(Int((reading.brightness * 100).rounded()))%")
                let manual: Bool
                let scheduled: Bool
                switch settings.eyeShieldConfig.mode {
                case .manual: (manual, scheduled) = (true, false)
                case .scheduled: (manual, scheduled) = (false, true)
                case .wakeUpAnchor: (manual, scheduled) = (false, false)
                }
                item(color, tr("Manual", "手动固定"), enabled: editable, checked: manual) {
                    self.changeSettings {
                        $0.applyEyeShieldScheduleKind(2, fallbackManual: (reading.kelvin, reading.brightness))
                    }
                }
                item(color, tr("Scheduled", "日间／夜间定时"), enabled: editable, checked: scheduled && !usesSolarSchedule) {
                    self.changeSettings {
                        $0.applyEyeShieldScheduleKind(1, fallbackManual: (reading.kelvin, reading.brightness))
                    }
                }
                item(color, tr("Sunrise and sunset", "日出与日落"), enabled: editable, checked: usesSolarSchedule) {
                    self.changeSettings {
                        $0.applyEyeShieldScheduleKind(3, fallbackManual: (reading.kelvin, reading.brightness))
                    }
                }
                if usesSolarSchedule && settings.eyeShieldConfig.isEnabled {
                    item(color, solarSource.label(in: settings.language.resolved()))
                }
                item(color, tr("Wake-up anchor", "起床时间锚定"), enabled: editable, checked: !manual && !scheduled) {
                    self.changeSettings {
                        $0.applyEyeShieldScheduleKind(0, fallbackManual: (reading.kelvin, reading.brightness))
                    }
                }
                if let temperature = submenu(tr("Color temperature", "色温"), parent: color) {
                    for kelvin in [6500, 5500, 4500, 3500, 2700, 2200, 1900] {
                        item(temperature, "\(kelvin) K", enabled: editable, checked: manual && kelvin == reading.kelvin) {
                            self.changeSettings {
                                $0.applyEyeShieldScheduleKind(2, fallbackManual: (kelvin, reading.brightness))
                            }
                        }
                    }
                }
                if let brightness = submenu(tr("Software brightness", "软件亮度"), parent: color) {
                    for percent in [100, 90, 80, 70, 60, 50, 40, 35] {
                        let value = Double(percent) / 100
                        item(brightness, "\(percent)%", enabled: editable,
                             checked: manual && abs(reading.brightness - value) < 0.001) {
                            self.changeSettings {
                                $0.applyEyeShieldScheduleKind(2, fallbackManual: (reading.kelvin, value))
                            }
                        }
                    }
                }
                item(color, tr("Dark room coupling", "暗室双低联动"), enabled: editable,
                     checked: settings.eyeShieldConfig.darkRoomCouplingEnabled) {
                    self.changeSettings { $0.eyeShieldConfig.darkRoomCouplingEnabled.toggle() }
                }
                item(color, tr("Windows Night light settings", "Windows 夜间模式设置")) {
                    let result = wide("open") { verb in
                        wide("ms-settings:nightlight") {
                            ShellExecuteW(window, verb, $0, nil, nil, SW_SHOWNORMAL)
                        }
                    }
                    if Int(bitPattern: result) <= 32 {
                        self.report(self.tr("Could not open Night light settings", "无法打开夜间模式设置"))
                    }
                }
                item(color, tr("Yield to Windows Night light", "自动避让 Windows 夜间模式"), enabled: editable,
                     checked: settings.yieldToNightShift) {
                    self.changeSettings { $0.yieldToNightShift.toggle() }
                }
                if let calibration = submenu(tr("Display calibration", "屏幕校准"), parent: color) {
                    for display in activeDisplays() {
                        guard let identity = displayIdentity(display.monitor),
                              let monitor = submenu(identity.label, parent: calibration) else { continue }
                        let offset = eyeShield.calibrations[identity.key] ?? WindowsDisplayCalibration()
                        if let temperature = submenu(tr("Temperature offset", "色温偏移"), parent: monitor) {
                            for value in [-1000, -500, -250, 0, 250, 500, 1000] {
                                item(temperature, "\(value) K", enabled: editable, checked: offset.kelvinOffset == value) {
                                    self.calibrate(identity.key) { $0.kelvinOffset = value }
                                }
                            }
                        }
                        if let brightness = submenu(tr("Brightness scaling", "亮度倍率"), parent: monitor) {
                            for percent in [50, 75, 90, 100, 110, 125, 150] {
                                let scale = Double(percent) / 100
                                item(brightness, "\(percent)%", enabled: editable, checked: offset.brightnessScale == scale) {
                                    self.calibrate(identity.key) { $0.brightnessScale = scale }
                                }
                            }
                        }
                    }
                }
            }
            for (preset, label) in [(RhythmPreset.twentyTwentyTwenty, "20-20-20"),
                                    (.pomodoro, tr("Pomodoro", "番茄专注")),
                                    (.deepWork, tr("Deep work", "深度工作"))] {
                item(preferences, label, enabled: editable, checked: settings.preset == preset) {
                    self.changeSettings { $0.preset = preset }
                }
            }
            if case .custom = settings.preset { item(preferences, tr("Custom rhythm", "自定义节律"), checked: true) }
            AppendMenuW(preferences, UINT(MF_SEPARATOR), 0, nil)
            item(preferences, tr("Enforce rest", "强制休息"), enabled: editable,
                 checked: settings.arbiterConfig.enforcementMode != .skippable) {
                self.changeSettings {
                    $0.arbiterConfig.enforcementMode = $0.arbiterConfig.enforcementMode == .skippable
                        ? .defaultEnforced : .skippable
                }
            }
            item(preferences, tr("Blink reminder", "眨眼提示"), enabled: editable, checked: settings.blinkConfig.enabled) {
                self.changeSettings { $0.blinkConfig.enabled.toggle() }
            }
            item(preferences, tr("Countdown in tray tooltip", "托盘提示中显示倒计时"), enabled: editable,
                 checked: settings.statusBarMode == .ringAndCountdown) {
                self.changeSettings {
                    $0.statusBarMode = $0.statusBarMode == .ringAndCountdown ? .iconOnly : .ringAndCountdown
                }
            }
            let language = settings.language
            item(preferences, tr("Language · \(languageName(language))", "语言 · \(languageName(language))"),
                 enabled: editable) {
                let next: AppLanguage
                switch language {
                case .system: next = .en
                case .en: next = .zhHans
                case .zhHans: next = .system
                }
                self.changeSettings { $0.language = next }
            }
            AppendMenuW(preferences, UINT(MF_SEPARATOR), 0, nil)
            let startsAtLogin = WindowsStartup.isEnabled
            item(preferences, tr("Start at sign-in", "登录时启动"), enabled: editable, checked: startsAtLogin) {
                self.changeSettings { $0.launchAtLogin = !startsAtLogin }
            }
            item(preferences, tr("Open settings.json", "打开 settings.json"), enabled: !preferencesWindow.isOpen) {
                self.openSettings()
            }
            item(preferences, tr("Choose rest background image", "选择休息背景图片"), enabled: editable) {
                self.chooseBackdrop()
            }
            item(preferences, tr("Reload settings.json", "重新加载 settings.json"),
                 enabled: !resting && !preferencesWindow.isOpen) {
                self.reloadSettings()
            }
        }
        AppendMenuW(menu, UINT(MF_SEPARATOR), 0, nil)
        item(menu, tr("About LumenRest", "关于 LumenRest")) {
            _ = wide(self.tr("Eye care and rest reminders", "护眼与用眼休息提醒")) { message in
                wide("LumenRest") { title in MessageBoxW(window, message, title, UINT(MB_OK | MB_ICONINFORMATION)) }
            }
        }
        item(menu, tr("Feedback", "反馈")) {
            let result = wide("open") { verb in
                wide("mailto:xzq123@gmail.com") {
                    ShellExecuteW(window, verb, $0, nil, nil, SW_SHOWNORMAL)
                }
            }
            if Int(bitPattern: result) <= 32 {
                self.report(self.tr("Could not open the mail app", "无法打开邮件应用"))
            }
        }
        item(menu, tr("Reset current round", "重置本轮"), enabled: !resting, pinRequired: true) { self.reset() }
        item(menu, tr("Quit LumenRest", "退出 LumenRest")) { self.requestQuit() }
        SetForegroundWindow(window)
        let selected = trackPopupMenuCommand(menu, UINT(TPM_RETURNCMD | TPM_NONOTIFY | TPM_RIGHTBUTTON),
                                      point.x, point.y, 0, window, nil)
        if selected > 0 && Int(selected) <= commands.count {
            commands[Int(selected) - 1]()
        }
        var data = trayData(window)
        if trayAdded { Shell_NotifyIconW(DWORD(NIM_SETFOCUS), &data) }
    }

    func requestQuit() {
        if authorizeProtectedAction() { PostQuitMessage(0) }
    }

    private func authorizeProtectedAction() -> Bool {
        guard settings.parentLock.isEnabled, settings.parentLock.hasPinConfigured else { return true }
        guard !suspended, let window = window, !parentPIN.prompting else { return false }
        let config = settings.parentLock
        switch parentPIN.authenticate(config, owner: window, chinese: zh, now: { self.clock.monotonicSeconds }) {
        case .approved:
            return !suspended && config == settings.parentLock
        case .cancelled:
            return false
        case .wrongPIN:
            report(tr("Incorrect parent PIN", "家长 PIN 不正确"))
        case .coolingDown:
            report(tr("Try the parent PIN again in 30 seconds", "请在 30 秒后重试家长 PIN"))
        }
        return false
    }

    private func updateCrashRestart(at now: Double) {
        guard !launchSmoke else { return }
        let shouldRegister = settings.windowsCrashRestartEnabled && now >= crashRestartEligibleAt
        guard shouldRegister != crashRestartRegistered, !crashRestartFailed else { return }
        if lumen_windows_set_crash_restart(shouldRegister) {
            crashRestartRegistered = shouldRegister
        } else {
            crashRestartFailed = true
            report(tr("Could not change Windows crash restart registration", "无法修改 Windows 崩溃重启注册"))
        }
    }

    private func languageName(_ language: AppLanguage) -> String {
        switch language {
        case .system: return tr("System", "系统")
        case .en: return "English"
        case .zhHans: return "简体中文"
        }
    }

    private func apply(_ updated: LumenSettings) {
        let old = settings
        settings = updated
        if old.windowsCrashRestartEnabled != updated.windowsCrashRestartEnabled { crashRestartFailed = false }
        updateCrashRestart(at: clock.monotonicSeconds)
        updateSolarLocation()
        if old.preset != updated.preset { engine.setPreset(updated.preset) }
        engine.blinkConfig = updated.blinkConfig
        engine.idleConfig = updated.idleConfig
        engine.arbiterConfig = updated.arbiterConfig
        engine.preBreakDurationSeconds = max(1, updated.preBreakDurationSeconds)
        if old.globalResetHotkeyEnabled != updated.globalResetHotkeyEnabled { configureHotkey() }
        render()
    }

    private func changeSettings(_ change: (inout LumenSettings) -> Void) {
        var updated = settings
        updated.launchAtLogin = WindowsStartup.isEnabled
        change(&updated)
        do {
            try commitSettings(updated)
        } catch {
            report(error.localizedDescription)
        }
    }

    private func commitSettings(_ updated: LumenSettings) throws {
        let wasEnabled = WindowsStartup.isEnabled
        let startupChanged = wasEnabled != updated.launchAtLogin
        if startupChanged && !WindowsStartup.setEnabled(updated.launchAtLogin) {
            throw settingsError(tr("Could not change sign-in startup", "无法修改登录启动设置"))
        }
        let oldRegistration = crashRestartRegistered
        let restartChanged = updated.windowsCrashRestartEnabled != settings.windowsCrashRestartEnabled
        do {
            if restartChanged {
                let shouldRegister = updated.windowsCrashRestartEnabled && clock.monotonicSeconds >= crashRestartEligibleAt
                if shouldRegister != oldRegistration {
                    guard lumen_windows_set_crash_restart(shouldRegister) else {
                        throw settingsError(tr("Could not change Windows crash restart registration",
                                               "无法修改 Windows 崩溃重启注册"))
                    }
                    crashRestartRegistered = shouldRegister
                }
            }
            do { try store.saveSettings(updated) }
            catch { throw settingsError(tr("Could not save settings", "无法保存设置")) }
        } catch {
            let startupRestored = !startupChanged || WindowsStartup.setEnabled(wasEnabled)
            var restartRestored = true
            if crashRestartRegistered != oldRegistration {
                restartRestored = lumen_windows_set_crash_restart(oldRegistration)
                if restartRestored { crashRestartRegistered = oldRegistration }
                else { crashRestartFailed = true }
            }
            guard startupRestored, restartRestored else {
                throw settingsError(tr("Settings could not be saved and a Windows registration change could not be reverted.",
                                       "无法保存设置，且有一项 Windows 注册更改无法撤销。"))
            }
            throw error
        }
        storageIssue = nil
        apply(updated)
    }

    private func settingsError(_ message: String) -> NSError {
        NSError(domain: "LumenRest.Windows.Settings", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    private func calibrate(_ deviceKey: String, change: (inout WindowsDisplayCalibration) -> Void) {
        var offsets = eyeShield.calibrations
        var offset = offsets[deviceKey] ?? WindowsDisplayCalibration()
        change(&offset)
        offsets[deviceKey] = offset.kelvinOffset == 0 && offset.brightnessScale == 1 ? nil : offset
        do {
            try store.saveDisplayCalibrations(offsets)
            eyeShield.calibrations = offsets
            render(rebuild: true)
        } catch {
            report(tr("Could not save display calibration", "无法保存屏幕校准"))
        }
    }

    private func openSettings() {
        let file = store.directory.appendingPathComponent("settings.json")
        guard let path = file.withUnsafeFileSystemRepresentation({ $0.map { String(cString: $0) } }) else {
            storageIssue = tr("Could not open settings", "无法打开设置")
            return
        }
        do {
            if !FileManager.default.fileExists(atPath: path) { try store.saveSettings(settings) }
            let result = wide("open") { verb in
                wide("notepad.exe") { executable in
                    wide("\"\(path)\"") { arguments in
                        ShellExecuteW(window, verb, executable, arguments, nil, SW_SHOWNORMAL)
                    }
                }
            }
            if Int(bitPattern: result) <= 32 {
                storageIssue = tr("Could not open settings", "无法打开设置")
            }
        } catch {
            storageIssue = tr("Could not create settings", "无法创建设置")
        }
    }

    private func backdropFile(_ name: String?) -> URL? {
        guard let name = name, name.hasPrefix("wallpaper-"),
              UUID(uuidString: String(name.dropFirst("wallpaper-".count))) != nil else { return nil }
        return store.directory.appendingPathComponent(name)
    }

    private var customBackdropPath: String? {
        guard settings.breakBackgroundStyle == .customImage else { return nil }
        return backdropFile(settings.customBreakImageFilename)?.withUnsafeFileSystemRepresentation {
            $0.map { String(cString: $0) }
        }
    }

    private func chooseBackdrop() {
        let filter = Array("Images (*.png, *.jpg, *.bmp, *.webp)\0*.png;*.jpg;*.jpeg;*.bmp;*.webp\0\0".utf16)
        var filename = [WCHAR](repeating: 0, count: 32_768)
        let selected = filename.withUnsafeMutableBufferPointer { filename in
            filter.withUnsafeBufferPointer { filter in
                var dialog = OPENFILENAMEW()
                dialog.lStructSize = DWORD(MemoryLayout<OPENFILENAMEW>.size)
                dialog.hwndOwner = window
                dialog.lpstrFile = filename.baseAddress
                dialog.nMaxFile = DWORD(filename.count)
                dialog.lpstrFilter = filter.baseAddress
                dialog.Flags = DWORD(OFN_FILEMUSTEXIST | OFN_PATHMUSTEXIST | OFN_NOCHANGEDIR | OFN_EXPLORER)
                return GetOpenFileNameW(&dialog)
            }
        }
        guard selected else { return }
        let path = String(decoding: filename.prefix { $0 != 0 }, as: UTF16.self)
        let source = URL(fileURLWithPath: path)
        let files = FileManager.default
        let size = try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize
        guard let size = size, size <= 32 * 1024 * 1024,
              let bitmap = wide(path, lumen_windows_load_backdrop),
              let handle = HBITMAP(bitPattern: Int(bitPattern: bitmap)) else {
            report(tr("Choose a supported image up to 32 MB", "请选择不超过 32 MB 的受支持图片"))
            return
        }
        DeleteObject(handle)
        let old = backdropFile(settings.customBreakImageFilename)
        let name = "wallpaper-\(UUID().uuidString)"
        guard let destination = backdropFile(name) else { return }
        var updated = settings
        updated.customBreakImageFilename = name
        updated.breakBackgroundStyle = .customImage
        do {
            try files.createDirectory(at: store.directory, withIntermediateDirectories: true)
            try files.copyItem(at: source, to: destination)
            do { try store.saveSettings(updated) }
            catch {
                try? files.removeItem(at: destination)
                throw error
            }
            apply(updated)
            if let old = old, old != destination { try? files.removeItem(at: old) }
        } catch {
            report(tr("Could not save the background image", "无法保存休息背景图片"))
        }
    }

    private func reloadSettings() {
        do {
            let updated = try store.loadSettings()
            canEditSettings = true
            storageIssue = nil
            apply(updated)
        } catch {
            canEditSettings = false
            storageIssue = tr("Could not read settings.json", "无法读取 settings.json")
        }
    }
}

import Foundation
import LumenCore

enum L10n {
    static var current: ResolvedLanguage = AppLanguage.system.resolved()

    static func tr(_ zh: String, _ en: String) -> String {
        current == .zhHans ? zh : en
    }

    // MARK: - Status and menus

    static var appName: String { tr("LumenRest", "LumenRest") }
    static var statusWaiting: String { tr("等待今日活动", "Waiting for activity") }
    static var statusFocusing: String { tr("专注中", "Focusing") }
    static var statusAway: String { tr("离开已冻结", "Away — timer paused") }
    static var statusPreBreak: String { tr("预告中", "Break coming up") }
    static var statusResting: String { tr("休息中", "Resting") }
    static var statusMeeting: String { tr("会议中已挂起", "Paused for a meeting") }
    static var statusPaused: String { tr("已暂停", "Paused") }
    static var quit: String { tr("退出 LumenRest", "Quit LumenRest") }
    static var edit: String { tr("编辑", "Edit") }
    static var window: String { tr("窗口", "Window") }
    static var undo: String { tr("撤销", "Undo") }
    static var redo: String { tr("重做", "Redo") }
    static var cut: String { tr("剪切", "Cut") }
    static var copy: String { tr("复制", "Copy") }
    static var paste: String { tr("粘贴", "Paste") }
    static var selectAll: String { tr("全选", "Select All") }
    static var closeWindow: String { tr("关闭", "Close") }
    static var minimizeWindow: String { tr("最小化", "Minimize") }
    static var zoomWindow: String { tr("缩放", "Zoom") }
    static var bringAllToFront: String { tr("全部置于前端", "Bring All to Front") }

    // MARK: - Control center

    static var controlCenter: String { tr("控制中心", "Control Center") }
    static var rhythm: String { tr("节律", "Rhythm") }
    static var rhythmPreset: String { tr("节律预设", "Rhythm preset") }
    static var preset202020: String { tr("20-20-20", "20-20-20") }
    static var presetPomodoro: String { tr("番茄专注", "Pomodoro") }
    static var presetDeepWork: String { tr("深度工作", "Deep Work") }
    static var presetCustom: String { tr("自定义", "Custom") }
    static var focusMinutes: String { tr("专注 · 分钟", "Focus · min") }
    static var breakSeconds: String { tr("休息 · 秒", "Break · sec") }
    static var applyDuration: String { tr("应用时长", "Apply duration") }
    static var expandDuration: String { tr("展开自定义时长", "Show custom durations") }
    static var collapseDuration: String { tr("收起自定义时长", "Hide custom durations") }
    static var invalidDuration: String { tr("请输入有效的专注分钟和休息秒数", "Enter valid focus minutes and break seconds.") }
    static var eyeShield: String { tr("护眼色彩", "Eye Shield") }
    static var colorTemperature: String { tr("色温", "Color temperature") }
    static var brightness: String { tr("亮度", "Brightness") }
    static var sceneOffice: String { tr("办公 6500K", "Office 6500K") }
    static var sceneComfort: String { tr("护眼 4200K", "Comfort 4200K") }
    static var sceneNight: String { tr("夜间 2800K", "Night 2800K") }
    static var sceneDarkRoom: String { tr("暗室 2200K", "Dark Room 2200K") }
    static var schedule: String { tr("日程", "Schedule") }
    static var scheduleWakeUp: String { tr("起床锚定", "Wake-based") }
    static var scheduleTimed: String { tr("定时曲线", "Timed schedule") }
    static var scheduleManual: String { tr("手动固定", "Manual") }
    static var breakMode: String { tr("休息模式", "Break mode") }
    static var skippable: String { tr("可跳过", "Skippable") }
    static var enforced: String { tr("强制", "Enforced") }
    static var fullscreenPolicy: String { tr("全屏策略", "Full-screen policy") }
    static var fullscreenOverlay: String { tr("全屏穿透", "Show over full-screen apps") }
    static var fullscreenCornerHUD: String { tr("白名单角落 HUD", "Corner HUD for allowlisted apps") }
    static var fullscreenDefer: String { tr("白名单延后", "Defer for allowlisted apps") }
    static var backgroundStyle: String { tr("休息背景", "Break background") }
    static var statusBarStyle: String { tr("状态栏样式", "Menu bar style") }
    static var ringAndCountdown: String { tr("环 + 倒计时", "Ring and countdown") }
    static var ringOnly: String { tr("仅环", "Ring only") }
    static var iconOnly: String { tr("纯图标", "Icon only") }
    static var todayEyeTime: String { tr("今日用眼", "Screen time today") }
    static var nightShiftConflict: String { tr("检测到系统 Night Shift 开启，可能叠黄", "Night Shift is on. Colors may look warmer.") }
    static var takeOver: String { tr("LumenRest 接管", "Use LumenRest") }
    static var yield: String { tr("暂避", "Yield") }
    static var emergencyResetBanner: String { tr("已触发应急复位 · 原厂色温", "Emergency reset · system colors restored") }
    static var resumeEyeShield: String { tr("恢复护眼", "Resume Eye Shield") }
    static var pauseForHour: String { tr("暂停 1 小时", "Pause for 1 hour") }
    static var resume: String { tr("恢复", "Resume") }
    static var startBreak: String { tr("立即休息", "Start break now") }
    static var preferences: String { tr("偏好设置…", "Settings…") }
    static var language: String { tr("语言", "Language") }
    static var languageSystem: String { tr("跟随系统", "Follow System") }
    static var languageChinese: String { tr("简体中文", "简体中文") }
    static var languageEnglish: String { tr("English", "English") }
    static var onboardingRhythmTitle: String { tr("选择用眼节律", "Choose a rhythm") }
    static var onboardingRhythmBody: String { tr("从 20-20-20 开始，每用眼 20 分钟，望向 6 米外 20 秒。", "Start with 20-20-20. Every 20 minutes, look about 20 feet away for 20 seconds.") }
    static var onboardingEyeShieldTitle: String { tr("调节护眼色彩", "Adjust Eye Shield") }
    static var onboardingEyeShieldBody: String { tr("选择舒适的色温与亮度，也可以让它们随作息变化。", "Choose a comfortable color temperature and brightness, or schedule them around your day.") }
    static var onboardingBreakTitle: String { tr("试一次休息", "Try a break") }
    static var onboardingBreakBody: String { tr("点「立即休息」体验提醒。你可以随时在偏好设置里调整休息方式。", "Select Start break now to try a reminder. You can change how breaks work in Settings.") }
    static var revisitOnboarding: String { tr("重看新手引导", "Show setup again") }
    static var quitShort: String { tr("退出", "Quit") }
    static var compactStartBreak: String { tr("立即休息", "Start break") }
    static var compactFullscreenOptions: [String] {
        [tr("全屏穿透", "Show overlay"), tr("白名单角落 HUD", "Allowlisted HUD"), tr("白名单延后", "Defer if allowlisted")]
    }
    static var sceneOptions: [String] {
        current == .zhHans ? ["办公", "护眼", "夜间", "暗室"] : ["Office", "Comfort", "Night", "Dark"]
    }
    static func onboardingProgress(_ step: Int) -> String { tr("步骤 \(step + 1)/3", "Step \(step + 1)/3") }
    static func onboardingActionHint(_ step: Int) -> String {
        switch step {
        case 0: return tr("切换节律预设，继续下一步", "Choose a rhythm preset to continue")
        case 1: return tr("拖动滑块或选择情景，预览护眼色彩", "Drag a slider or tap a scene to preview")
        default: return tr("点高亮的「立即休息」试一次", "Click the highlighted Start break button")
        }
    }
    static var onboardingLocate: String { tr("定位高亮目标", "Scroll to the highlighted control") }
    static var onboardingBack: String { tr("上一步", "Back") }
    static var onboardingNext: String { tr("下一步", "Next") }
    static var onboardingSkip: String { tr("跳过引导", "Skip setup") }
    static var onboardingDone: String { tr("完成引导", "Done") }

    // MARK: - Settings

    static var preferencesTitle: String { tr("LumenRest 偏好设置", "LumenRest Settings") }
    static var rhythmAndIdle: String { tr("节律与空闲", "Rhythm & Idle") }
    static var eyeShieldAndSchedules: String { tr("护眼与曲线", "Eye Shield & Schedules") }
    static var allowlists: String { tr("例外白名单", "Allowlists") }
    static var generalAndShortcuts: String { tr("通用与画面", "General & Appearance") }
    static var focusMinutesField: String { tr("专注（分钟）", "Focus (min)") }
    static var shortBreakSeconds: String { tr("短休（秒）", "Short break (sec)") }
    static var longBreakMinutes: String { tr("长休（分钟，0 为关闭）", "Long break (min, 0 disables)") }
    static var longBreakRounds: String { tr("长休触发轮次（0 为关闭）", "Rounds until long break (0 disables)") }
    static var preBreakSeconds: String { tr("休息前预告（秒）", "Pre-break notice (sec)") }
    static var blinkPrompts: String { tr("眨眼微提示", "Blink reminders") }
    static var enableBlinkPrompts: String { tr("启用眨眼微提示", "Enable blink reminders") }
    static var blinkInterval: String { tr("间隔（分钟）", "Interval (min)") }
    static var blinkDuration: String { tr("提示时长（秒）", "Reminder duration (sec)") }
    static var idle: String { tr("空闲", "Idle") }
    static var idleShortThreshold: String { tr("短阈值 T1（分钟，冻结计时）", "T1 (min, pause the timer)") }
    static var idleLongThreshold: String { tr("长阈值 T2（分钟，自然休息重置）", "T2 (min, reset after time away)") }
    static var breakPolicy: String { tr("休息策略", "Break policy") }
    static var typingGraceWindow: String { tr("打字流宽限窗口（秒）", "Typing grace window (sec)") }
    static var maxTypingGrace: String { tr("最大打字宽限（秒）", "Maximum typing grace (sec)") }
    static var meetingCooldown: String { tr("会议冷却（秒）", "Meeting cooldown (sec)") }
    static var maxDeferral: String { tr("连续延后上限（分钟）", "Maximum total deferral (min)") }
    static var holdToExitSeconds: String { tr("长按逃生（秒）", "Emergency exit hold (sec)") }
    static var manualScheduleNote: String { tr("手动固定模式下，可在菜单栏面板实时微调色温和亮度，也可以在下方输入数值。", "In Manual mode, adjust color temperature and brightness from the menu bar panel or enter values below.") }
    static var manualKelvin: String { tr("手动色温（K）", "Manual color temperature (K)") }
    static var manualBrightness: String { tr("手动亮度（%）", "Manual brightness (%)") }
    static var enableEyeShield: String { tr("启用护眼", "Enable Eye Shield") }
    static var currentMode: String { tr("当前模式", "Current mode") }
    static var wakeTime: String { tr("起床时间（HH:mm）", "Wake time (HH:mm)") }
    static var awakeHours: String { tr("清醒总时长（小时）", "Hours awake") }
    static var bedtimeTransition: String { tr("睡前过渡（小时）", "Bedtime transition (hours)") }
    static var dayKelvin: String { tr("日间色温（K）", "Daytime color temperature (K)") }
    static var dayBrightness: String { tr("日间亮度（%）", "Daytime brightness (%)") }
    static var nightKelvin: String { tr("夜间色温（K）", "Nighttime color temperature (K)") }
    static var nightBrightness: String { tr("夜间亮度（%）", "Nighttime brightness (%)") }
    static var nightStart: String { tr("入夜时间（HH:mm）", "Night starts (HH:mm)") }
    static var nightEnd: String { tr("日出时间（HH:mm）", "Day starts (HH:mm)") }
    static var transitionMinutes: String { tr("过渡（分钟）", "Transition (min)") }
    static var darkRoomAndNightShift: String { tr("暗室与 Night Shift", "Dark Room & Night Shift") }
    static var enableDarkRoomCoupling: String { tr("启用暗室联动", "Link dimming to warmer colors") }
    static var darkRoomThreshold: String { tr("触发色温阈值（K）", "Color temperature threshold (K)") }
    static var darkRoomMaxReduction: String { tr("最大降亮比例（%）", "Maximum brightness reduction (%)") }
    static var nightShiftPolicy: String { tr("Night Shift 冲突策略", "Night Shift conflict policy") }
    static var nightShiftPrompt: String { tr("冲突时提示并允许手动切换", "Ask when Night Shift is on") }
    static var nightShiftAutoYield: String { tr("自动暂避 Night Shift", "Automatically yield to Night Shift") }
    static var displayCalibration: String { tr("单屏校准", "Per-display calibration") }
    static var noOnlineDisplays: String { tr("没有可校准的在线显示器", "No connected displays to calibrate") }
    static var dryCalibrationUnavailable: String { tr("干运行模式下无法预览显示器校准。", "Calibration preview is unavailable in dry-run mode.") }
    static var displayKelvinOffset: String { tr("色温偏移（K）", "Color temperature offset (K)") }
    static var displayBrightnessScale: String { tr("亮度倍率", "Brightness multiplier") }
    static var resetCalibration: String { tr("重置全部校准", "Reset all calibrations") }
    static var onlineDisplays: String { tr("在线显示器", "Connected displays") }
    static var fullscreenAllowlist: String { tr("全屏退避白名单", "Full-screen allowlist") }
    static var colorAllowlist: String { tr("专业色彩退避白名单", "Color-critical app allowlist") }
    static var builtInColorApps: String { tr("内置专业软件（只读）", "Built-in apps (read-only)") }
    static var customColorApps: String { tr("用户自定义", "Custom apps") }
    static var removeSelected: String { tr("移除选中项", "Remove selected") }
    static var allowlistBundleID: String { tr("白名单 Bundle ID", "Allowlisted Bundle ID") }
    static var enterBundleID: String { tr("手动输入 Bundle ID", "Enter a Bundle ID") }
    static var add: String { tr("添加", "Add") }
    static var chooseAppButton: String { tr("选择 .app 应用…", "Choose an app…") }
    static var addRunningApp: String { tr("从当前运行应用添加", "Add a running app") }
    static var invalidBundleID: String { tr("请输入有效的 Bundle ID，例如 com.example.app。", "Enter a valid Bundle ID, such as com.example.app.") }
    static var duplicateBundleID: String { tr("此应用已在白名单中。", "This app is already on the allowlist.") }
    static var chooseAppTitle: String { tr("选择应用", "Choose an App") }
    static var missingBundleID: String { tr("无法读取所选应用的 Bundle ID。", "Could not read the selected app’s Bundle ID.") }
    static var noRunningApps: String { tr("当前没有可添加的运行应用", "No running apps to add") }
    static var breakBackgroundSection: String { tr("全屏休息背景", "Full-screen break background") }
    static var wallpaperChoose: String { tr("选择图片…", "Choose image…") }
    static var wallpaperReplace: String { tr("更换图片…", "Replace image…") }
    static var wallpaperRemove: String { tr("移除图片", "Remove image") }
    static var wallpaperPickerTitle: String { tr("选择休息背景图片", "Choose a Break Background") }
    static var wallpaperHint: String { tr("图片会缩小后存储在本机。", "The image is resized and stored on this Mac.") }
    static var wallpaperUnset: String { tr("未选择图片时使用动态天空。", "Dynamic Sky appears when no image is selected.") }
    static var wallpaperUnreadable: String { tr("无法读取所选图片。", "Could not read the selected image.") }
    static var wallpaperEncodingFailed: String { tr("无法保存壁纸为 JPEG。", "Could not save the wallpaper as a JPEG.") }
    static var versionAndStorage: String { tr("版本与存储", "Version & Storage") }
    static var developmentVersion: String { tr("开发版", "Development build") }
    static var openSupportDirectory: String { tr("在 Finder 中打开配置目录", "Open settings folder in Finder") }
    static var resetSettingsButton: String { tr("恢复默认设置…", "Restore defaults…") }
    static var resetSettingsTitle: String { tr("恢复默认设置？", "Restore default settings?") }
    static var resetSettingsMessage: String { tr("此操作会清除自定义白名单和显示器校准，并恢复应用内所有偏好设置（保留系统登录启动项）。", "This clears custom allowlists and display calibrations, and restores app preferences. Your macOS login item is kept.") }
    static var resetSettingsConfirm: String { tr("恢复默认", "Restore Defaults") }
    static var cancel: String { tr("取消", "Cancel") }
    static var save: String { tr("保存", "Save") }
    static var emergencyShortcut: String { tr("全局应急复位热键", "Global emergency reset shortcut") }
    static var emergencyShortcutHelp: String { tr("按 ⌘⌃⌥R 立即恢复系统色彩并关闭休息遮罩。", "Press ⌘⌃⌥R to restore system colors and close break overlays.") }
    static var launchAtLogin: String { tr("登录时启动 LumenRest", "Launch LumenRest at login") }
    static var launchAgentNeedsInstall: String { tr("请先将 LumenRest.app 拖入 /Applications，再开启登录时启动。", "Move LumenRest.app to /Applications before enabling launch at login.") }

    // MARK: - Parent Lock

    static var parentLockSection: String { tr("家长锁与防绕过", "Parent Lock & Protection") }
    static var enableParentLock: String { tr("启用家长锁", "Enable Parent Lock") }
    static var parentAuthMethod: String { tr("验证方式", "Authentication method") }
    static var parentAuthMethodOptions: [String] {
        [
            tr("PIN 码或系统验证", "PIN or Touch ID / Password"),
            tr("仅独立 PIN 码", "PIN only"),
            tr("仅 Touch ID / 系统密码", "Touch ID / Password only")
        ]
    }
    static var parentPinSet: String { tr("设置 PIN 码…", "Set PIN…") }
    static var parentPinChange: String { tr("修改 PIN 码…", "Change PIN…") }
    static var parentPinClear: String { tr("清除 PIN 码", "Clear PIN") }
    static var parentLockBreakEscape: String { tr("休息期间锁定提前退出", "Require unlock to exit breaks early") }
    static var parentLockBreakEscapeHelp: String {
        tr("开启后，全屏休息将禁用双按 Esc 与直接跳过，并阻止切屏绕过。",
           "Blocks double-Esc, skipping, and Space switching during fullscreen breaks until unlocked.")
    }
    static var parentKeepAlive: String { tr("防强杀自动恢复（launchd）", "Auto-restart if force-quit (launchd)") }
    static var parentKeepAliveHelp: String {
        tr("需安装于「应用程序」并开启登录时启动。被强杀后自动拉起并续接未完成的休息；经家长验证正常退出不会重启。",
           "Requires app in Applications and Launch at login. Restarts and resumes active breaks after force-quit; authorized quit stays closed.")
    }
    static func parentPinStatus(configured: Bool, method: ParentAuthMethod) -> String {
        let pinState = configured ? tr("已设置 PIN 码", "PIN configured") : tr("未设置 PIN 码", "No PIN set")
        let methodDesc: String
        switch method {
        case .pinOrSystemAuth:
            methodDesc = configured
                ? tr("支持 PIN 码或 Touch ID / 系统密码", "PIN or Touch ID / system password")
                : tr("当前未设 PIN，将使用 Touch ID / 系统密码", "Uses Touch ID / system password until PIN is set")
        case .pinOnly:
            methodDesc = tr("仅使用独立 PIN 码验证", "PIN only")
        case .systemAuthOnly:
            methodDesc = tr("仅使用 Touch ID / 系统密码验证", "Touch ID / system password only")
        }
        return "\(pinState) · \(methodDesc)"
    }
    static var parentAuthTitle: String { tr("家长验证", "Parent Authentication") }
    static var parentAuthQuitReason: String { tr("退出 LumenRest 需要家长验证", "Authenticate as parent to quit LumenRest") }
    static var parentAuthPreferencesReason: String { tr("修改偏好设置需要家长验证", "Authenticate as parent to open Settings") }
    static var parentAuthModifyReason: String { tr("修改保护设置需要家长验证", "Authenticate as parent to change protection settings") }
    static var parentAuthBreakReason: String { tr("提前结束本次休息需要家长验证", "Authenticate as parent to exit this break early") }
    static var parentAuthUseSystem: String { tr("Touch ID / 系统密码", "Touch ID / Password") }
    static var parentAuthVerify: String { tr("验证", "Verify") }
    static var parentPinPlaceholder: String { tr("输入 4–8 位数字 PIN 码", "Enter 4–8 digit PIN") }
    static var parentPinIncorrect: String { tr("PIN 码不正确，请重试。", "Incorrect PIN. Try again.") }
    static var parentPinSetupTitle: String { tr("设置家长 PIN 码", "Set Parent PIN") }
    static var parentPinEnterNew: String { tr("输入 4–8 位数字 PIN 码", "Enter 4–8 digit PIN") }
    static var parentPinConfirm: String { tr("再次输入 PIN 码确认", "Confirm PIN") }
    static var parentPinFormatError: String { tr("请输入 4 至 8 位纯数字 PIN 码。", "Enter a 4 to 8 digit numeric PIN.") }
    static var parentPinMismatch: String { tr("两次输入的 PIN 码不一致。", "PIN entries do not match.") }
    static var parentAuthCancelled: String { tr("未通过家长验证", "Parent authentication cancelled") }
    static var parentUnlockBreak: String { tr("家长解锁退出", "Parent unlock") }

    // MARK: - Break reminders and overlays

    static var shortBreak: String { tr("远眺休息", "Distance break") }
    static var longBreak: String { tr("长休", "Long break") }
    static var skip: String { tr("跳过", "Skip") }
    static var skipBreak: String { tr("跳过休息", "Skip break") }
    static var finishBreak: String { tr("提前结束", "End early") }
    static var completeBreak: String { tr("完成", "Done") }
    static var snoozeOneMinute: String { tr("延后 1 分钟", "Delay 1 minute") }
    static var lockAndStand: String { tr("锁屏起身", "Lock screen and stand up") }
    static var shortBreakGuidance: String { tr("将目光投向 6 米外远方，放松双眼", "Look about 20 feet away and relax your eyes.") }
    static var longBreakGuidance: String { tr("起身走动一下，喝口水，让眼睛彻底休息", "Stand up, move around, and give your eyes a rest.") }
    static var inhale: String { tr("吸气 · 4 秒", "Inhale · 4 sec") }
    static var exhale: String { tr("呼气 · 6 秒", "Exhale · 6 sec") }
    static var switchBackground: String { tr("切换背景", "Change background") }
    static var dynamicSky: String { tr("动态天空", "Dynamic Sky") }
    static var auroraWave: String { tr("极光波纹", "Aurora Wave") }
    static var starlightfield: String { tr("星光原野", "Starlight Field") }
    static var minimalFlipClock: String { tr("极简翻页时钟", "Minimal Flip Clock") }
    static var customImage: String { tr("自定义图片", "Custom Image") }
    static var preBreakDeferralLimit: String { tr("已达延后上限，即将开始休息", "Delay limit reached. Your break is about to start.") }
    static var breakDeferralLimit: String { tr("已达延后上限，请继续休息", "Delay limit reached. Please continue your break.") }
    static var breakCannotSkip: String { tr("当前休息不可跳过", "This break cannot be skipped.") }
    static var lockScreenHint: String { tr("请使用系统锁屏快捷键 ⌃⌘Q", "Use the macOS lock screen shortcut ⌃⌘Q.") }

    // MARK: - Display suppression

    static var yieldingToNightShift: String { tr("已暂避 Night Shift", "Yielding to Night Shift") }
    static var nightShiftDisableFailed: String { tr("无法关闭 Night Shift，可选择暂避", "Night Shift could not be turned off. You can choose to yield.") }

    // MARK: - Typed labels, option lists and formatted copy

    static func statusTitle(_ kind: StatusReading.Kind) -> String {
        switch kind {
        case .waiting: return statusWaiting
        case .focus: return statusFocusing
        case .away: return statusAway
        case .preBreak: return statusPreBreak
        case .resting: return statusResting
        case .meeting: return statusMeeting
        case .paused: return statusPaused
        }
    }

    static func statusToolTip(_ reading: StatusReading) -> String {
        "\(appName) · \(statusTitle(reading.kind)) · \(reading.timeText)"
    }

    static var presetOptions: [String] { [preset202020, presetPomodoro, presetDeepWork, presetCustom] }
    static var scheduleOptions: [String] { [scheduleWakeUp, scheduleTimed, scheduleManual, tr("日出日落", "Sunrise & Sunset")] }
    static var solarLocationPlaceholder: String {
        tr("城市名或经纬度（如 长沙 / 28.20, 112.85）", "City or lat, lon (e.g. Changsha)")
    }
    static var solarSetButton: String { tr("设置", "Set") }
    static var solarAutoLocateButton: String { tr("自动定位", "Auto Locate") }
    static var solarDisabled: String { tr("启用护眼后获取位置。", "Enable Eye Shield to use your location.") }
    static var solarAuthorizing: String {
        tr("正在等待定位，暂用固定时段。", "Waiting for location. Using the fixed schedule for now.")
    }
    static var solarLocating: String {
        tr("正在获取位置，暂用固定时段。", "Locating… Using the fixed schedule for now.")
    }
    static var solarDenied: String {
        tr("系统定位未开启或无权限，可在上方输入城市名或经纬度，当前使用固定时段。",
           "Location access is unavailable or denied. Enter a city or coordinates above. Using the fixed schedule.")
    }
    static func solarProxyMismatch(_ city: String) -> String {
        tr("IP 定位返回 \(city)（与当前时区不符，可能开启了代理），请直接输入城市名或经纬度，暂用固定时段。",
           "IP geolocation returned \(city) (does not match your time zone, likely due to a VPN/proxy). Enter a city or coordinates above.")
    }
    static func solarLookupFailed(_ query: String) -> String {
        tr("未找到“\(query)”，请输入常见城市名或经纬度（如 28.20, 112.85）。",
           "Could not find “\(query)”. Enter a city name or coordinates (e.g. 28.20, 112.85).")
    }
    static var solarUnavailable: String {
        tr("当前位置暂无有效日出日落时间，正在使用固定时段。",
           "Sunrise and sunset are unavailable at this location. Using the fixed schedule.")
    }
    static func solarTimes(sunrise: Int, sunset: Int, label: String? = nil) -> String {
        func time(_ minute: Int) -> String { String(format: "%02d:%02d", minute / 60, minute % 60) }
        if let label = label, !label.isEmpty {
            return tr("\(label) · 日出 \(time(sunrise)) · 日落 \(time(sunset))",
                      "\(label) · Sunrise \(time(sunrise)) · Sunset \(time(sunset))")
        }
        return tr("日出 \(time(sunrise)) · 日落 \(time(sunset))", "Sunrise \(time(sunrise)) · Sunset \(time(sunset))")
    }
    static var breakModeOptions: [String] { [skippable, enforced] }
    static var fullscreenOptions: [String] { [fullscreenOverlay, fullscreenCornerHUD, fullscreenDefer] }
    static var statusBarOptions: [String] { [ringAndCountdown, ringOnly, iconOnly] }
    static var nightShiftOptions: [String] { [nightShiftPrompt, nightShiftAutoYield] }
    static var preferencesSections: [String] { [rhythmAndIdle, eyeShieldAndSchedules, allowlists, generalAndShortcuts, tr("关于", "About")] }
    static var languageOptions: [String] { AppLanguage.allCases.map(languageTitle) }
    static var backgroundOptions: [String] { BreakBackgroundStyle.allCases.map(backgroundTitle) }

    static func languageTitle(_ language: AppLanguage) -> String {
        switch language {
        case .system: return languageSystem
        case .zhHans: return languageChinese
        case .en: return languageEnglish
        }
    }

    static func backgroundTitle(_ style: BreakBackgroundStyle) -> String {
        switch style {
        case .dynamicSky: return dynamicSky
        case .auroraWave: return auroraWave
        case .starlightfield: return starlightfield
        case .minimalFlipClock: return minimalFlipClock
        case .customImage: return customImage
        }
    }

    static var onboardingSteps: [(title: String, body: String)] {
        [(onboardingRhythmTitle, onboardingRhythmBody),
         (onboardingEyeShieldTitle, onboardingEyeShieldBody),
         (onboardingBreakTitle, onboardingBreakBody)]
    }

    static func todayStats(minutes: Int, completed: Int, natural: Int, blinks: Int, blocked: Int = 0) -> String {
        let duration = "\(minutes / 60)h \(minutes % 60)m"
        let blockedZh = blocked > 0 ? "  ·  拦截 \(blocked)" : ""
        let blockedEn = blocked > 0 ? "  ·  Blocked \(blocked)" : ""
        return tr("\(todayEyeTime)  \(duration)\n休息 \(completed)  ·  离开 \(natural)  ·  眨眼 \(blinks)\(blockedZh)",
                  "\(todayEyeTime)  \(duration)\nBreaks \(completed)  ·  Time away \(natural)  ·  Blink reminders \(blinks)\(blockedEn)")
    }

    static func effectiveIdleThreshold(minutes: Double) -> String {
        let value = String(format: "%.4g", minutes)
        return tr("实际生效的 T2 为 \(value) 分钟，取 T2 与当前最长休息时长中的较大值。",
                  "Effective T2 is \(value) min, the longer of T2 and the longest configured break.")
    }

    static func versionLabel(version: String, build: String?) -> String {
        "\(appName) \(version)" + (build.map { tr("（\($0)）", " (\($0))") } ?? "")
    }

    static func wallpaperImportFailed(_ reason: String) -> String {
        tr("无法导入休息背景图片：\(reason)", "Could not import the break background: \(reason)")
    }

    static func launchAgentEnableFailed(bootstrap: Int32, load: Int32) -> String {
        tr("开启登录时启动失败（bootstrap \(bootstrap)，load \(load)）。",
           "Could not enable launch at login (bootstrap \(bootstrap), load \(load)).")
    }

    static func launchAgentDisableFailed(bootout: Int32, unload: Int32) -> String {
        tr("关闭登录时启动失败（bootout \(bootout)，unload \(unload)）。",
           "Could not disable launch at login (bootout \(bootout), unload \(unload)).")
    }

    static func breakTitle(_ kind: BreakKind) -> String { kind == .long ? longBreak : shortBreak }

    static func preBreakTitle(kind: BreakKind, seconds: Int) -> String {
        tr("\(seconds) 秒后进入\(breakTitle(kind))", "\(breakTitle(kind)) in \(seconds)s")
    }

    static func snoozeMinutes(_ minutes: Int) -> String { tr("+\(minutes) 分钟", "+\(minutes)m") }

    static func blinkPrompt(seconds: Int = 2) -> String {
        tr("轻眨双眼 \(seconds) 秒", "Blink gently for \(seconds)s")
    }

    static func holdToExit(seconds: Int) -> String {
        tr("长按 \(seconds) 秒紧急退出", "Hold for \(seconds)s to exit")
    }

    static func foregroundSuppression(_ name: String) -> String {
        tr("当前前台 \(name) 已自动退避原厂色", "System colors restored while \(name) is active")
    }

    static func darkRoomBrightness(percent: Int) -> String {
        tr("暗室联动 · 实际亮度 \(percent)%", "Dark Room · effective brightness \(percent)%")
    }
}

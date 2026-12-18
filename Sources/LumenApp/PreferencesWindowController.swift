import AppKit
import LumenCore
import LumenDisplay
import UniformTypeIdentifiers

private final class PreferencesDocumentView: NSView {
    override var isFlipped: Bool { true }
}

final class PreferencesWindowController: NSWindowController, NSWindowDelegate, NSTabViewDelegate {
    var onChange: (LumenSettings, [UUID: DisplayCalibrationOffset]?) -> Void = { _, _ in }
    var onClose: () -> Void = {}

    private let tabs = NSTabView()
    private let dryDisplay: Bool
    private let configDirectory: URL?
    private var settings = LumenSettings()
    private var manualColor = (kelvin: 6500, brightness: 1.0)
    private var calibrations: [UUID: DisplayCalibrationOffset] = [:]
    private var actions: [ObjectIdentifier: (PreferencesWindowController, NSControl) -> Void] = [:]
    private var refreshers: [(PreferencesWindowController) -> Void] = []
    private let startupNotice = label(size: 12, color: .systemOrange)
    private var displays: [OnlineDisplay] = []
    private let displayMenu = NSPopUpButton()
    private let displayUUID = label(size: 11, color: .secondaryLabelColor, digits: true)
    private let calibrationFields = NSStackView()
    private var fullscreenList: BundleWhitelist?
    private var colorList: BundleWhitelist?
    private var idleShortField: NSTextField?
    private var preBreakField: NSTextField?
    private var startupSwitch: NSSwitch?

    private struct OnlineDisplay: Equatable {
        let id: UUID
        let name: String
    }

    init(dryDisplay: Bool, configDirectory: URL?) {
        self.dryDisplay = dryDisplay
        self.configDirectory = configDirectory
        let visible = primaryScreen?.visibleFrame.size ?? NSSize(width: 540, height: 550)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: min(540, visible.width),
                                                  height: min(500, visible.height - 42)),
                              styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        super.init(window: window)
        window.isReleasedWhenClosed = false
        window.title = "LumenRest 偏好设置"
        window.delegate = self
        let content = NSView()
        window.contentView = content
        pin(tabs, inside: content, horizontal: 10, vertical: 10)
        for title in ["节律与空闲", "护眼与曲线", "例外白名单", "通用与热键"] {
            let item = NSTabViewItem(identifier: tabs.numberOfTabViewItems)
            item.label = title
            tabs.addTabViewItem(item)
        }
        tabs.delegate = self
        loadTab(at: 0)
        window.center()
    }

    required init?(coder: NSCoder) { nil }

    func open() {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) { onClose() }

    func selectTab(at index: Int) {
        guard (0..<tabs.numberOfTabViewItems).contains(index) else { return }
        tabs.selectTabViewItem(at: index)
    }

    var selectedTabIndex: Int { tabs.selectedTabViewItem.map(tabs.indexOfTabViewItem) ?? -1 }

    func tabView(_ tabView: NSTabView, shouldSelect tabViewItem: NSTabViewItem?) -> Bool {
        window?.makeFirstResponder(nil)
        if let item = tabViewItem { loadTab(at: tabs.indexOfTabViewItem(item)) }
        return true
    }

    private var loadedTabs: Set<Int> = []

    private func loadTab(at index: Int) {
        guard loadedTabs.insert(index).inserted else { return }
        let views: [NSView]
        switch index {
        case 0: views = rhythmTab()
        case 1: views = colorTab()
        case 2: views = whitelistTab()
        default: views = generalTab()
        }
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.drawsBackground = false
        let document = PreferencesDocumentView()
        document.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = document
        document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor).isActive = true
        pin(column(views), inside: document, horizontal: 18, vertical: 14)
        tabs.tabViewItem(at: index).view = scroll
        refresh()
    }

    func update(_ next: LumenSettings, calibrations: [UUID: DisplayCalibrationOffset], manualColor: EyeShieldOutput) {
        settings = next
        self.calibrations = calibrations
        self.manualColor = (manualColor.kelvin, manualColor.brightness)
        refresh()
    }

    func reportStartup(_ message: String?) {
        startupNotice.stringValue = message ?? ""
        startupNotice.isHidden = message == nil
    }

    private func refresh() {
        if loadedTabs.contains(1) { refreshDisplays() }
        refreshers.forEach { $0(self) }
        fullscreenList?.update(settings.excludedFullscreenBundleIDs)
        colorList?.update(settings.excludedColorBundleIDs)
    }

    private func edit(_ change: (inout LumenSettings) -> Void) {
        var next = settings
        change(&next)
        onChange(next, nil)
    }

    private func column(_ views: [NSView]) -> NSStackView {
        let column = stack(views, spacing: 9)
        column.alignment = .width
        return column
    }

    private func row(_ title: String, _ control: NSControl, width: CGFloat = 92) -> NSView {
        control.setAccessibilityLabel(title)
        control.widthAnchor.constraint(greaterThanOrEqualToConstant: width).isActive = true
        let caption = label(title, size: 13)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        control.setContentHuggingPriority(.required, for: .horizontal)
        return stack([caption, spacer, control], axis: .horizontal)
    }

    private func heading(_ title: String) -> NSTextField {
        label(title, size: 13, weight: .semibold)
    }

    private func detail(_ title: String) -> NSTextField {
        let note = NSTextField(wrappingLabelWithString: title)
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        return note
    }

    private func bind(_ control: NSControl, action: @escaping (PreferencesWindowController, NSControl) -> Void) {
        actions[ObjectIdentifier(control)] = action
        control.target = self
        control.action = #selector(changeControl(_:))
    }

    @objc private func changeControl(_ control: NSControl) {
        actions[ObjectIdentifier(control)]?(self, control)
    }

    private func toggle(_ title: String, _ key: WritableKeyPath<LumenSettings, Bool>) -> NSView {
        let control = NSSwitch()
        if key == \.launchAtLogin { startupSwitch = control }
        bind(control) { owner, _ in owner.edit { $0[keyPath: key] = control.state == .on } }
        refreshers.append { owner in control.state = owner.settings[keyPath: key] ? .on : .off }
        return row(title, control, width: 0)
    }

    private func choice(_ title: String, _ items: [String],
                        get: @escaping (PreferencesWindowController) -> Int,
                        set: @escaping (PreferencesWindowController, Int) -> Void) -> NSView {
        let menu = NSPopUpButton()
        menu.addItems(withTitles: items)
        bind(menu) { owner, _ in set(owner, menu.indexOfSelectedItem) }
        refreshers.append { owner in menu.selectItem(at: get(owner)) }
        return row(title, menu)
    }

    private func field(_ title: String,
                       value: @escaping (PreferencesWindowController) -> String,
                       commit: @escaping (PreferencesWindowController, String) -> Bool) -> NSTextField {
        let field = NSTextField()
        field.alignment = .right
        field.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        (field.cell as? NSTextFieldCell)?.sendsActionOnEndEditing = true
        bind(field) { owner, _ in
            let input = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !commit(owner, input) { NSSound.beep() }
            field.stringValue = value(owner)
        }
        refreshers.append { owner in
            let text = value(owner)
            if field.currentEditor() == nil && field.stringValue != text { field.stringValue = text }
        }
        field.setAccessibilityLabel(title)
        return field
    }

    private func numberField(_ title: String, _ bounds: ClosedRange<Double>, integral: Bool = false,
                             get: @escaping (PreferencesWindowController) -> Double,
                             set: @escaping (PreferencesWindowController, Double) -> Void) -> NSTextField {
        field(title, value: { String(format: "%.8g", get($0)) }) { owner, input in
            guard let value = Double(input), bounds.contains(value),
                  !integral || value.rounded() == value else { return false }
            // Identical formatted values preserve full precision in older settings.
            if value != Double(String(format: "%.8g", get(owner))) { set(owner, value) }
            return true
        }
    }

    private func number(_ title: String, _ key: WritableKeyPath<LumenSettings, Double>,
                        _ bounds: ClosedRange<Double>, unit: Double = 1) -> NSView {
        row(title, numberField(title, bounds, get: { $0.settings[keyPath: key] / unit },
                               set: { owner, value in owner.edit { $0[keyPath: key] = value * unit } }))
    }

    private func integer(_ title: String, _ key: WritableKeyPath<LumenSettings, Int>,
                         _ bounds: ClosedRange<Int>) -> NSView {
        row(title, numberField(title, Double(bounds.lowerBound)...Double(bounds.upperBound), integral: true,
                               get: { Double($0.settings[keyPath: key]) },
                               set: { owner, value in owner.edit { $0[keyPath: key] = Int(value) } }))
    }

    private func time(_ title: String, _ key: WritableKeyPath<LumenSettings, Int>) -> NSView {
        row(title, field(title, value: { owner in
            let minutes = owner.settings[keyPath: key]
            return String(format: "%02d:%02d", minutes / 60, minutes % 60)
        }, commit: { owner, input in
            let parts = input.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2, let hour = Int(parts[0]), let minute = Int(parts[1]),
                  (0...23).contains(hour), (0...59).contains(minute) else { return false }
            owner.edit { $0[keyPath: key] = hour * 60 + minute }
            return true
        }))
    }

    private func rhythmTab() -> [NSView] {
        let presets: [RhythmPreset] = [.twentyTwentyTwenty, .pomodoro, .deepWork]
        let preset = choice("节律预设", ["20-20-20", "番茄专注", "深度工作", "自定义"],
                            get: { presets.firstIndex(of: $0.settings.preset) ?? 3 }) { owner, index in
            owner.edit { next in
                if presets.indices.contains(index) { next.preset = presets[index] }
                else if presets.contains(next.preset) {
                    let prior = next.preset
                    next.preset = .custom(focusSeconds: prior.focusSeconds, shortBreakSeconds: prior.shortBreakSeconds,
                                          longBreakSeconds: prior.longBreakSeconds,
                                          roundsBeforeLongBreak: prior.roundsBeforeLongBreak)
                }
            }
        }
        let custom = column([
            customDuration("专注（分钟）", 1.0 / 60...1440, get: { $0.focusSeconds / 60 }) { $0.focus = $1 * 60 },
            customDuration("短休（秒）", 1...86_400, get: { $0.shortBreakSeconds }) { $0.short = $1 },
            customDuration("长休（分钟，0 为关闭）", 0...1440, get: { ($0.longBreakSeconds ?? 0) / 60 }) {
                $0.long = $1 == 0 ? nil : $1 * 60
            },
            customDuration("长休触发轮次（0 为关闭）", 0...1000, integral: true,
                           get: { Double($0.roundsBeforeLongBreak ?? 0) }) {
                $0.rounds = $1 == 0 ? nil : Int($1)
            }
        ])
        refreshers.append { custom.isHidden = presets.contains($0.settings.preset) }
        let preBreak = numberField("休息前预告（秒）", 1...3600, get: { $0.settings.preBreakDurationSeconds }) {
            owner, value in owner.edit { $0.preBreakDurationSeconds = value }
        }
        preBreakField = preBreak
        let t1 = numberField("短阈值 T1（分钟）", 1.0 / 60...1440,
                             get: { $0.settings.idleConfig.shortIdleThresholdSeconds / 60 }) { owner, value in
            owner.edit {
                $0.idleConfig.shortIdleThresholdSeconds = value * 60
                $0.idleConfig.longIdleThresholdSeconds = max(value * 60, $0.idleConfig.longIdleThresholdSeconds)
            }
        }
        idleShortField = t1
        let t2 = numberField("长阈值 T2（分钟）", 1.0 / 60...1440,
                             get: { $0.settings.idleConfig.longIdleThresholdSeconds / 60 }) { owner, value in
            owner.edit { $0.idleConfig.longIdleThresholdSeconds = max($0.idleConfig.shortIdleThresholdSeconds, value * 60) }
        }
        let effective = detail("")
        refreshers.append { owner in
            let seconds = owner.settings.idleConfig.effectiveLongIdleThreshold(for: owner.settings.preset.maxBreakDuration)
            effective.stringValue = String(format: "实际生效的 T2 为 %.4g 分钟，取 T2 与当前最长休息时长中的较大值。", seconds / 60)
        }
        let enforcement = choice("休息模式", ["可跳过", "强制"],
                                 get: { $0.settings.arbiterConfig.enforcementMode == .skippable ? 0 : 1 }) {
            owner, index in
            let skippable = index == 0
            guard skippable != (owner.settings.arbiterConfig.enforcementMode == .skippable) else { return }
            owner.edit { $0.arbiterConfig.enforcementMode = skippable ? .skippable : .defaultEnforced }
        }
        let escapeField = numberField("长按逃生（秒）", 1...60, get: { owner in
            if case .enforced(let seconds) = owner.settings.arbiterConfig.enforcementMode { return seconds }
            return 5
        }, set: { owner, value in owner.edit { $0.arbiterConfig.enforcementMode = .enforced(escapeHoldSeconds: value) } })
        refreshers.append { escapeField.isEnabled = $0.settings.arbiterConfig.enforcementMode != .skippable }
        let policies: [FullscreenPolicy] = [.overlayThrough, .cornerHUDForExcluded, .deferForExcluded]
        return [heading("节律"), preset, custom, row("休息前预告（秒）", preBreak),
                heading("眨眼微提示"), toggle("启用眨眼微提示", \.blinkConfig.enabled),
                number("间隔（分钟）", \.blinkConfig.intervalSeconds, 1.0 / 60...1440, unit: 60),
                number("提示时长（秒）", \.blinkConfig.durationSeconds, 0.5...60),
                heading("空闲"), row("短阈值 T1（分钟，冻结计时）", t1),
                row("长阈值 T2（分钟，自然休息重置）", t2), effective,
                heading("休息策略"),
                number("打字流宽限窗口（秒）", \.arbiterConfig.typingGraceWindowSeconds, 0...3600),
                number("最大打字宽限（秒）", \.arbiterConfig.maxTypingGraceSeconds, 0...3600),
                number("会议冷却（秒）", \.arbiterConfig.meetingCooldownSeconds, 0...3600),
                number("连续延后上限（分钟）", \.arbiterConfig.maxTotalDeferredSeconds, 0...1440, unit: 60),
                enforcement, row("长按逃生（秒）", escapeField),
                choice("全屏策略", ["全屏穿透", "白名单角落 HUD", "白名单延后"],
                       get: { policies.firstIndex(of: $0.settings.arbiterConfig.fullscreenPolicy) ?? 0 }) {
                    owner, index in owner.edit { $0.arbiterConfig.fullscreenPolicy = policies[index] }
                }]
    }

    private func customDuration(_ title: String, _ bounds: ClosedRange<Double>, integral: Bool = false,
                                get: @escaping (RhythmPreset) -> Double,
                                set: @escaping (inout (focus: Double, short: Double, long: Double?, rounds: Int?), Double) -> Void) -> NSView {
        row(title, numberField(title, bounds, integral: integral, get: { get($0.settings.preset) }) { owner, value in
            owner.edit { next in
                guard case .custom(let focus, let short, let long, let rounds) = next.preset else { return }
                var durations = (focus: focus, short: short, long: long, rounds: rounds)
                set(&durations, value)
                next.preset = .custom(focusSeconds: durations.focus, shortBreakSeconds: durations.short,
                                      longBreakSeconds: durations.long, roundsBeforeLongBreak: durations.rounds)
            }
        })
    }

    private func colorTab() -> [NSView] {
        let kelvin = EyeShieldConstants.minKelvin...EyeShieldConstants.maxKelvin
        let brightness = (EyeShieldConstants.minBrightness * 100)...(EyeShieldConstants.maxBrightness * 100)
        let manualNote = detail("手动固定模式下的色温与亮度可在菜单栏面板滑块中实时微调，或在下方直接输入。")
        let manualKelvin = numberField("手动色温（K）", Double(kelvin.lowerBound)...Double(kelvin.upperBound), integral: true, get: { owner in
            if case .manual(let value, _) = owner.settings.eyeShieldConfig.mode { return Double(value) }
            return Double(owner.manualColor.kelvin)
        }, set: { owner, value in
            owner.edit { $0.eyeShieldConfig.mode = .manual(kelvin: Int(value), brightness: owner.manualColor.brightness) }
        })
        let manualBrightness = numberField("手动亮度（%）", brightness, get: { owner in
            if case .manual(_, let value) = owner.settings.eyeShieldConfig.mode { return value * 100 }
            return owner.manualColor.brightness * 100
        }, set: { owner, value in
            owner.edit { $0.eyeShieldConfig.mode = .manual(kelvin: owner.manualColor.kelvin, brightness: value * 0.01) }
        })
        let manualControls = column([manualNote, row("手动色温（K）", manualKelvin), row("手动亮度（%）", manualBrightness)])
        refreshers.append { owner in
            if case .manual = owner.settings.eyeShieldConfig.mode { manualControls.isHidden = false }
            else { manualControls.isHidden = true }
        }
        return [
            toggle("启用护眼", \.eyeShieldConfig.isEnabled),
            choice("当前模式", ["起床锚定", "定时曲线", "手动固定"], get: {
                switch $0.settings.eyeShieldConfig.mode {
                case .wakeUpAnchor: return 0
                case .scheduled: return 1
                case .manual: return 2
                }
            }, set: { owner, index in
                owner.edit { $0.applyEyeShieldScheduleKind(index, fallbackManual: owner.manualColor) }
            }),
            manualControls,
            heading("起床锚定"),
            time("起床时间（HH:mm）", \.wakeUpAnchorSchedule.wakeUpMinute),
            number("清醒总时长（小时）", \.wakeUpAnchorSchedule.awakeHours, 1...24),
            number("睡前过渡（小时）", \.wakeUpAnchorSchedule.transitionHours, 0...24),
            integer("日间色温（K）", \.wakeUpAnchorSchedule.dayKelvin, kelvin),
            number("日间亮度（%）", \.wakeUpAnchorSchedule.dayBrightness, brightness, unit: 0.01),
            integer("夜间色温（K）", \.wakeUpAnchorSchedule.nightKelvin, kelvin),
            number("夜间亮度（%）", \.wakeUpAnchorSchedule.nightBrightness, brightness, unit: 0.01),
            heading("定时曲线"),
            time("入夜时间（HH:mm）", \.timedSchedule.nightStartMinute),
            time("日出时间（HH:mm）", \.timedSchedule.nightEndMinute),
            integer("过渡（分钟）", \.timedSchedule.transitionMinutes, 0...720),
            integer("日间色温（K）", \.timedSchedule.dayKelvin, kelvin),
            number("日间亮度（%）", \.timedSchedule.dayBrightness, brightness, unit: 0.01),
            integer("夜间色温（K）", \.timedSchedule.nightKelvin, kelvin),
            number("夜间亮度（%）", \.timedSchedule.nightBrightness, brightness, unit: 0.01),
            heading("暗室与 Night Shift"),
            toggle("启用暗室双低联动", \.eyeShieldConfig.darkRoomCouplingEnabled),
            integer("触发色温阈值（K）", \.eyeShieldConfig.darkRoomCouplingThresholdKelvin, kelvin),
            number("最大降亮比例（%）", \.eyeShieldConfig.darkRoomMaxBrightnessReduction, 0...100, unit: 0.01),
            choice("Night Shift 冲突策略", ["冲突时提示并允许手动切换", "自动暂避 Night Shift"],
                   get: { $0.settings.yieldToNightShift ? 1 : 0 }) { owner, index in
                owner.edit { $0.yieldToNightShift = index == 1 }
            },
            heading("单屏校准")
        ] + calibrationRows()
    }

    private var selectedDisplay: UUID? {
        let index = displayMenu.indexOfSelectedItem
        return displays.indices.contains(index) ? displays[index].id : nil
    }

    private func refreshDisplays() {
        guard !dryDisplay else { return }
        let online: [OnlineDisplay] = NSScreen.screens.compactMap { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                  let id = DisplayController.displayUUID(for: number.uint32Value) else { return nil }
            return OnlineDisplay(id: id, name: screen.localizedName)
        }
        if online != displays {
            let previous = selectedDisplay
            displays = online
            displayMenu.removeAllItems()
            for (index, display) in displays.enumerated() {
                displayMenu.addItem(withTitle: "\(index + 1) · \(display.name)")
            }
            displayMenu.selectItem(at: displays.firstIndex { $0.id == previous } ?? (displays.isEmpty ? -1 : 0))
        }
        displayMenu.isEnabled = !displays.isEmpty
        calibrationFields.isHidden = displays.isEmpty
        displayUUID.stringValue = selectedDisplay?.uuidString ?? "没有可校准的在线显示器"
    }

    private func calibrationRows() -> [NSView] {
        guard !dryDisplay else { return [detail("干运行模式下无法预览显示器校准。")] }
        bind(displayMenu) { owner, _ in owner.refresh() }
        let kelvin = numberField("色温偏移（K）", -1500...1500, integral: true, get: {
            Double($0.calibration.kelvinDelta)
        }, set: { owner, value in owner.editCalibration { $0.kelvinDelta = Int(value) } })
        let brightness = numberField("亮度倍率", 0.5...1.5, get: { $0.calibration.brightnessScale },
                                     set: { owner, value in owner.editCalibration { $0.brightnessScale = value } })
        calibrationFields.orientation = .vertical
        calibrationFields.alignment = .width
        calibrationFields.spacing = 9
        calibrationFields.addArrangedSubview(row("色温偏移（K）", kelvin))
        calibrationFields.addArrangedSubview(row("亮度倍率", brightness))
        let reset = ActionButton("重置全部校准") { [weak self] in
            guard let self = self else { return }
            self.onChange(self.settings, [:])
        }
        refreshers.append { reset.isEnabled = !$0.calibrations.isEmpty }
        return [row("在线显示器", displayMenu), displayUUID, calibrationFields, reset]
    }

    private var calibration: DisplayCalibrationOffset {
        selectedDisplay.flatMap { calibrations[$0] } ?? DisplayCalibrationOffset()
    }

    private func editCalibration(_ change: (inout DisplayCalibrationOffset) -> Void) {
        guard let id = selectedDisplay else { return }
        var offsets = calibrations
        var current = calibration
        change(&current)
        offsets[id] = current
        onChange(settings, offsets)
    }

    private func whitelistTab() -> [NSView] {
        let fullscreen = BundleWhitelist()
        let color = BundleWhitelist(reserved: LumenSettings.defaultColorBundleIDs)
        fullscreen.onChange = { [weak self] ids in self?.edit { $0.excludedFullscreenBundleIDs = ids } }
        color.onChange = { [weak self] ids in self?.edit { $0.excludedColorBundleIDs = ids } }
        fullscreenList = fullscreen
        colorList = color
        return [heading("全屏退避白名单"), fullscreen,
                heading("专业色彩退避白名单"), detail("内置专业软件（只读）"),
                detail(LumenSettings.defaultColorBundleIDs.sorted().joined(separator: "\n")),
                detail("用户自定义"), color]
    }

    private func generalTab() -> [NSView] {
        let modes = StatusBarDisplayMode.allCases
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "开发版"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        let finder = ActionButton("在 Finder 中打开配置目录") { [weak self] in
            if let directory = self?.configDirectory { NSWorkspace.shared.open(directory) }
        }
        finder.isEnabled = configDirectory != nil
        let reset = ActionButton("恢复默认设置…") { [weak self] in self?.confirmReset() }
        startupNotice.maximumNumberOfLines = 0
        reportStartup(nil)
        return [
            choice("状态栏样式", ["环 + 倒计时", "仅环", "纯图标"],
                   get: { modes.firstIndex(of: $0.settings.statusBarMode) ?? 0 }) { owner, index in
                owner.edit { $0.statusBarMode = modes[index] }
            },
            toggle("全局应急复位热键", \.globalResetHotkeyEnabled),
            detail("按 Cmd + Ctrl + Option + R 立即恢复系统色彩并关闭休息遮罩。"),
            toggle("登录时启动 LumenRest", \.launchAtLogin), startupNotice,
            heading("版本与存储"),
            detail("LumenRest \(version)" + (build.map { "（\($0)）" } ?? "")),
            detail("~/Library/Application Support/LumenRest"), finder, reset
        ]
    }

    private func resetToDefaults() {
        var defaults = LumenSettings()
        defaults.launchAtLogin = settings.launchAtLogin
        onChange(defaults, [:])
    }

    private func confirmReset() {
        guard let window = window else { return }
        let alert = NSAlert()
        alert.messageText = "恢复默认设置？"
        alert.informativeText = "此操作会清除自定义白名单和显示器校准，并恢复应用内所有偏好设置（不影响系统登录启动项）。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "恢复默认")
        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertSecondButtonReturn { self?.resetToDefaults() }
        }
    }

    // The smoke test drives the same controls and action handlers as a user.
    func submitBundleID(_ id: String, color: Bool = false) {
        let list = color ? colorList : fullscreenList
        list?.submit(id)
    }

    func submitIdleAndPreBreak(t1Minutes: Double, preBreakSeconds: Double) {
        idleShortField?.stringValue = String(t1Minutes)
        if let field = idleShortField { changeControl(field) }
        if let field = preBreakField {
            field.stringValue = String(preBreakSeconds)
            changeControl(field)
        }
    }

    func submitLaunchAtLogin(_ enabled: Bool) {
        guard let control = startupSwitch else { return }
        control.state = enabled ? .on : .off
        changeControl(control)
    }

    func submitResetDefaults() {
        resetToDefaults()
    }

    var launchAtLogin: Bool { settings.launchAtLogin }
}

private final class BundleWhitelist: NSView, NSTableViewDataSource, NSTableViewDelegate {
    var onChange: (Set<String>) -> Void = { _ in }

    private let reserved: Set<String>
    private let table = NSTableView()
    private let input = NSTextField()
    private let notice = label(size: 11, color: .systemOrange)
    private let remove = ActionButton("移除选中项") {}
    private var items: [String] = []

    init(reserved: Set<String> = []) {
        self.reserved = reserved
        super.init(frame: .zero)
        let scroller = NSScrollView()
        scroller.hasVerticalScroller = true
        scroller.autohidesScrollers = true
        scroller.borderType = .bezelBorder
        scroller.documentView = table
        scroller.heightAnchor.constraint(equalToConstant: 100).isActive = true

        let idColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("BundleID"))
        idColumn.title = "Bundle ID"
        table.addTableColumn(idColumn)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.setAccessibilityLabel("白名单 Bundle ID")
        table.delegate = self
        table.dataSource = self

        input.placeholderString = "com.example.app"
        input.setAccessibilityLabel("手动输入 Bundle ID")
        input.target = self
        input.action = #selector(addInput)
        let add = ActionButton("添加") { [weak self] in self?.addInput() }
        let browse = ActionButton("选择 .app 应用…") { [weak self] in self?.chooseBundle() }
        let running = ActionButton("从当前运行应用添加") {}
        running.actionHandler = { [weak self, weak running] in
            if let button = running { self?.showRunningApps(from: button) }
        }
        remove.actionHandler = { [weak self] in
            guard let self = self, self.items.indices.contains(self.table.selectedRow) else { return }
            var next = Set(self.items)
            next.remove(self.items[self.table.selectedRow])
            self.report(nil)
            self.onChange(next)
        }
        remove.isEnabled = false
        let methods = stack([browse, running, remove], axis: .horizontal)
        methods.setContentHuggingPriority(.required, for: .horizontal)
        let controls = stack([methods, NSView()], axis: .horizontal)
        let column = stack([scroller, controls, stack([input, add], axis: .horizontal), notice], spacing: 6)
        column.alignment = .width
        report(nil)
        pin(column, inside: self, horizontal: 0, vertical: 0)
    }

    required init?(coder: NSCoder) { nil }

    func update(_ ids: Set<String>) {
        let sorted = ids.sorted()
        guard items != sorted else { return }
        let selected = items.indices.contains(table.selectedRow) ? items[table.selectedRow] : nil
        items = sorted
        table.reloadData()
        if let selected = selected, let index = items.firstIndex(of: selected) {
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        } else {
            table.deselectAll(nil)
        }
        remove.isEnabled = items.indices.contains(table.selectedRow)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        label(items[row], size: 12)
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        remove.isEnabled = items.indices.contains(table.selectedRow)
    }

    func submit(_ id: String) {
        input.stringValue = id
        addInput()
    }

    @objc private func addInput() {
        if add(input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)) { input.stringValue = "" }
    }

    @discardableResult
    private func add(_ id: String) -> Bool {
        guard !id.isEmpty,
              id.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({ !$0.isEmpty }),
              id.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
                                  (97...122).contains($0) || $0 == 45 || $0 == 46 }) else {
            report("请输入有效的 Bundle ID，例如 com.example.app。")
            return false
        }
        guard !reserved.contains(id), !items.contains(id) else {
            report("此应用已在白名单中。")
            return false
        }
        report(nil)
        onChange(Set(items).union([id]))
        if let index = items.firstIndex(of: id) {
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            table.scrollRowToVisible(index)
        }
        return true
    }

    private func report(_ message: String?) {
        notice.stringValue = message ?? ""
        notice.isHidden = message == nil
    }

    private func chooseBundle() {
        guard let window = window else { return }
        let panel = NSOpenPanel()
        panel.title = "选择应用"
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let self = self else { return }
            guard let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier else {
                self.report("无法读取所选应用的 Bundle ID。")
                return
            }
            self.add(id)
        }
    }

    private func showRunningApps(from button: NSButton) {
        let menu = NSMenu()
        var ids: Set<String> = []
        let apps = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil }
            .sorted { ($0.localizedName ?? "").localizedStandardCompare($1.localizedName ?? "") == .orderedAscending }
        for app in apps {
            guard let id = app.bundleIdentifier, ids.insert(id).inserted else { continue }
            let item = menu.addItem(withTitle: "\(app.localizedName ?? id) · \(id)",
                                    action: #selector(addRunningApp(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = id
        }
        if menu.items.isEmpty { menu.addItem(withTitle: "当前没有可添加的运行应用", action: nil, keyEquivalent: "") }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height), in: button)
    }

    @objc private func addRunningApp(_ item: NSMenuItem) {
        if let id = item.representedObject as? String { add(id) }
    }
}

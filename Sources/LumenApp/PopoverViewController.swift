import AppKit
import LumenCore

private final class PopoverDocumentView: NSView {
    override var isFlipped: Bool { true }
}

final class PopoverViewController: NSViewController {
    enum Command {
        case preset(RhythmPreset), eyeShield(Bool), kelvin(Int), brightness(Double)
        case scene(Int, Double), schedule(Int), enforcement(EnforcementMode)
        case fullscreen(FullscreenPolicy), statusBar(StatusBarDisplayMode)
        case takeOver, yield, resumeColor, breakNow, pause, openPreferences, quit
    }

    var onCommand: (Command) -> Void = { _ in }
    private let content = stack([], spacing: 14)
    private let scroll = NSScrollView()
    private let stateLabel = label(size: 12, weight: .semibold, color: .secondaryLabelColor)
    private let time = label(size: 36, weight: .light, digits: true)
    private let notice = label(size: 11, color: .secondaryLabelColor)
    private let stats = label(size: 12, color: .secondaryLabelColor, digits: true)
    private let warningText = label(size: 12, weight: .medium, color: .systemOrange)
    private let emergencyText = label("已触发应急复位 · 原厂色温", size: 12, weight: .medium, color: .systemOrange)
    private let warning = stack([], spacing: 4)
    private let nightActions = stack([], axis: .horizontal)
    private let resumeColor = ActionButton("恢复护眼") {}
    private let pauseButton = ActionButton("暂停 1 小时") {}
    private let breakButton = ActionButton("立即休息") {}
    private let customInputs = stack([], spacing: 4)
    private let focusMinutes = NSTextField(string: "20")
    private let breakSeconds = NSTextField(string: "20")
    private let preset = NSPopUpButton()
    private let schedule = NSPopUpButton()
    private let enforcement = NSPopUpButton()
    private let fullscreen = NSPopUpButton()
    private let statusBar = NSPopUpButton()
    private let eyeShield = NSSwitch()
    private let kelvin = NSSlider(value: 6500, minValue: 1900, maxValue: 6500, target: nil, action: nil)
    private let brightness = NSSlider(value: 1, minValue: 0.35, maxValue: 1, target: nil, action: nil)
    private let kelvinValue = label(size: 12, weight: .medium, digits: true)
    private let brightnessValue = label(size: 12, weight: .medium, digits: true)
    private var selectedPreset: RhythmPreset?
    private var selectedEnforcement: EnforcementMode = .skippable
    private var noticeOverride: String?
    var onSizeChange: (NSSize) -> Void = { _ in }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        view.window?.resignKey()
    }

    override func loadView() {
        let background = glass(.popover)
        background.blendingMode = .withinWindow
        view = background

        let document = PopoverDocumentView()
        document.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = document
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        pin(scroll, inside: background, horizontal: 0, vertical: 0)
        content.alignment = .leading
        pin(content, inside: document, horizontal: 16, vertical: 14)
        document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor).isActive = true

        nightActions.addArrangedSubview(ActionButton("LumenRest 接管") { [weak self] in
            self?.onCommand(.takeOver)
        })
        nightActions.addArrangedSubview(ActionButton("暂避") { [weak self] in self?.onCommand(.yield) })
        resumeColor.actionHandler = { [weak self] in self?.onCommand(.resumeColor) }
        [emergencyText, resumeColor, warningText, nightActions].forEach(warning.addArrangedSubview)
        warning.alignment = .leading
        warning.isHidden = true
        add(card(warning, tint: .systemOrange))

        connect(preset, items: ["20-20-20", "番茄专注", "深度工作", "自定义"], action: #selector(changePreset))
        let header = stack([stateLabel, time, preset, customInputs], spacing: 5)
        header.alignment = .leading
        let apply = ActionButton("应用时长") { [weak self] in self?.applyCustom() }
        for field in [focusMinutes, breakSeconds] {
            field.widthAnchor.constraint(equalToConstant: 56).isActive = true
            field.alignment = .right
            field.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        }
        let customNotice = label(size: 11, color: .systemOrange)
        customNotice.isHidden = true
        [row("专注 · 分钟", focusMinutes), row("休息 · 秒", breakSeconds), apply, customNotice]
            .forEach(customInputs.addArrangedSubview)
        customInputs.alignment = .leading
        customInputs.isHidden = true
        add(header)

        eyeShield.target = self
        eyeShield.action = #selector(changeShield)
        for (slider, action) in [(kelvin, #selector(changeKelvin)), (brightness, #selector(changeBrightness))] {
            slider.target = self
            slider.action = action
            slider.isContinuous = true
            slider.controlSize = .small
            slider.widthAnchor.constraint(equalToConstant: 154).isActive = true
        }
        let scenes = stack([
            scene("办公 6500K", 6500, 1), scene("护眼 4200K", 4200, 0.9),
            scene("夜间 2800K", 2800, 0.70), scene("暗室 2200K", 2200, 0.45)
        ], axis: .horizontal, spacing: 3)
        connect(schedule, items: ["起床锚定", "定时曲线", "手动固定"], action: #selector(changeSchedule))
        let colors = stack([
            row("护眼色彩", eyeShield), notice,
            sliderRow("色温", kelvin, kelvinValue), sliderRow("亮度", brightness, brightnessValue),
            scenes, row("日程", schedule)
        ], spacing: 6)
        add(card(colors))

        connect(enforcement, items: ["可跳过", "强制"], action: #selector(changeEnforcement))
        connect(fullscreen, items: ["全屏穿透", "白名单角落 HUD", "白名单延后"], action: #selector(changeFullscreen))
        connect(statusBar, items: ["环 + 倒计时", "仅环", "纯图标"], action: #selector(changeStatusBar))
        let policies = stack([row("休息模式", enforcement), row("全屏策略", fullscreen),
                              row("状态栏样式", statusBar)], spacing: 5)
        add(card(policies))
        stats.maximumNumberOfLines = 2
        add(stats)

        breakButton.actionHandler = { [weak self] in self?.onCommand(.breakNow) }
        pauseButton.actionHandler = { [weak self] in self?.onCommand(.pause) }
        let quit = ActionButton("退出 LumenRest") { [weak self] in self?.onCommand(.quit) }
        let preferences = ActionButton("偏好设置…") { [weak self] in self?.onCommand(.openPreferences) }
        for button in [breakButton, pauseButton, preferences, quit] { button.controlSize = .small }
        add(stack([breakButton, pauseButton], axis: .horizontal, spacing: 6))
        add(stack([preferences, quit], axis: .horizontal, spacing: 6))
    }

    func update(reading: StatusReading, settings: LumenSettings, values: EyeShieldOutput,
                suppression: String?, stats record: DailyRecord, nightShift: Bool, emergency: Bool) {
        if !isViewLoaded { loadView() }
        stateLabel.stringValue = reading.title
        time.stringValue = reading.timeText
        pauseButton.title = reading.kind == .paused ? "恢复" : "暂停 1 小时"
        let inBreak = reading.kind == .resting
        pauseButton.isEnabled = !inBreak
        breakButton.isEnabled = !inBreak
        preset.isEnabled = !inBreak
        customInputs.isHidden = inBreak || preset.indexOfSelectedItem != 3
        if selectedPreset != settings.preset {
            selectedPreset = settings.preset
            switch settings.preset {
            case .twentyTwentyTwenty: preset.selectItem(at: 0)
            case .pomodoro: preset.selectItem(at: 1)
            case .deepWork: preset.selectItem(at: 2)
            case .custom: preset.selectItem(at: 3)
            }
            focusMinutes.stringValue = String(format: "%g", settings.preset.focusSeconds / 60)
            breakSeconds.stringValue = String(format: "%g", settings.preset.shortBreakSeconds)
            customInputs.isHidden = inBreak || preset.indexOfSelectedItem != 3
        }
        eyeShield.state = settings.eyeShieldConfig.isEnabled ? .on : .off
        switch settings.eyeShieldConfig.mode {
        case .wakeUpAnchor: schedule.selectItem(at: 0)
        case .scheduled: schedule.selectItem(at: 1)
        case .manual: schedule.selectItem(at: 2)
        }
        kelvin.doubleValue = Double(values.kelvin)
        brightness.doubleValue = values.brightness
        kelvinValue.stringValue = "\(values.kelvin)K"
        brightnessValue.stringValue = "\(Int((values.brightness * 100).rounded()))%"
        let note = noticeOverride ?? suppression
        notice.isHidden = note == nil
        notice.stringValue = note ?? ""
        selectedEnforcement = settings.arbiterConfig.enforcementMode
        enforcement.selectItem(at: selectedEnforcement == .skippable ? 0 : 1)
        fullscreen.selectItem(at: Self.fullscreenModes.firstIndex(of: settings.arbiterConfig.fullscreenPolicy) ?? 0)
        statusBar.selectItem(at: StatusBarDisplayMode.allCases.firstIndex(of: settings.statusBarMode) ?? 0)
        let minutes = Int(min(max(0, record.totalFocusSeconds / 60), Double(Int32.max)))
        stats.stringValue = "今日用眼  \(minutes / 60)h \(minutes % 60)m\n休息 \(record.completedBreaks)  ·  离开 \(record.naturalBreaks)  ·  眨眼 \(record.blinkPromptsShown)"
        let conflict = nightShift && !settings.yieldToNightShift
        warning.superview?.isHidden = !emergency && !conflict
        warning.isHidden = !emergency && !conflict
        warningText.stringValue = "检测到系统 Night Shift 开启，可能叠黄"
        warningText.isHidden = !conflict
        nightActions.isHidden = !conflict
        emergencyText.isHidden = !emergency
        resumeColor.isHidden = !emergency
        resize()
    }

    func report(_ message: String?) {
        noticeOverride = message
    }

    private func resize() {
        let limit = (primaryScreen?.visibleFrame.height ?? 740) - 50
        let size = NSSize(width: 320, height: min(limit, ceil(content.fittingSize.height) + 28))
        onSizeChange(size)
    }

    private func connect(_ menu: NSPopUpButton, items: [String], action: Selector) {
        menu.addItems(withTitles: items)
        menu.target = self
        menu.action = action
        menu.controlSize = .small
    }

    private func add(_ item: NSView) {
        content.addArrangedSubview(item)
        item.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
    }

    private func card(_ contents: NSView, tint: NSColor = .labelColor) -> NSView {
        let card = NSView()
        card.wantsLayer = true
        card.layer?.cornerRadius = 11
        card.layer?.backgroundColor = tint.withAlphaComponent(0.08).cgColor
        pin(contents, inside: card, horizontal: 9, vertical: 8)
        if let column = contents as? NSStackView {
            column.alignment = .leading
            for row in column.arrangedSubviews where row is NSStackView {
                row.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
            }
        }
        return card
    }

    private func row(_ title: String, _ control: NSView) -> NSStackView {
        let spacer = NSView(frame: .zero)
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let caption = label(title, size: 12)
        caption.setContentHuggingPriority(.required, for: .horizontal)
        control.setContentHuggingPriority(.required, for: .horizontal)
        let row = stack([caption, spacer, control], axis: .horizontal, spacing: 4)
        return row
    }

    private func sliderRow(_ title: String, _ slider: NSSlider, _ value: NSTextField) -> NSStackView {
        value.alignment = .right
        value.widthAnchor.constraint(equalToConstant: 47).isActive = true
        return stack([label(title, size: 12), slider, value], axis: .horizontal, spacing: 7)
    }

    private func scene(_ title: String, _ temperature: Int, _ level: Double) -> ActionButton {
        let button = ActionButton(title) { [weak self] in self?.onCommand(.scene(temperature, level)) }
        button.bezelStyle = .roundRect
        button.font = .systemFont(ofSize: 10)
        button.controlSize = .mini
        return button
    }

    private static let fullscreenModes: [FullscreenPolicy] = [.overlayThrough, .cornerHUDForExcluded, .deferForExcluded]

    @objc private func changePreset() {
        let builtIn: [RhythmPreset] = [.twentyTwentyTwenty, .pomodoro, .deepWork]
        let index = preset.indexOfSelectedItem
        if builtIn.indices.contains(index) { onCommand(.preset(builtIn[index])) }
        customInputs.isHidden = index != 3
        resize()
    }

    private func applyCustom() {
        let validation = customInputs.arrangedSubviews.last as? NSTextField
        guard let focus = Double(focusMinutes.stringValue.trimmingCharacters(in: .whitespaces)),
              let rest = Double(breakSeconds.stringValue.trimmingCharacters(in: .whitespaces)),
              (1.0 / 60...1440).contains(focus), (1...86_400).contains(rest) else {
            validation?.stringValue = "请输入有效的专注分钟和休息秒数"
            validation?.isHidden = false
            resize()
            return
        }
        validation?.isHidden = true
        let longBreak: Double?
        let rounds: Int?
        if case .custom(_, _, let priorLong, let priorRounds) = selectedPreset {
            (longBreak, rounds) = (priorLong, priorRounds)
        } else {
            (longBreak, rounds) = (nil, nil)
        }
        onCommand(.preset(.custom(focusSeconds: focus * 60, shortBreakSeconds: rest,
                                  longBreakSeconds: longBreak, roundsBeforeLongBreak: rounds)))
    }

    @objc private func changeShield() { onCommand(.eyeShield(eyeShield.state == .on)) }
    @objc private func changeKelvin() { onCommand(.kelvin(Int(kelvin.doubleValue.rounded()))) }
    @objc private func changeBrightness() { onCommand(.brightness(brightness.doubleValue)) }
    @objc private func changeSchedule() { onCommand(.schedule(schedule.indexOfSelectedItem)) }
    @objc private func changeEnforcement() {
        let skippable = enforcement.indexOfSelectedItem == 0
        guard skippable != (selectedEnforcement == .skippable) else { return }
        onCommand(.enforcement(skippable ? .skippable : .defaultEnforced))
    }
    @objc private func changeFullscreen() { onCommand(.fullscreen(Self.fullscreenModes[fullscreen.indexOfSelectedItem])) }
    @objc private func changeStatusBar() { onCommand(.statusBar(StatusBarDisplayMode.allCases[statusBar.indexOfSelectedItem])) }
}

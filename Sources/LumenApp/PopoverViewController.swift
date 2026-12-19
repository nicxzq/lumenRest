import AppKit
import LumenCore

private final class PopoverDocumentView: NSView {
    override var isFlipped: Bool { true }
}

private final class RhythmProgressView: NSView {
    private let fillLayer = CALayer()
    var progress = 0.0 {
        didSet { if oldValue != progress { needsLayout = true } }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 2
        layer?.masksToBounds = true
        fillLayer.cornerRadius = 2
        layer?.addSublayer(fillLayer)
        updateLayerColors()
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fillLayer.frame = CGRect(x: 0, y: 0, width: bounds.width * min(1, max(0, progress)), height: bounds.height)
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() { updateLayerColors() }

    private func updateLayerColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.28).cgColor
            fillLayer.backgroundColor = NSColor.controlAccentColor.cgColor
        }
    }
}

private final class OnboardingBannerView: NSView {
    private let progress = CapsuleActionButton()
    private let title = label(size: 13, weight: .semibold)
    private let body = NSTextField(wrappingLabelWithString: "")
    private let back = CapsuleActionButton()
    private let advance = CapsuleActionButton(emphasized: true)
    private let skip = ActionButton("") {}

    init(onBack: @escaping () -> Void, onAdvance: @escaping () -> Void, onSkip: @escaping () -> Void) {
        super.init(frame: .zero)
        progress.isEnabled = false
        back.actionHandler = onBack
        advance.actionHandler = onAdvance
        skip.actionHandler = onSkip
        skip.controlSize = .small
        skip.bezelStyle = .inline
        body.font = .systemFont(ofSize: 11)
        body.textColor = .secondaryLabelColor
        let header = stack([progress, NSView(), skip], axis: .horizontal)
        let footer = stack([NSView(), back, advance], axis: .horizontal, spacing: 5)
        let column = stack([header, title, body, footer], spacing: 5)
        column.alignment = .width
        let card = HIGCardView(tint: .controlAccentColor)
        pin(column, inside: card, horizontal: 10, vertical: 8)
        pin(card, inside: self, horizontal: 0, vertical: 0)
    }

    required init?(coder: NSCoder) { nil }

    func update(step: Int) {
        let copy = L10n.onboardingSteps[step]
        progress.title = L10n.onboardingProgress(step)
        title.stringValue = copy.title
        body.stringValue = copy.body
        back.title = L10n.onboardingBack
        back.isHidden = step == 0
        advance.title = step == 2 ? L10n.onboardingDone : L10n.onboardingNext
        skip.title = L10n.onboardingSkip
    }
}

final class PopoverViewController: NSViewController {
    enum Command {
        case preset(RhythmPreset), eyeShield(Bool), kelvin(Int), brightness(Double)
        case scene(Int, Double), schedule(Int), enforcement(EnforcementMode)
        case fullscreen(FullscreenPolicy), statusBar(StatusBarDisplayMode)
        case language(AppLanguage), background(BreakBackgroundStyle), onboardingStep(Int), completeOnboarding, revisitOnboarding
        case takeOver, yield, resumeColor, breakNow, pause, openPreferences, quit
    }

    var onCommand: (Command) -> Void = { _ in }
    var onSizeChange: (NSSize) -> Void = { _ in }
    private let content = stack([], spacing: 8)
    private let stateLabel = label(size: 12, weight: .semibold, color: .secondaryLabelColor)
    private let stateIcon = IconBadgeView("eye", color: .systemIndigo, size: 26)
    private let time = label(size: 34, weight: .light, digits: true)
    private let progress = RhythmProgressView()
    private let notice = NSTextField(wrappingLabelWithString: "")
    private let stats = label(size: 11, color: .secondaryLabelColor, digits: true)
    private let warningText = NSTextField(wrappingLabelWithString: "")
    private let emergencyText = NSTextField(wrappingLabelWithString: "")
    private let warningCard = HIGCardView(tint: .systemOrange)
    private let eyeCard = HIGCardView()
    private let hero = HIGCardView()
    private let nightActions = stack([], axis: .horizontal, spacing: 4)
    private let resumeColor = CapsuleActionButton()
    private let pauseButton = CapsuleActionButton()
    private let breakButton = CapsuleActionButton(emphasized: true)
    private let customToggle = CapsuleActionButton()
    private var customExpanded = true
    private let customInputs = stack([], spacing: 4)
    private let focusMinutes = NSTextField(string: "20")
    private let breakSeconds = NSTextField(string: "20")
    private let validation = NSTextField(wrappingLabelWithString: "")
    private let preset = NSPopUpButton()
    private let schedule = NSPopUpButton()
    private let enforcement = NSPopUpButton()
    private let fullscreen = NSPopUpButton()
    private let statusBar = NSPopUpButton()
    private let background = NSPopUpButton()
    private let languageButton = CapsuleActionButton()
    private let eyeShield = NSSwitch()
    private let kelvin = NSSlider(value: 6500, minValue: 1900, maxValue: 6500, target: nil, action: nil)
    private let brightness = NSSlider(value: 1, minValue: 0.35, maxValue: 1, target: nil, action: nil)
    private let kelvinValue = label(size: 12, weight: .medium, digits: true)
    private let brightnessValue = label(size: 12, weight: .medium, digits: true)
    private let scenes = [(6500, 1.0), (4200, 0.9), (2800, 0.70), (2200, 0.45)]
    private var sceneButtons: [CapsuleActionButton] = []
    private var selectedPreset: RhythmPreset?
    private var selectedEnforcement: EnforcementMode = .skippable
    private var noticeOverride: (() -> String)?
    private var localizers: [() -> Void] = []
    private var language: AppLanguage = .system
    private var currentKind: StatusReading.Kind?
    private(set) var onboardingStep = 0
    private(set) var onboardingVisible = false

    private lazy var onboarding = OnboardingBannerView(onBack: { [weak self] in
        guard let self = self else { return }
        self.onCommand(.onboardingStep(self.onboardingStep - 1))
    }, onAdvance: { [weak self] in self?.advanceOnboarding() },
       onSkip: { [weak self] in self?.onCommand(.completeOnboarding) })

    override func loadView() {
        let material = glass(.popover)
        material.blendingMode = .withinWindow
        view = material
        let scroll = NSScrollView()
        let document = PopoverDocumentView()
        document.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = document
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        pin(scroll, inside: material, horizontal: 0, vertical: 0)
        content.alignment = .width
        pin(content, inside: document, horizontal: 14, vertical: 14)
        document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor).isActive = true

        [onboarding, hero, warningCard, eyeCard].forEach(content.addArrangedSubview)
        onboarding.isHidden = true
        buildHero()
        buildWarning()
        buildEyeShield()
        buildPolicies()
        buildFooter()
        relocalize()
    }

    private func buildHero() {
        connect(preset, { L10n.presetOptions }, #selector(changePreset))
        breakButton.actionHandler = { [weak self] in self?.onCommand(.breakNow) }
        pauseButton.actionHandler = { [weak self] in self?.onCommand(.pause) }
        let status = stack([stack([stateIcon, stateLabel], axis: .horizontal, spacing: 5), time], spacing: 0)
        status.alignment = .leading
        stateLabel.lineBreakMode = .byTruncatingTail
        let actions = stack([breakButton, pauseButton], spacing: 4)
        actions.alignment = .width
        let heroRow = stack([status, NSView(), actions], axis: .horizontal, spacing: 5)
        progress.heightAnchor.constraint(equalToConstant: 4).isActive = true

        for field in [focusMinutes, breakSeconds] {
            field.widthAnchor.constraint(equalToConstant: 54).isActive = true
            field.alignment = .right
            field.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        }
        validation.font = .systemFont(ofSize: 11)
        validation.textColor = .systemOrange
        validation.isHidden = true
        localizers.append { [validation] in validation.stringValue = L10n.invalidDuration }
        customToggle.actionHandler = { [weak self] in
            guard let self = self else { return }
            self.customExpanded.toggle()
            self.updateCustomVisibility()
            self.resize()
        }
        let presetRow = row({ L10n.rhythmPreset }, preset, symbol: "timer")
        presetRow.addArrangedSubview(customToggle)
        let apply = localizedButton({ L10n.applyDuration }) { [weak self] in self?.applyCustom() }
        customInputs.alignment = .width
        [row({ L10n.focusMinutes }, focusMinutes), row({ L10n.breakSeconds }, breakSeconds), apply, validation]
            .forEach(customInputs.addArrangedSubview)
        fill(hero, [heroRow, progress, presetRow, customInputs])
    }

    private func buildWarning() {
        nightActions.addArrangedSubview(localizedButton({ L10n.takeOver }) { [weak self] in self?.onCommand(.takeOver) })
        nightActions.addArrangedSubview(localizedButton({ L10n.yield }) { [weak self] in self?.onCommand(.yield) })
        bind(resumeColor, { L10n.resumeEyeShield })
        resumeColor.actionHandler = { [weak self] in self?.onCommand(.resumeColor) }
        for view in [warningText, emergencyText] {
            view.font = .systemFont(ofSize: 11, weight: .medium)
        }
        localizers.append { [warningText, emergencyText] in
            warningText.stringValue = L10n.nightShiftConflict
            emergencyText.stringValue = L10n.emergencyResetBanner
        }
        let messages = stack([emergencyText, resumeColor, warningText, nightActions], spacing: 4)
        messages.alignment = .leading
        let badge = IconBadgeView("exclamationmark.triangle.fill", color: .systemOrange)
        fill(warningCard, [stack([badge, messages], axis: .horizontal, spacing: 7)])
    }

    private func buildEyeShield() {
        eyeShield.target = self
        eyeShield.action = #selector(changeShield)
        for (slider, action) in [(kelvin, #selector(changeKelvin)), (brightness, #selector(changeBrightness))] {
            slider.target = self
            slider.action = action
            slider.isContinuous = true
            slider.controlSize = .small
        }
        notice.font = .systemFont(ofSize: 11)
        notice.textColor = .secondaryLabelColor
        for (index, scene) in scenes.enumerated() {
            let button = localizedButton({ L10n.sceneOptions[index] }) { [weak self] in
                self?.onCommand(.scene(scene.0, scene.1))
            }
            sceneButtons.append(button)
        }
        let sceneRow = stack(sceneButtons, axis: .horizontal, spacing: 4)
        sceneRow.distribution = .fillEqually
        connect(schedule, { L10n.scheduleOptions }, #selector(changeSchedule))
        fill(eyeCard, [
            row({ L10n.eyeShield }, eyeShield, badge: IconBadgeView("sun.max.fill", color: .systemOrange)),
            notice,
            sliderRow({ L10n.colorTemperature }, symbol: "thermometer.sun", kelvin, kelvinValue),
            sliderRow({ L10n.brightness }, symbol: "sun.min", brightness, brightnessValue),
            sceneRow, row({ L10n.schedule }, schedule, symbol: "calendar")
        ])
    }

    private func buildPolicies() {
        connect(enforcement, { L10n.breakModeOptions }, #selector(changeEnforcement))
        connect(fullscreen, { L10n.compactFullscreenOptions }, #selector(changeFullscreen))
        connect(background, { L10n.backgroundOptions }, #selector(changeBackground))
        connect(statusBar, { L10n.statusBarOptions }, #selector(changeStatusBar))
        let card = HIGCardView()
        fill(card, [row({ L10n.breakMode }, enforcement, symbol: "moon"),
                    row({ L10n.fullscreenPolicy }, fullscreen, symbol: "macwindow"),
                    row({ L10n.backgroundStyle }, background, symbol: "photo"),
                    row({ L10n.statusBarStyle }, statusBar, symbol: "menubar.rectangle")])
        content.addArrangedSubview(card)
    }

    private func buildFooter() {
        stats.maximumNumberOfLines = 2
        content.addArrangedSubview(stats)
        languageButton.image = symbolImage("globe", size: 12)
        languageButton.imagePosition = .imageLeading
        languageButton.actionHandler = { [weak self] in self?.showLanguageMenu() }
        let guide = localizedButton({ L10n.revisitOnboarding }, symbol: "questionmark.circle", iconOnly: true) {
            [weak self] in self?.onCommand(.revisitOnboarding)
        }
        let preferences = localizedButton({ L10n.preferences }, symbol: "gearshape") {
            [weak self] in self?.onCommand(.openPreferences)
        }
        let quit = localizedButton({ L10n.quitShort }, symbol: "power") { [weak self] in self?.onCommand(.quit) }
        content.addArrangedSubview(stack([languageButton, guide, NSView(), preferences, quit], axis: .horizontal, spacing: 3))
    }

    func relocalize() {
        guard isViewLoaded else { return }
        localizers.forEach { $0() }
        onboarding.update(step: onboardingStep)
        languageButton.title = L10n.current == .zhHans ? "中文" : "EN"
        languageButton.setAccessibilityLabel(L10n.language + " · " + L10n.languageTitle(language))
        breakButton.title = L10n.compactStartBreak
        breakButton.setAccessibilityLabel(L10n.startBreak)
        pauseButton.title = currentKind == .paused ? L10n.resume : L10n.pauseForHour
        updateCustomVisibility()
        resize()
    }

    func update(reading: StatusReading, settings: LumenSettings, values: EyeShieldOutput,
                suppression: String?, stats record: DailyRecord, nightShift: Bool, emergency: Bool,
                onboardingStep: Int) {
        _ = view
        if reading.kind != currentKind {
            switch reading.kind {
            case .focus: stateIcon.update("timer", color: .systemIndigo)
            case .preBreak: stateIcon.update("eye.fill", color: .systemOrange)
            case .resting: stateIcon.update("moon.fill", color: .systemTeal)
            default: stateIcon.update("pause.fill", color: .systemGray)
            }
            currentKind = reading.kind
        }
        stateLabel.stringValue = reading.title
        time.stringValue = reading.timeText
        progress.progress = reading.progress
        pauseButton.title = reading.kind == .paused ? L10n.resume : L10n.pauseForHour
        let inBreak = reading.kind == .resting
        [pauseButton, breakButton, preset].forEach { $0.isEnabled = !inBreak }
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
        }
        updateCustomVisibility()
        eyeShield.state = settings.eyeShieldConfig.isEnabled ? .on : .off
        let manual: Bool
        switch settings.eyeShieldConfig.mode {
        case .wakeUpAnchor: schedule.selectItem(at: 0); manual = false
        case .scheduled: schedule.selectItem(at: 1); manual = false
        case .manual: schedule.selectItem(at: 2); manual = true
        }
        kelvin.doubleValue = Double(values.kelvin)
        brightness.doubleValue = values.brightness
        kelvinValue.stringValue = "\(values.kelvin)K"
        brightnessValue.stringValue = "\(Int((values.brightness * 100).rounded()))%"
        for (index, scene) in scenes.enumerated() {
            sceneButtons[index].setEmphasized(manual && values.kelvin == scene.0 && abs(values.brightness - scene.1) < 0.005)
        }
        let note = noticeOverride?() ?? suppression
        notice.isHidden = note == nil
        notice.stringValue = note ?? ""
        selectedEnforcement = settings.arbiterConfig.enforcementMode
        enforcement.selectItem(at: selectedEnforcement == .skippable ? 0 : 1)
        fullscreen.selectItem(at: Self.fullscreenModes.firstIndex(of: settings.arbiterConfig.fullscreenPolicy) ?? 0)
        statusBar.selectItem(at: StatusBarDisplayMode.allCases.firstIndex(of: settings.statusBarMode) ?? 0)
        background.selectItem(at: BreakBackgroundStyle.allCases.firstIndex(of: settings.breakBackgroundStyle) ?? 0)
        language = settings.language
        languageButton.setAccessibilityLabel(L10n.language + " · " + L10n.languageTitle(language))
        let minutes = Int(min(max(0, record.totalFocusSeconds / 60), Double(Int32.max)))
        stats.stringValue = L10n.todayStats(minutes: minutes, completed: record.completedBreaks,
                                          natural: record.naturalBreaks, blinks: record.blinkPromptsShown)
        let conflict = nightShift && !settings.yieldToNightShift
        warningCard.isHidden = !emergency && !conflict
        warningText.isHidden = !conflict
        nightActions.isHidden = !conflict
        emergencyText.isHidden = !emergency
        resumeColor.isHidden = !emergency

        let wasVisible = onboardingVisible
        onboardingVisible = !settings.hasCompletedOnboarding
        self.onboardingStep = onboardingStep
        onboarding.update(step: onboardingStep)
        onboarding.isHidden = !onboardingVisible
        eyeCard.setHighlighted(onboardingVisible && onboardingStep == 0)
        hero.setHighlighted(onboardingVisible && onboardingStep == 1)
        breakButton.setOnboardingHighlight(onboardingVisible && onboardingStep == 2)
        _ = wasVisible
        resize()
    }

    func report(_ message: (() -> String)?) { noticeOverride = message }

    func advanceOnboarding() {
        guard onboardingVisible else { return }
        onCommand(onboardingStep == 2 ? .completeOnboarding : .onboardingStep(onboardingStep + 1))
    }

    func skipOnboarding() { onCommand(.completeOnboarding) }

    private func resize() {
        let limit = (primaryScreen?.visibleFrame.height ?? 740) - 50
        onSizeChange(NSSize(width: 336, height: min(limit, ceil(content.fittingSize.height) + 28)))
    }

    private func connect(_ menu: NSPopUpButton, _ items: @escaping () -> [String], _ action: Selector) {
        localizers.append { replaceTitles(menu, with: items()) }
        menu.target = self
        menu.action = action
        menu.controlSize = .small
        menu.widthAnchor.constraint(lessThanOrEqualToConstant: 166).isActive = true
    }

    private func fill(_ card: HIGCardView, _ rows: [NSView]) {
        let column = stack(rows, spacing: 5)
        column.alignment = .width
        pin(column, inside: card, horizontal: 10, vertical: 8)
    }

    private func row(_ title: @escaping () -> String, _ control: NSView,
                     symbol: String? = nil, badge: IconBadgeView? = nil) -> NSStackView {
        let caption = label(size: 11, weight: badge == nil ? .regular : .semibold)
        localizers.append {
            caption.stringValue = title()
            control.setAccessibilityLabel(title())
        }
        var views: [NSView] = []
        if let badge = badge { views.append(badge) }
        if let symbol = symbol { views.append(makeIcon(symbol)) }
        views += [caption, NSView(), control]
        return stack(views, axis: .horizontal, spacing: 5)
    }

    private func makeIcon(_ symbol: String) -> NSImageView {
        let icon = NSImageView()
        icon.image = symbolImage(symbol, size: 12)
        icon.contentTintColor = .secondaryLabelColor
        icon.widthAnchor.constraint(equalToConstant: 16).isActive = true
        return icon
    }

    private func sliderRow(_ title: @escaping () -> String, symbol: String,
                           _ slider: NSSlider, _ value: NSTextField) -> NSStackView {
        value.alignment = .right
        value.widthAnchor.constraint(equalToConstant: 42).isActive = true
        let icon = makeIcon(symbol)
        localizers.append {
            icon.toolTip = title()
            slider.setAccessibilityLabel(title())
        }
        return stack([icon, slider, value], axis: .horizontal, spacing: 6)
    }

    private func localizedButton(_ title: @escaping () -> String, symbol: String? = nil,
                                 iconOnly: Bool = false, action: @escaping () -> Void) -> CapsuleActionButton {
        let button = CapsuleActionButton(action: action)
        if let symbol = symbol {
            button.image = symbolImage(symbol, size: 12)
            button.imagePosition = iconOnly ? .imageOnly : .imageLeading
        }
        bind(button, title, iconOnly: iconOnly)
        return button
    }

    private func bind(_ button: NSButton, _ title: @escaping () -> String, iconOnly: Bool = false) {
        localizers.append {
            if !iconOnly { button.title = title() }
            button.toolTip = title()
            button.setAccessibilityLabel(title())
        }
    }

    private func showLanguageMenu() {
        let menu = NSMenu()
        for (index, option) in AppLanguage.allCases.enumerated() {
            let item = menu.addItem(withTitle: L10n.languageTitle(option), action: #selector(changeLanguage(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            item.state = option == language ? .on : .off
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: languageButton.bounds.maxY), in: languageButton)
    }

    private static let fullscreenModes: [FullscreenPolicy] = [.overlayThrough, .cornerHUDForExcluded, .deferForExcluded]

    @objc private func changePreset() {
        let builtIn: [RhythmPreset] = [.twentyTwentyTwenty, .pomodoro, .deepWork]
        let index = preset.indexOfSelectedItem
        if builtIn.indices.contains(index) { onCommand(.preset(builtIn[index])) }
        if index == 3 {
            customExpanded = true
            if onboardingVisible && onboardingStep == 1 { advanceOnboarding() }
        }
        updateCustomVisibility()
        resize()
    }

    private func updateCustomVisibility() {
        let custom = currentKind != .resting && preset.indexOfSelectedItem == 3
        customToggle.isHidden = !custom
        customToggle.image = symbolImage(customExpanded ? "chevron.up" : "chevron.down", size: 10)
        customToggle.imagePosition = .imageOnly
        let caption = customExpanded ? L10n.collapseDuration : L10n.expandDuration
        customToggle.toolTip = caption
        customToggle.setAccessibilityLabel(caption)
        customInputs.isHidden = !custom || !customExpanded
    }

    private func applyCustom() {
        guard let focus = Double(focusMinutes.stringValue.trimmingCharacters(in: .whitespaces)),
              let rest = Double(breakSeconds.stringValue.trimmingCharacters(in: .whitespaces)),
              (1.0 / 60...1440).contains(focus), (1...86_400).contains(rest) else {
            validation.isHidden = false
            resize()
            return
        }
        validation.isHidden = true
        onCommand(.preset(.custom(focusSeconds: focus * 60, shortBreakSeconds: rest,
                                  longBreakSeconds: selectedPreset?.longBreakSeconds,
                                  roundsBeforeLongBreak: selectedPreset?.roundsBeforeLongBreak)))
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
    @objc private func changeBackground() { onCommand(.background(BreakBackgroundStyle.allCases[background.indexOfSelectedItem])) }
    @objc private func changeLanguage(_ item: NSMenuItem) { onCommand(.language(AppLanguage.allCases[item.tag])) }
}

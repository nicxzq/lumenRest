import AppKit
import LumenCore
import LumenDisplay
import UniformTypeIdentifiers

private final class PreferencesDocumentView: NSView {
    override var isFlipped: Bool { true }
}

private final class SidebarRowView: NSView {
    private let badge: IconBadgeView
    private let titleField = label(size: 12, weight: .medium)
    private var trackingArea: NSTrackingArea?
    private var isHovered = false
    private var isPressed = false
    var onSelect: () -> Void = {}

    var isSelected = false {
        didSet {
            setAccessibilityValue(isSelected ? 1 : 0)
            updateLayerColors()
        }
    }

    var title: String {
        get { titleField.stringValue }
        set {
            titleField.stringValue = newValue
            setAccessibilityLabel(newValue)
            toolTip = newValue
        }
    }

    var isTitleTruncated: Bool {
        guard !titleField.stringValue.isEmpty else { return false }
        return titleField.intrinsicContentSize.width > titleField.bounds.width + 0.5
    }

    init(symbol: String, color: NSColor, onSelect: @escaping () -> Void) {
        self.badge = IconBadgeView(symbol, color: color, size: 20)
        self.onSelect = onSelect
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
        heightAnchor.constraint(equalToConstant: 32).isActive = true

        titleField.lineBreakMode = .byTruncatingTail
        titleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        titleField.translatesAutoresizingMaskIntoConstraints = false
        badge.translatesAutoresizingMaskIntoConstraints = false
        addSubview(badge)
        addSubview(titleField)
        NSLayoutConstraint.activate([
            badge.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            badge.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleField.leadingAnchor.constraint(equalTo: badge.trailingAnchor, constant: 8),
            titleField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            titleField.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityValue(0)
        updateLayerColors()
    }

    required init?(coder: NSCoder) { nil }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { updateLayerColors() }
    override func viewDidChangeEffectiveAppearance() { updateLayerColors() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

    override func accessibilityPerformPress() -> Bool {
        onSelect()
        return true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea = trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateLayerColors()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateLayerColors()
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        updateLayerColors()
    }

    override func mouseDragged(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        if isPressed != inside {
            isPressed = inside
            updateLayerColors()
        }
    }

    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        isPressed = false
        updateLayerColors()
        if inside { onSelect() }
    }

    private func updateLayerColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            titleField.font = .systemFont(ofSize: 12, weight: isSelected ? .semibold : .medium)
            titleField.textColor = isSelected ? .white : .labelColor
            if isSelected {
                let base = NSColor.controlAccentColor
                let fill = isPressed ? (base.blended(withFraction: 0.16, of: .black) ?? base) : base
                layer?.backgroundColor = fill.cgColor
            } else if isPressed {
                layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.11).cgColor
            } else if isHovered {
                layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.055).cgColor
            } else {
                layer?.backgroundColor = NSColor.clear.cgColor
            }
        }
    }
}

private final class ScheduleTimePicker: NSDatePicker {
    override func scrollWheel(with event: NSEvent) {
        if let scroll = enclosingScrollView { scroll.scrollWheel(with: event) }
        else { super.scrollWheel(with: event) }
    }
}

final class PreferencesWindowController: NSWindowController, NSWindowDelegate, NSTabViewDelegate {
    var onChange: (LumenSettings, [UUID: DisplayCalibrationOffset]?) -> Void = { _, _ in }
    var onClose: () -> Void = {}
    var onPickWallpaper: () -> Void = {}
    var onRemoveWallpaper: () -> Void = {}
    var onRevisitOnboarding: () -> Void = {}
    var onConfigurePin: (NSWindow?, @escaping (String?) -> Void) -> Void = { _, done in done(nil) }
    private let wallpaperStore: WallpaperStore
    private let clock: LumenClock
    private let solarLocation: SolarLocation
    private let smoke: Bool
    private let sidebar = glass(.sidebar)
    private var numericControls: [ObjectIdentifier: NSControl] = [:]
    private weak var solarStatus: NSTextField?
    private weak var solarControls: NSView?
    private weak var solarLocationField: NSTextField?
    private var sidebarRows: [SidebarRowView] = []
    private var localizers: [(PreferencesWindowController) -> Void] = []
    private var startupError: Error?
    private var wallpaperError: Error?
    private let wallpaperNotice = NSTextField(wrappingLabelWithString: "")

    private let tabs = NSTabView()
    private let dryDisplay: Bool
    private let configDirectory: URL?
    private var settings = LumenSettings()
    private var manualColor = (kelvin: 6500, brightness: 1.0)
    private var calibrations: [UUID: DisplayCalibrationOffset] = [:]
    private var actions: [ObjectIdentifier: (PreferencesWindowController, NSControl) -> Void] = [:]
    private var refreshers: [(PreferencesWindowController) -> Void] = []
    private let startupNotice = NSTextField(wrappingLabelWithString: "")
    private var displays: [OnlineDisplay] = []
    private let displayMenu = NSPopUpButton()
    private let displayUUID = label(size: 11, color: .secondaryLabelColor, digits: true)
    private let calibrationFields = fullWidthStack([], spacing: 9)
    private var fullscreenList: BundleWhitelist?
    private var colorList: BundleWhitelist?
    private var idleShortField: NSTextField?
    private var preBreakField: NSTextField?
    private var startupSwitch: NSSwitch?
    private var cardColumns: [NSStackView] = []

    private struct OnlineDisplay: Equatable {
        let id: UUID
        let name: String
    }

    init(dryDisplay: Bool, configDirectory: URL?, wallpaperStore: WallpaperStore,
         clock: LumenClock, solarLocation: SolarLocation, smoke: Bool) {
        self.wallpaperStore = wallpaperStore
        self.dryDisplay = dryDisplay
        self.configDirectory = configDirectory
        self.clock = clock
        self.solarLocation = solarLocation
        self.smoke = smoke
        let visible = primaryScreen?.visibleFrame.size ?? NSSize(width: 680, height: 562)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: min(680, visible.width),
                                                  height: min(520, max(1, visible.height - 42))),
                              styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        super.init(window: window)
        window.isReleasedWhenClosed = false
        window.delegate = self
        let content = NSView()
        window.contentView = content
        tabs.tabViewType = .noTabsNoBorder
        sidebar.blendingMode = .withinWindow
        sidebar.translatesAutoresizingMaskIntoConstraints = false
        let divider = DividerView(vertical: true)
        divider.translatesAutoresizingMaskIntoConstraints = false
        tabs.translatesAutoresizingMaskIntoConstraints = false
        tabs.setContentHuggingPriority(.init(1), for: .horizontal)
        tabs.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        let navigation = column([])
        navigation.spacing = 4
        let icons = ["timer", "sun.max.fill", "app.badge.checkmark", "gearshape.fill", "info.circle"]
        let colors: [NSColor] = [.systemIndigo, .systemOrange, .systemPurple, .systemGray, .systemTeal]
        for index in icons.indices {
            tabs.addTabViewItem(NSTabViewItem(identifier: index))
            let row = SidebarRowView(symbol: icons[index], color: colors[index]) { [weak self] in
                self?.selectTab(at: index)
            }
            sidebarRows.append(row)
            navigation.addFullWidthSubview(row)
        }
        navigation.translatesAutoresizingMaskIntoConstraints = false
        sidebar.addSubview(navigation)
        content.addSubview(sidebar)
        content.addSubview(divider)
        content.addSubview(tabs)
        NSLayoutConstraint.activate([
            sidebar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            sidebar.topAnchor.constraint(equalTo: content.topAnchor),
            sidebar.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            sidebar.widthAnchor.constraint(equalToConstant: 202),
            navigation.topAnchor.constraint(equalTo: sidebar.topAnchor, constant: 14),
            navigation.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 10),
            navigation.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -10),
            divider.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            divider.topAnchor.constraint(equalTo: content.topAnchor),
            divider.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            tabs.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
            tabs.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            tabs.topAnchor.constraint(equalTo: content.topAnchor),
            tabs.bottomAnchor.constraint(equalTo: content.bottomAnchor)
        ])
        tabs.delegate = self
        loadTab(at: 0)
        relocalize()
        updateSidebarSelection()
        window.center()
    }

    required init?(coder: NSCoder) { nil }

    func open() {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.makeKey()
    }

    func windowWillClose(_ notification: Notification) {
        window?.contentView = nil
        onClose()
    }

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

    func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        updateSidebarSelection()
    }

    private func updateSidebarSelection() {
        for (index, row) in sidebarRows.enumerated() {
            row.isSelected = index == selectedTabIndex
        }
    }

    func relocalize() {
        window?.title = L10n.preferencesTitle
        for (index, title) in L10n.preferencesSections.enumerated() {
            sidebarRows[index].title = title
            tabs.tabViewItem(at: index).label = title
        }
        localizers.forEach { $0(self) }
        fullscreenList?.relocalize()
        colorList?.relocalize()
        updateNotices()
        refresh()
    }

    private var loadedTabs: Set<Int> = []

    private func loadTab(at index: Int) {
        guard loadedTabs.insert(index).inserted else { return }
        let views: [NSView]
        switch index {
        case 0: views = rhythmTab()
        case 1: views = colorTab()
        case 2: views = whitelistTab()
        case 3: views = generalTab()
        default:
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
            let website = localizedButton({ "carlxu.cn" }) {
                NSWorkspace.shared.open(URL(string: "https://carlxu.cn")!)
            }
            let feedback = localizedButton({ L10n.tr("打开邮件", "Open Mail") }) {
                NSWorkspace.shared.open(URL(string: "mailto:xzq123@gmail.com")!)
            }
            views = [
                heading("LumenRest"),
                detail(L10n.versionLabel(version: version ?? L10n.developmentVersion, build: build)),
                website,
                heading(L10n.tr("反馈", "Feedback")),
                detail("xzq123@gmail.com"),
                feedback
            ]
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
        pin(groupedForm(views), inside: document, horizontal: 18, vertical: 14)
        tabs.tabViewItem(at: index).view = scroll
        refresh()
    }

    func update(_ next: LumenSettings, calibrations: [UUID: DisplayCalibrationOffset], manualColor: EyeShieldOutput) {
        settings = next
        self.calibrations = calibrations
        self.manualColor = (manualColor.kelvin, manualColor.brightness)
        refresh()
    }

    func reportStartup(_ error: Error?) {
        startupError = error
        updateNotices()
    }

    func reportWallpaper(_ error: Error?) {
        wallpaperError = error
        updateNotices()
    }

    private func updateNotices() {
        startupNotice.stringValue = startupError?.localizedDescription ?? ""
        startupNotice.isHidden = startupError == nil
        wallpaperNotice.stringValue = wallpaperError.map { L10n.wallpaperImportFailed($0.localizedDescription) } ?? ""
        wallpaperNotice.isHidden = wallpaperError == nil
        updateDividers()
    }

    private func refresh() {
        if loadedTabs.contains(1) { refreshDisplays() }
        refreshers.forEach { $0(self) }
        refreshSolarStatus()
        fullscreenList?.update(settings.excludedFullscreenBundleIDs)
        colorList?.update(settings.excludedColorBundleIDs)
        updateDividers()
    }

    private func updateDividers() {
        for column in cardColumns {
            var sawVisibleContent = false
            var pendingDivider: DividerView?
            for view in column.arrangedSubviews {
                if let divider = view as? DividerView {
                    divider.isHidden = true
                    if sawVisibleContent { pendingDivider = divider }
                } else if !view.isHidden {
                    if let divider = pendingDivider {
                        divider.isHidden = false
                        pendingDivider = nil
                    }
                    sawVisibleContent = true
                }
            }
        }
    }

    private func edit(_ change: (inout LumenSettings) -> Void) {
        var next = settings
        change(&next)
        onChange(next, nil)
    }

    private func column(_ views: [NSView]) -> NSStackView {
        fullWidthStack(views, spacing: 9)
    }

    private final class GroupHeading: NSTextField {}

    private func groupedForm(_ views: [NSView]) -> NSView {
        let form = column([])
        var rows: [NSView] = []
        func flush() {
            guard !rows.isEmpty else { return }
            let card = HIGCardView()
            let dividerRows = rows.enumerated().flatMap { index, row -> [NSView] in
                index == 0 ? [row] : [DividerView(), row]
            }
            let stackColumn = column(dividerRows)
            cardColumns.append(stackColumn)
            pin(stackColumn, inside: card, horizontal: 11, vertical: 9)
            form.addFullWidthSubview(card)
            rows.removeAll()
        }
        for view in views {
            if view is GroupHeading {
                flush()
                form.addFullWidthSubview(view)
            } else {
                rows.append(view)
            }
        }
        flush()
        return form
    }

    private func row(_ title: @autoclosure @escaping () -> String, _ control: NSControl, width: CGFloat = 92) -> NSView {
        if control is NSTextField {
            control.widthAnchor.constraint(equalToConstant: width).isActive = true
        } else {
            control.widthAnchor.constraint(greaterThanOrEqualToConstant: width).isActive = true
        }
        let caption = NSTextField(wrappingLabelWithString: title())
        caption.font = .systemFont(ofSize: 13)
        localizers.append { _ in
            caption.stringValue = title()
            control.setAccessibilityLabel(title())
        }
        control.setAccessibilityLabel(title())
        caption.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        control.setContentHuggingPriority(.required, for: .horizontal)
        if let adjustment = numericControls[ObjectIdentifier(control)] {
            return stack([caption, flexibleSpacer(), adjustment, control], axis: .horizontal)
        }
        return stack([caption, flexibleSpacer(), control], axis: .horizontal)
    }

    private func heading(_ title: @autoclosure @escaping () -> String) -> NSTextField {
        let heading = GroupHeading(labelWithString: title())
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        localizers.append { _ in heading.stringValue = title() }
        return heading
    }

    private func detail(_ title: @autoclosure @escaping () -> String) -> NSTextField {
        let note = NSTextField(wrappingLabelWithString: title())
        localizers.append { _ in note.stringValue = title() }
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

    private func toggle(_ title: @autoclosure @escaping () -> String, _ key: WritableKeyPath<LumenSettings, Bool>) -> NSView {
        let control = NSSwitch()
        if key == \.launchAtLogin { startupSwitch = control }
        bind(control) { owner, _ in owner.edit { $0[keyPath: key] = control.state == .on } }
        refreshers.append { owner in control.state = owner.settings[keyPath: key] ? .on : .off }
        return row(title(), control, width: 0)
    }

    private func choice(_ title: @autoclosure @escaping () -> String, _ items: @autoclosure @escaping () -> [String],
                        get: @escaping (PreferencesWindowController) -> Int,
                        set: @escaping (PreferencesWindowController, Int) -> Void) -> NSView {
        let menu = NSPopUpButton()
        menu.addItems(withTitles: items())
        menu.controlSize = .small
        menu.setAccessibilityLabel(title())
        localizers.append { _ in
            replaceTitles(menu, with: items())
            menu.setAccessibilityLabel(title())
        }
        bind(menu) { owner, _ in set(owner, menu.indexOfSelectedItem) }
        refreshers.append { owner in menu.selectItem(at: get(owner)) }
        return row(title(), menu)
    }

    private func field(_ title: @autoclosure @escaping () -> String,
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
        field.setAccessibilityLabel(title())
        localizers.append { _ in field.setAccessibilityLabel(title()) }
        return field
    }

    private func numberField(_ title: @autoclosure @escaping () -> String, _ bounds: ClosedRange<Double>, integral: Bool = false,
                             sliderStep: Double? = nil,
                             get: @escaping (PreferencesWindowController) -> Double,
                             set: @escaping (PreferencesWindowController, Double) -> Void) -> NSTextField {
        let inputField = field(title(), value: { String(format: "%.8g", get($0)) }) { owner, input in
            guard let value = Double(input), bounds.contains(value),
                  !integral || value.rounded() == value else { return false }
            // Identical formatted values preserve full precision in older settings.
            if value != Double(String(format: "%.8g", get(owner))) { set(owner, value) }
            return true
        }
        let span = bounds.upperBound - bounds.lowerBound
        let increment: Double = integral ? (span >= 1000 ? 50 : 1) : (span <= 2 ? 0.01 : 1)
        let adjustment: NSControl
        if sliderStep != nil || (integral && span >= 1000 && bounds.lowerBound < 0) ||
            (integral && bounds.lowerBound == Double(EyeShieldConstants.minKelvin)) {
            let slider = NSSlider(value: bounds.lowerBound, minValue: bounds.lowerBound,
                                  maxValue: bounds.upperBound, target: nil, action: nil)
            slider.isContinuous = false
            slider.widthAnchor.constraint(equalToConstant: 88).isActive = true
            adjustment = slider
        } else {
            let stepper = NSStepper()
            stepper.minValue = bounds.lowerBound
            stepper.maxValue = bounds.upperBound
            stepper.increment = increment
            stepper.valueWraps = false
            adjustment = stepper
        }
        adjustment.setAccessibilityLabel(title())
        localizers.append { _ in adjustment.setAccessibilityLabel(title()) }
        bind(adjustment) { owner, sender in
            let raw = sender.doubleValue
            let value: Double
            if let step = sliderStep {
                let stepsPerUnit = 1 / step
                value = (raw * stepsPerUnit).rounded() / stepsPerUnit
            } else {
                value = integral ? raw.rounded() : raw
            }
            // Discard the old draft before the adjustment is applied. Refresh
            // writes the committed value back into the now-idle text field.
            if inputField.currentEditor() != nil { inputField.abortEditing() }
            set(owner, min(bounds.upperBound, max(bounds.lowerBound, value)))
            sender.doubleValue = get(owner)
        }
        refreshers.append { owner in
            adjustment.doubleValue = get(owner)
            adjustment.isEnabled = inputField.isEnabled
        }
        numericControls[ObjectIdentifier(inputField)] = adjustment
        return inputField
    }

    private func number(_ title: @autoclosure @escaping () -> String, _ key: WritableKeyPath<LumenSettings, Double>,
                        _ bounds: ClosedRange<Double>, unit: Double = 1) -> NSView {
        let percentage = unit == 0.01
        return row(title(), numberField(title(), bounds, sliderStep: percentage ? 1 : nil,
                                        get: { percentage ? $0.settings[keyPath: key] * 100 : $0.settings[keyPath: key] / unit },
                                        set: { owner, value in owner.edit { $0[keyPath: key] = percentage ? value / 100 : value * unit } }))
    }

    private func integer(_ title: @autoclosure @escaping () -> String, _ key: WritableKeyPath<LumenSettings, Int>,
                         _ bounds: ClosedRange<Int>) -> NSView {
        row(title(), numberField(title(), Double(bounds.lowerBound)...Double(bounds.upperBound), integral: true,
                               get: { Double($0.settings[keyPath: key]) },
                               set: { owner, value in owner.edit { $0[keyPath: key] = Int(value) } }))
    }

    private func time(_ title: @autoclosure @escaping () -> String, _ key: WritableKeyPath<LumenSettings, Int>) -> NSView {
        let picker = ScheduleTimePicker()
        picker.datePickerStyle = .textFieldAndStepper
        picker.datePickerElements = .hourMinute
        picker.setAccessibilityLabel(title())
        localizers.append { _ in picker.setAccessibilityLabel(title()) }
        let reference = Date(timeIntervalSince1970: 0)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        picker.calendar = calendar
        picker.timeZone = calendar.timeZone
        bind(picker) { owner, _ in
            let time = calendar.dateComponents([.hour, .minute], from: picker.dateValue)
            guard let hour = time.hour, let minute = time.minute else { return }
            owner.edit { $0[keyPath: key] = hour * 60 + minute }
        }
        refreshers.append { owner in
            let minutes = owner.settings[keyPath: key]
            let value = reference.addingTimeInterval(Double(minutes) * 60)
            if picker.currentEditor() == nil && picker.dateValue != value { picker.dateValue = value }
        }
        return row(title(), picker)
    }

    func refreshSolarStatus() {
        guard let label = solarStatus else { return }
        let hidden = !SolarLocation.usesSolarSchedule(settings)
        let visibilityChanged = (solarControls?.isHidden != hidden) || (label.isHidden != hidden)
        solarControls?.isHidden = hidden
        label.isHidden = hidden
        if visibilityChanged { updateDividers() }
        guard !hidden else { return }
        let message: String
        switch settings.eyeShieldConfig.isEnabled ? solarLocation.status(at: clock.currentDate, calendar: clock.calendar) : .disabled {
        case .disabled: message = L10n.solarDisabled
        case .authorizing: message = L10n.solarAuthorizing
        case .denied: message = L10n.solarDenied
        case let .proxyMismatch(city): message = L10n.solarProxyMismatch(city)
        case let .lookupFailed(query): message = L10n.solarLookupFailed(query)
        case .unavailable: message = L10n.solarUnavailable
        case let .ready(sunrise, sunset, locationLabel):
            message = L10n.solarTimes(sunrise: sunrise, sunset: sunset, label: locationLabel)
        }
        if label.stringValue != message { label.stringValue = message }
    }

    func submitSolarLocation(_ input: String) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        solarLocationField?.abortEditing()
        solarLocationField?.stringValue = trimmed
        guard !trimmed.isEmpty else {
            solarLocation.clearTransientFailure()
            edit { $0.solarCoordinates = nil }
            return
        }
        let lang = settings.language.resolved()
        solarLocation.resolveInput(trimmed, language: lang) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let coords):
                self.solarLocation.clearTransientFailure()
                self.edit { $0.solarCoordinates = coords }
            case .failure(let error):
                self.solarLocation.reportLookupFailure(error.query)
            }
        }
    }

    private func rhythmTab() -> [NSView] {
        let presets: [RhythmPreset] = [.twentyTwentyTwenty, .pomodoro, .deepWork]
        let preset = choice(L10n.rhythmPreset, L10n.presetOptions,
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
            customDuration(L10n.focusMinutesField, 1.0 / 60...1440, get: { $0.focusSeconds / 60 }) { $0.focus = $1 * 60 },
            customDuration(L10n.shortBreakSeconds, 1...86_400, get: { $0.shortBreakSeconds }) { $0.short = $1 },
            customDuration(L10n.longBreakMinutes, 0...1440, get: { ($0.longBreakSeconds ?? 0) / 60 }) {
                $0.long = $1 == 0 ? nil : $1 * 60
            },
            customDuration(L10n.longBreakRounds, 0...1000, integral: true,
                           get: { Double($0.roundsBeforeLongBreak ?? 0) }) {
                $0.rounds = $1 == 0 ? nil : Int($1)
            }
        ])
        refreshers.append { custom.isHidden = presets.contains($0.settings.preset) }
        let preBreak = numberField(L10n.preBreakSeconds, 1...3600, get: { $0.settings.preBreakDurationSeconds }) {
            owner, value in owner.edit { $0.preBreakDurationSeconds = value }
        }
        preBreakField = preBreak
        let t1 = numberField(L10n.idleShortThreshold, 1.0 / 60...1440,
                             get: { $0.settings.idleConfig.shortIdleThresholdSeconds / 60 }) { owner, value in
            owner.edit {
                $0.idleConfig.shortIdleThresholdSeconds = value * 60
                $0.idleConfig.longIdleThresholdSeconds = max(value * 60, $0.idleConfig.longIdleThresholdSeconds)
            }
        }
        idleShortField = t1
        let t2 = numberField(L10n.idleLongThreshold, 1.0 / 60...1440,
                             get: { $0.settings.idleConfig.longIdleThresholdSeconds / 60 }) { owner, value in
            owner.edit { $0.idleConfig.longIdleThresholdSeconds = max($0.idleConfig.shortIdleThresholdSeconds, value * 60) }
        }
        let effective = detail("")
        refreshers.append { owner in
            let seconds = owner.settings.idleConfig.effectiveLongIdleThreshold(for: owner.settings.preset.maxBreakDuration)
            effective.stringValue = L10n.effectiveIdleThreshold(minutes: seconds / 60)
        }
        let enforcement = choice(L10n.breakMode, L10n.breakModeOptions,
                                 get: { $0.settings.arbiterConfig.enforcementMode == .skippable ? 0 : 1 }) {
            owner, index in
            let skippable = index == 0
            guard skippable != (owner.settings.arbiterConfig.enforcementMode == .skippable) else { return }
            owner.edit { $0.arbiterConfig.enforcementMode = skippable ? .skippable : .defaultEnforced }
        }
        let escapeField = numberField(L10n.holdToExitSeconds, 1...60, get: { owner in
            if case .enforced(let seconds) = owner.settings.arbiterConfig.enforcementMode { return seconds }
            return 5
        }, set: { owner, value in owner.edit { $0.arbiterConfig.enforcementMode = .enforced(escapeHoldSeconds: value) } })
        refreshers.append { owner in
            let enabled = owner.settings.arbiterConfig.enforcementMode != .skippable
            escapeField.isEnabled = enabled
            owner.numericControls[ObjectIdentifier(escapeField)]?.isEnabled = enabled
        }
        let policies: [FullscreenPolicy] = [.overlayThrough, .cornerHUDForExcluded, .deferForExcluded]
        return [heading(L10n.rhythm), preset, custom, row(L10n.preBreakSeconds, preBreak),
                heading(L10n.blinkPrompts), toggle(L10n.enableBlinkPrompts, \.blinkConfig.enabled),
                number(L10n.blinkInterval, \.blinkConfig.intervalSeconds, 1.0 / 60...1440, unit: 60),
                number(L10n.blinkDuration, \.blinkConfig.durationSeconds, 0.5...60),
                heading(L10n.idle), row(L10n.idleShortThreshold, t1),
                row(L10n.idleLongThreshold, t2), effective,
                heading(L10n.breakPolicy),
                number(L10n.typingGraceWindow, \.arbiterConfig.typingGraceWindowSeconds, 0...3600),
                number(L10n.maxTypingGrace, \.arbiterConfig.maxTypingGraceSeconds, 0...3600),
                number(L10n.meetingCooldown, \.arbiterConfig.meetingCooldownSeconds, 0...3600),
                number(L10n.maxDeferral, \.arbiterConfig.maxTotalDeferredSeconds, 0...1440, unit: 60),
                enforcement, row(L10n.holdToExitSeconds, escapeField),
                choice(L10n.fullscreenPolicy, L10n.fullscreenOptions,
                       get: { policies.firstIndex(of: $0.settings.arbiterConfig.fullscreenPolicy) ?? 0 }) {
                    owner, index in owner.edit { $0.arbiterConfig.fullscreenPolicy = policies[index] }
                }]
    }

    private func customDuration(_ title: @autoclosure @escaping () -> String, _ bounds: ClosedRange<Double>, integral: Bool = false,
                                get: @escaping (RhythmPreset) -> Double,
                                set: @escaping (inout (focus: Double, short: Double, long: Double?, rounds: Int?), Double) -> Void) -> NSView {
        row(title(), numberField(title(), bounds, integral: integral, get: { get($0.settings.preset) }) { owner, value in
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
        let manualNote = detail(L10n.manualScheduleNote)
        let solarNote = detail("")
        solarStatus = solarNote
        let locationField = NSTextField()
        locationField.controlSize = .small
        locationField.font = .systemFont(ofSize: 13)
        locationField.placeholderString = L10n.solarLocationPlaceholder
        locationField.setAccessibilityLabel(L10n.solarLocationPlaceholder)
        locationField.setContentHuggingPriority(.init(1), for: .horizontal)
        locationField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        localizers.append { _ in
            locationField.placeholderString = L10n.solarLocationPlaceholder
            locationField.setAccessibilityLabel(L10n.solarLocationPlaceholder)
        }
        bind(locationField) { owner, _ in owner.submitSolarLocation(locationField.stringValue) }
        solarLocationField = locationField
        let setLocationButton = localizedButton({ L10n.solarSetButton }) { [weak self] in
            guard let self = self else { return }
            self.submitSolarLocation(self.solarLocationField?.stringValue ?? "")
        }
        setLocationButton.controlSize = .small
        setLocationButton.setContentHuggingPriority(.required, for: .horizontal)
        setLocationButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        let autoLocateButton = localizedButton({ L10n.solarAutoLocateButton }) { [weak self] in
            guard let self = self else { return }
            self.solarLocationField?.abortEditing()
            self.solarLocation.autoLocate(calendar: self.clock.calendar, at: self.clock.currentDate) { [weak self] result in
                guard let self = self else { return }
                if case .success(let coords) = result {
                    self.edit { $0.solarCoordinates = coords }
                }
            }
        }
        autoLocateButton.controlSize = .small
        autoLocateButton.setContentHuggingPriority(.required, for: .horizontal)
        autoLocateButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        let locationRow = stack([locationField, setLocationButton, autoLocateButton], axis: .horizontal, spacing: 6)
        let solarStack = column([locationRow, solarNote])
        solarControls = solarStack
        refreshers.append { owner in
            guard let field = owner.solarLocationField, field.currentEditor() == nil else { return }
            let display: String
            if let coords = owner.settings.solarCoordinates, coords.isValid {
                display = (coords.label?.isEmpty == false ? coords.label : nil) ?? coords.formattedCoordinates
            } else {
                display = ""
            }
            if field.stringValue != display { field.stringValue = display }
        }
        let manualKelvin = numberField(L10n.manualKelvin, Double(kelvin.lowerBound)...Double(kelvin.upperBound), integral: true, get: { owner in
            if case .manual(let value, _) = owner.settings.eyeShieldConfig.mode { return Double(value) }
            return Double(owner.manualColor.kelvin)
        }, set: { owner, value in
            owner.edit { $0.eyeShieldConfig.mode = .manual(kelvin: Int(value), brightness: owner.manualColor.brightness) }
        })
        let manualBrightness = numberField(L10n.manualBrightness, brightness, sliderStep: 1, get: { owner in
            if case .manual(_, let value) = owner.settings.eyeShieldConfig.mode { return value * 100 }
            return owner.manualColor.brightness * 100
        }, set: { owner, value in
            owner.edit { $0.eyeShieldConfig.mode = .manual(kelvin: owner.manualColor.kelvin, brightness: value / 100) }
        })
        let manualControls = column([manualNote, row(L10n.manualKelvin, manualKelvin), row(L10n.manualBrightness, manualBrightness)])
        refreshers.append { owner in
            if case .manual = owner.settings.eyeShieldConfig.mode { manualControls.isHidden = false }
            else { manualControls.isHidden = true }
        }
        return [
            toggle(L10n.enableEyeShield, \.eyeShieldConfig.isEnabled),
            choice(L10n.currentMode, L10n.scheduleOptions, get: {
                switch $0.settings.eyeShieldConfig.mode {
                case .wakeUpAnchor: return 0
                case .scheduled: return $0.settings.useSolarSchedule == true ? 3 : 1
                case .manual: return 2
                }
            }, set: { owner, index in
                owner.edit { $0.applyEyeShieldScheduleKind(index, fallbackManual: owner.manualColor) }
            }),
            solarStack, manualControls,
            heading(L10n.scheduleWakeUp),
            time(L10n.wakeTime, \.wakeUpAnchorSchedule.wakeUpMinute),
            number(L10n.awakeHours, \.wakeUpAnchorSchedule.awakeHours, 1...24),
            number(L10n.bedtimeTransition, \.wakeUpAnchorSchedule.transitionHours, 0...24),
            integer(L10n.dayKelvin, \.wakeUpAnchorSchedule.dayKelvin, kelvin),
            number(L10n.dayBrightness, \.wakeUpAnchorSchedule.dayBrightness, brightness, unit: 0.01),
            integer(L10n.nightKelvin, \.wakeUpAnchorSchedule.nightKelvin, kelvin),
            number(L10n.nightBrightness, \.wakeUpAnchorSchedule.nightBrightness, brightness, unit: 0.01),
            heading(L10n.scheduleTimed),
            time(L10n.nightStart, \.timedSchedule.nightStartMinute),
            time(L10n.nightEnd, \.timedSchedule.nightEndMinute),
            integer(L10n.transitionMinutes, \.timedSchedule.transitionMinutes, 0...720),
            integer(L10n.dayKelvin, \.timedSchedule.dayKelvin, kelvin),
            number(L10n.dayBrightness, \.timedSchedule.dayBrightness, brightness, unit: 0.01),
            integer(L10n.nightKelvin, \.timedSchedule.nightKelvin, kelvin),
            number(L10n.nightBrightness, \.timedSchedule.nightBrightness, brightness, unit: 0.01),
            heading(L10n.darkRoomAndNightShift),
            toggle(L10n.enableDarkRoomCoupling, \.eyeShieldConfig.darkRoomCouplingEnabled),
            integer(L10n.darkRoomThreshold, \.eyeShieldConfig.darkRoomCouplingThresholdKelvin, kelvin),
            number(L10n.darkRoomMaxReduction, \.eyeShieldConfig.darkRoomMaxBrightnessReduction, 0...100, unit: 0.01),
            choice(L10n.nightShiftPolicy, L10n.nightShiftOptions,
                   get: { $0.settings.yieldToNightShift ? 1 : 0 }) { owner, index in
                owner.edit { $0.yieldToNightShift = index == 1 }
            },
            heading(L10n.displayCalibration)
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
        displayUUID.stringValue = selectedDisplay?.uuidString ?? L10n.noOnlineDisplays
    }

    private func calibrationRows() -> [NSView] {
        guard !dryDisplay || smoke else { return [detail(L10n.dryCalibrationUnavailable)] }
        if smoke {
            displays = [OnlineDisplay(id: UUID(), name: "Smoke Display")]
            displayMenu.addItem(withTitle: displays[0].name)
            displayMenu.selectItem(at: 0)
        }
        bind(displayMenu) { owner, _ in owner.refresh() }
        let kelvin = numberField(L10n.displayKelvinOffset, -1500...1500, integral: true, get: {
            Double($0.calibration.kelvinDelta)
        }, set: { owner, value in owner.editCalibration { $0.kelvinDelta = Int(value) } })
        let brightness = numberField(L10n.displayBrightnessScale, 0.5...1.5, sliderStep: 0.01, get: { $0.calibration.brightnessScale },
                                     set: { owner, value in owner.editCalibration { $0.brightnessScale = value } })
        calibrationFields.addFullWidthSubview(row(L10n.displayKelvinOffset, kelvin))
        calibrationFields.addFullWidthSubview(row(L10n.displayBrightnessScale, brightness))
        let reset = localizedButton({ L10n.resetCalibration }) { [weak self] in
            guard let self = self else { return }
            self.onChange(self.settings, [:])
        }
        refreshers.append { reset.isEnabled = !$0.calibrations.isEmpty }
        return [row(L10n.onlineDisplays, displayMenu), displayUUID, calibrationFields, reset]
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
        return [heading(L10n.fullscreenAllowlist), fullscreen,
                heading(L10n.colorAllowlist), detail(L10n.builtInColorApps),
                detail(LumenSettings.defaultColorBundleIDs.sorted().joined(separator: "\n")),
                detail(L10n.customColorApps), color]
    }

    private func localizedButton(_ title: @escaping () -> String, action: @escaping () -> Void) -> ActionButton {
        let button = ActionButton(title(), action: action)
        localizers.append { _ in button.title = title() }
        return button
    }

    private func generalTab() -> [NSView] {
        let modes = StatusBarDisplayMode.allCases
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        let finder = localizedButton({ L10n.openSupportDirectory }) { [weak self] in
            if let directory = self?.configDirectory { NSWorkspace.shared.open(directory) }
        }
        finder.isEnabled = configDirectory != nil
        let reset = localizedButton({ L10n.resetSettingsButton }) { [weak self] in self?.confirmReset() }
        let guidance = localizedButton({ L10n.revisitOnboarding }) { [weak self] in self?.onRevisitOnboarding() }
        startupNotice.font = .systemFont(ofSize: 12)
        startupNotice.textColor = .systemOrange
        wallpaperNotice.font = .systemFont(ofSize: 11)
        wallpaperNotice.textColor = .systemOrange
        updateNotices()
        return [
            choice(L10n.language, L10n.languageOptions,
                   get: { AppLanguage.allCases.firstIndex(of: $0.settings.language) ?? 0 }) { owner, index in
                owner.setLanguage(AppLanguage.allCases[index])
            },
            choice(L10n.statusBarStyle, L10n.statusBarOptions,
                   get: { modes.firstIndex(of: $0.settings.statusBarMode) ?? 0 }) { owner, index in
                owner.edit { $0.statusBarMode = modes[index] }
            },
            toggle(L10n.emergencyShortcut, \.globalResetHotkeyEnabled),
            detail(L10n.emergencyShortcutHelp),
            toggle(L10n.launchAtLogin, \.launchAtLogin), startupNotice, guidance,
            heading(L10n.parentLockSection)
        ] + parentLockRows() + [
            heading(L10n.breakBackgroundSection)
        ] + wallpaperRows() + [
            heading(L10n.versionAndStorage),
            detail(L10n.versionLabel(version: version ?? L10n.developmentVersion, build: build)),
            detail("~/Library/Application Support/LumenRest"), finder, reset
        ]
    }

    private func parentLockRows() -> [NSView] {
        let methods = ParentAuthMethod.allCases
        let enableSwitch = NSSwitch()
        bind(enableSwitch) { owner, _ in
            let wantEnabled = enableSwitch.state == .on
            if wantEnabled && owner.settings.parentLock.authMethod == .pinOnly && !owner.settings.parentLock.hasPinConfigured {
                owner.onConfigurePin(owner.window) { [weak owner] pin in
                    guard let owner = owner else { return }
                    if let pin = pin {
                        owner.edit {
                            _ = $0.parentLock.setPin(pin)
                            $0.parentLock.isEnabled = true
                        }
                    } else {
                        owner.refresh()
                    }
                }
            } else {
                owner.edit { $0.parentLock.isEnabled = wantEnabled }
            }
        }
        refreshers.append { owner in enableSwitch.state = owner.settings.parentLock.isEnabled ? .on : .off }

        let methodRow = choice(L10n.parentAuthMethod, L10n.parentAuthMethodOptions,
                               get: { methods.firstIndex(of: $0.settings.parentLock.authMethod) ?? 0 }) { owner, index in
            let selected = methods[index]
            if selected == .pinOnly && !owner.settings.parentLock.hasPinConfigured {
                owner.onConfigurePin(owner.window) { [weak owner] pin in
                    guard let owner = owner else { return }
                    if let pin = pin {
                        owner.edit {
                            _ = $0.parentLock.setPin(pin)
                            $0.parentLock.authMethod = .pinOnly
                        }
                    } else {
                        owner.refresh()
                    }
                }
            } else {
                owner.edit { $0.parentLock.authMethod = selected }
            }
        }

        let setPinButton = ActionButton("") { [weak self] in
            guard let self = self else { return }
            self.onConfigurePin(self.window) { [weak self] pin in
                guard let self = self, let pin = pin else { return }
                self.edit { _ = $0.parentLock.setPin(pin) }
            }
        }
        let clearPinButton = localizedButton({ L10n.parentPinClear }) { [weak self] in
            self?.edit { $0.parentLock.clearPin() }
        }
        let pinActions = stack([setPinButton, clearPinButton, flexibleSpacer()], axis: .horizontal, spacing: 8)
        let statusNote = detail("")

        let breakEscapeSwitch = NSSwitch()
        bind(breakEscapeSwitch) { owner, _ in
            owner.edit { $0.parentLock.lockBreakEscape = breakEscapeSwitch.state == .on }
        }
        let keepAliveSwitch = NSSwitch()
        bind(keepAliveSwitch) { owner, _ in
            owner.edit { $0.parentLock.keepAliveOnForceQuit = keepAliveSwitch.state == .on }
        }

        refreshers.append { owner in
            let lock = owner.settings.parentLock
            setPinButton.title = lock.hasPinConfigured ? L10n.parentPinChange : L10n.parentPinSet
            clearPinButton.isEnabled = lock.hasPinConfigured && !(lock.isEnabled && lock.authMethod == .pinOnly)
            statusNote.stringValue = L10n.parentPinStatus(configured: lock.hasPinConfigured, method: lock.authMethod)
            breakEscapeSwitch.state = lock.lockBreakEscape ? .on : .off
            breakEscapeSwitch.isEnabled = lock.isEnabled
            keepAliveSwitch.state = lock.keepAliveOnForceQuit ? .on : .off
            keepAliveSwitch.isEnabled = lock.isEnabled
        }

        return [
            row(L10n.enableParentLock, enableSwitch, width: 0),
            methodRow,
            pinActions,
            statusNote,
            row(L10n.parentLockBreakEscape, breakEscapeSwitch, width: 0),
            detail(L10n.parentLockBreakEscapeHelp),
            row(L10n.parentKeepAlive, keepAliveSwitch, width: 0),
            detail(L10n.parentKeepAliveHelp)
        ]
    }

    private func wallpaperRows() -> [NSView] {
        let styles = BreakBackgroundStyle.allCases
        let style = choice(L10n.backgroundStyle, L10n.backgroundOptions,
                           get: { styles.firstIndex(of: $0.settings.breakBackgroundStyle) ?? 0 }) { owner, index in
            owner.edit { $0.breakBackgroundStyle = styles[index] }
        }
        let image = NSImageView()
        image.imageScaling = .scaleProportionallyDown
        let preview = HIGCardView()
        preview.wantsLayer = true
        preview.layer?.cornerRadius = 10
        preview.layer?.masksToBounds = true
        preview.widthAnchor.constraint(equalToConstant: 160).isActive = true
        preview.heightAnchor.constraint(equalToConstant: 96).isActive = true
        pin(image, inside: preview, horizontal: 1, vertical: 1)
        let choose = ActionButton("") { [weak self] in self?.onPickWallpaper() }
        let remove = localizedButton({ L10n.wallpaperRemove }) { [weak self] in self?.onRemoveWallpaper() }
        let buttons = stack([choose, remove], spacing: 5)
        buttons.alignment = .leading
        let body = stack([preview, buttons, flexibleSpacer()], axis: .horizontal)
        let hint = detail(L10n.wallpaperHint)
        let unset = detail(L10n.wallpaperUnset)
        let controls = column([body, hint, unset])
        var loadedFilename: String?
        refreshers.append { owner in
            let filename = owner.settings.customBreakImageFilename
            if filename != loadedFilename {
                loadedFilename = filename
                image.image = owner.wallpaperStore.loadCGImage(filename: filename, maxPixelSize: 320)
                    .map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
            }
            choose.title = filename == nil ? L10n.wallpaperChoose : L10n.wallpaperReplace
            remove.isEnabled = filename != nil
            unset.isHidden = image.image != nil
            controls.isHidden = owner.settings.breakBackgroundStyle != .customImage && filename == nil
        }
        return [style, controls, wallpaperNotice]
    }

    private func setLanguage(_ language: AppLanguage) { edit { $0.language = language } }

    func smokeLayoutIssues() -> [String] {
        window?.contentView?.layoutSubtreeIfNeeded()
        guard let content = window?.contentView,
              let scroll = tabs.selectedTabViewItem?.view as? NSScrollView,
              let document = scroll.documentView else { return ["missing selected preference form"] }
        var issues: [String] = []

        let expectedTabsWidth = content.bounds.width - sidebar.bounds.width - 1
        if abs(tabs.bounds.width - expectedTabsWidth) > 1 {
            issues.append("tabs width \(tabs.bounds.width) did not fill right pane \(expectedTabsWidth)")
        }
        if abs(document.bounds.width - scroll.contentView.bounds.width) > 1 {
            issues.append("document width \(document.bounds.width) did not match scroll content \(scroll.contentView.bounds.width)")
        }
        if let form = document.subviews.first {
            let expectedFormWidth = document.bounds.width - 36
            if abs(form.bounds.width - expectedFormWidth) > 1 {
                issues.append("form width \(form.bounds.width) did not fill document \(expectedFormWidth)")
            }
        }
        let sidebarExpectedWidth = sidebar.bounds.width - 20
        for (index, row) in sidebarRows.enumerated() {
            if abs(row.bounds.width - sidebarExpectedWidth) > 1 {
                issues.append("sidebar row \(index) width \(row.bounds.width) != \(sidebarExpectedWidth)")
            }
            if row.isTitleTruncated {
                issues.append("sidebar row \(index) title truncated: \(row.title)")
            }
        }

        func check(_ parent: NSView) {
            for child in parent.subviews where !child.isHidden {
                let rect = child.alignmentRect(forFrame: child.frame)
                if rect.minX < parent.bounds.minX - 0.5 || rect.maxX > parent.bounds.maxX + 0.5 {
                    issues.append("\(type(of: child)) at \(rect) exceeds \(type(of: parent)) \(parent.bounds)")
                }
                if child is NSStackView || child is HIGCardView || child is BundleWhitelist {
                    check(child)
                }
            }
        }

        check(document)
        return issues
    }

    func smokeSelectLanguage(_ language: AppLanguage) { setLanguage(language) }

    func smokeSetCustomWallpaper(filename: String?) {
        edit {
            $0.customBreakImageFilename = filename
            $0.breakBackgroundStyle = filename == nil ? .dynamicSky : .customImage
        }
    }

    private func resetToDefaults() {
        var defaults = LumenSettings()
        defaults.launchAtLogin = settings.launchAtLogin
        defaults.language = settings.language
        defaults.hasCompletedOnboarding = true
        defaults.parentLock = settings.parentLock
        onChange(defaults, [:])
    }

    private func confirmReset() {
        guard let window = window else { return }
        let alert = NSAlert()
        alert.messageText = L10n.resetSettingsTitle
        alert.informativeText = L10n.resetSettingsMessage
        alert.addButton(withTitle: L10n.cancel)
        alert.addButton(withTitle: L10n.resetSettingsConfirm)
        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertSecondButtonReturn { self?.resetToDefaults() }
        }
    }

    // The smoke test drives the same controls and action handlers as a user.
    var smokeScrollView: NSScrollView? { tabs.selectedTabViewItem?.view as? NSScrollView }
    var smokeSolarLabel: NSTextField? { solarStatus }

    var smokeTabSubviews: [NSView] {
        func descendants(_ view: NSView) -> [NSView] {
            view.subviews.flatMap { [$0] + descendants($0) }
        }
        guard let document = smokeScrollView?.documentView else { return [] }
        return descendants(document)
    }

    func smokeAdjustment(for field: NSTextField) -> NSControl? {
        numericControls[ObjectIdentifier(field)]
    }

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
    private let scroller = NSScrollView()
    private let table = NSTableView()
    private let input = NSTextField()
    private let notice = label(size: 11, color: .systemOrange)
    private let remove = ActionButton("") {}
    private var localizers: [() -> Void] = []
    private var message: (() -> String)?
    private var items: [String] = []

    init(reserved: Set<String> = []) {
        self.reserved = reserved
        super.init(frame: .zero)
        scroller.hasVerticalScroller = true
        scroller.autohidesScrollers = true
        scroller.borderType = .bezelBorder
        scroller.documentView = table
        scroller.heightAnchor.constraint(equalToConstant: 100).isActive = true

        let idColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("BundleID"))
        idColumn.title = L10n.allowlistBundleID
        idColumn.resizingMask = .autoresizingMask
        idColumn.minWidth = 200
        table.addTableColumn(idColumn)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.setAccessibilityLabel(L10n.allowlistBundleID)
        table.delegate = self
        table.dataSource = self

        input.placeholderString = "com.example.app"
        input.setAccessibilityLabel(L10n.enterBundleID)
        input.target = self
        input.action = #selector(addInput)
        let add = ActionButton(L10n.add) { [weak self] in self?.addInput() }
        let browse = ActionButton(L10n.chooseAppButton) { [weak self] in self?.chooseBundle() }
        let running = ActionButton(L10n.addRunningApp) {}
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
        for button in [browse, running, remove, add] { button.controlSize = .small }
        let controls = stack([browse, running, flexibleSpacer()], axis: .horizontal, spacing: 4)
        let column = fullWidthStack([scroller, stack([remove, flexibleSpacer()], axis: .horizontal), controls,
                            stack([input, add], axis: .horizontal), notice], spacing: 6)
        localizers.append { [table, input, remove] in
            idColumn.title = L10n.allowlistBundleID
            table.setAccessibilityLabel(L10n.allowlistBundleID)
            input.setAccessibilityLabel(L10n.enterBundleID)
            add.title = L10n.add
            browse.title = L10n.chooseAppButton
            running.title = L10n.addRunningApp
            remove.title = L10n.removeSelected
        }
        relocalize()
        report(nil)
        pin(column, inside: self, horizontal: 0, vertical: 0)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        let contentWidth = scroller.contentSize.width
        if contentWidth > 0 {
            if abs(table.frame.width - contentWidth) > 0.5 {
                var frame = table.frame
                frame.size.width = contentWidth
                table.frame = frame
            }
            if let column = table.tableColumns.first, abs(column.width - contentWidth) > 1 {
                table.sizeLastColumnToFit()
            }
        }
    }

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
            report { L10n.invalidBundleID }
            return false
        }
        guard !reserved.contains(id), !items.contains(id) else {
            report { L10n.duplicateBundleID }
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

    func relocalize() {
        localizers.forEach { $0() }
        notice.stringValue = message?() ?? ""
        notice.isHidden = message == nil
    }

    private func report(_ message: (() -> String)?) {
        self.message = message
        relocalize()
    }

    private func chooseBundle() {
        guard let window = window else { return }
        let panel = NSOpenPanel()
        panel.title = L10n.chooseAppTitle
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let self = self else { return }
            guard let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier else {
                self.report { L10n.missingBundleID }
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
        if menu.items.isEmpty { menu.addItem(withTitle: L10n.noRunningApps, action: nil, keyEquivalent: "") }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height), in: button)
    }

    @objc private func addRunningApp(_ item: NSMenuItem) {
        if let id = item.representedObject as? String { add(id) }
    }
}

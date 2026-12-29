import AppKit
import QuartzCore
import LumenCore

final class BreakOverlayController {
    private struct Layout: Equatable {
        let kind: BreakKind
        let presentation: BreakPresentation
        let controls: BreakControls
        let parentLockProtected: Bool
        let frames: [NSRect]
        let safeFrames: [NSRect]
    }

    private let allowSystemPresentationLock: Bool
    var onAction: (BreakAction) -> Void = { _ in }
    private var panels: [Int: RestPanel] = [:]
    private var retiring: [Int: RestPanel] = [:]
    private var layout: Layout?
    private var face: BreakFace?
    var onChangeBackground: (BreakBackgroundStyle) -> Void = { _ in }
    var onPickWallpaper: () -> Void = {}
    private var backdrops: [BreakBackdropHostView] = []
    private var background: Background?
    private var strictLockActive = false
    private var authSuspended = false
    private(set) var isSystemPresentationLocked = false
    private var spaceObserver: NSObjectProtocol?
    private var activeAppObserver: NSObjectProtocol?
    private var reasserting = false

    private struct Background: Equatable {
        let style: BreakBackgroundStyle
        let filename: String?
        let maxPixelSize: Int
    }

    var displayedBackground: BreakBackgroundStyle? { backdrops.first?.displayedStyle }
    func restoreKeyboardFocus() {
        if let main = panels[0], main.canBecomeKey { main.makeKey() }
    }

    var panelIDs: Set<ObjectIdentifier> { Set(panels.values.map(ObjectIdentifier.init)) }
    private var escapeMonitor: Any?
    private var previousEscape: TimeInterval?
    private let clockFormat = DateFormatter()
    var windowCount: Int { panels.count + retiring.count }
    var visibleCount: Int { panels.values.filter(\.isVisible).count }
    var canReceiveEscape: Bool { panels[0]?.isKeyWindow == true }

    init(allowSystemPresentationLock: Bool = true) {
        self.allowSystemPresentationLock = allowSystemPresentationLock
        clockFormat.setLocalizedDateFormatFromTemplate("HHmm")
    }

    deinit {
        removeWorkspaceObservers()
        if isSystemPresentationLocked && allowSystemPresentationLock {
            NSApp.presentationOptions = []
        }
    }

    func update(kind: BreakKind, remaining: Double, total: Double, presentation: BreakPresentation,
                controls: BreakControls, parentLockProtected: Bool = false,
                date: Date, calendar: Calendar,
                backgroundStyle: BreakBackgroundStyle, wallpaperFilename: String?, maxPixelSize: Int,
                wallpaperLoader: (String?, Int) -> CGImage?) {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { close(animated: false); return }
        let full = presentation != .cornerHUD
        let next = Layout(kind: kind, presentation: presentation, controls: controls,
                          parentLockProtected: parentLockProtected,
                          frames: screens.map(\.frame), safeFrames: screens.map(\.visibleFrame))
        let rebuild = layout != next
        if rebuild {
            close(animated: false)
            layout = next
            build(next, full: full, elapsed: max(0, total - remaining))
        }
        let clock = clockFormat.string(from: date)
        let hour = calendar.component(.hour, from: date)
        let custom = backgroundStyle == .customImage
        let requested = Background(style: backgroundStyle, filename: custom ? wallpaperFilename : nil,
                                   maxPixelSize: custom ? maxPixelSize : 0)
        if full && background != requested {
            let image = custom ? wallpaperLoader(wallpaperFilename, maxPixelSize) : nil
            for (index, host) in backdrops.enumerated() {
                host.setStyle(backgroundStyle, image: image, secondary: index > 0,
                              hour: hour, clockText: clock, animated: !rebuild)
            }
            background = requested
            face?.backgroundStyle = backgroundStyle
        } else {
            backdrops.forEach { $0.update(hour: hour, clockText: clock) }
        }
        face?.update(remaining: remaining, elapsed: max(0, total - remaining), clock: clock)
    }

    private func build(_ layout: Layout, full: Bool, elapsed: Double) {
        let strictLock = full && (layout.controls != .skippable || layout.parentLockProtected)
        strictLockActive = strictLock
        let face = BreakFace(kind: layout.kind, full: full, controls: layout.controls,
                             parentLockProtected: layout.parentLockProtected, elapsed: elapsed)
        face.onAction = { [weak self] action in self?.onAction(action) }
        face.onBackground = { [weak self] in self?.onChangeBackground($0) }
        face.onPickWallpaper = { [weak self] in self?.onPickWallpaper() }
        self.face = face
        for (index, frame) in layout.frames.enumerated() {
            guard full || index == 0 else { break }
            let main = index == 0
            let safe = layout.safeFrames[index]
            let cardFrame = NSRect(x: safe.maxX - 306, y: safe.maxY - 150, width: 288, height: 132)
            let panel = RestPanel(frame: full ? frame : cardFrame, acceptsKeyboard: full && main,
                                  strictLock: strictLock)
            panel.hasShadow = !full
            if full {
                let sky = BreakBackdropHostView()
                backdrops.append(sky)
                if main { pin(face, inside: sky, horizontal: 20, vertical: 24) }
                panel.contentView = sky
            } else {
                let card = glass(.hudWindow, radius: 16)
                pin(face, inside: card, horizontal: 12, vertical: 10)
                panel.contentView = card
            }
            panels[index] = panel
            if full && main {
                if strictLock && allowSystemPresentationLock {
                    NSApp.activate(ignoringOtherApps: true)
                }
                panel.makeKeyAndOrderFront(nil)
                panel.orderFrontRegardless()
                panel.makeKey()
            } else {
                panel.orderFrontRegardless()
            }
        }
        if full {
            installWorkspaceObservers()
            if strictLock {
                applyPresentationLock(true)
            }
        }
        if full && layout.controls == .skippable && !layout.parentLockProtected {
            escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self = self, let main = self.panels[0],
                      (event.window === main || main.isKeyWindow), event.keyCode == 53 else { return event }
                if event.isARepeat { return nil }
                if let previous = self.previousEscape, event.timestamp - previous <= 0.5 {
                    self.previousEscape = nil
                    self.onAction(.skip)
                } else {
                    self.previousEscape = event.timestamp
                }
                return nil
            }
        }
    }

    func setAuthOverlaySuspended(_ suspended: Bool) {
        authSuspended = suspended
        for panel in panels.values {
            panel.setShieldSuspended(suspended)
        }
        if suspended {
            if isSystemPresentationLocked && allowSystemPresentationLock {
                NSApp.presentationOptions = []
            }
        } else if strictLockActive && !panels.isEmpty {
            applyPresentationLock(true)
            reassertOverlayOrder()
        }
    }

    private func applyPresentationLock(_ locked: Bool) {
        isSystemPresentationLocked = locked
        guard allowSystemPresentationLock else { return }
        if locked {
            NSApp.activate(ignoringOtherApps: true)
            NSApp.presentationOptions = [
                .hideDock,
                .hideMenuBar,
                .disableProcessSwitching,
                .disableForceQuit,
                .disableHideApplication,
                .disableAppleMenu,
                .disableSessionTermination
            ]
        } else {
            NSApp.presentationOptions = []
        }
    }

    private func installWorkspaceObservers() {
        removeWorkspaceObservers()
        let center = NSWorkspace.shared.notificationCenter
        spaceObserver = center.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.reassertOverlayOrder()
        }
        activeAppObserver = center.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let self = self, self.strictLockActive, !self.authSuspended else { return }
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if app?.processIdentifier != getpid() {
                self.reassertOverlayOrder()
            }
        }
    }

    private func removeWorkspaceObservers() {
        let center = NSWorkspace.shared.notificationCenter
        if let spaceObserver = spaceObserver { center.removeObserver(spaceObserver) }
        if let activeAppObserver = activeAppObserver { center.removeObserver(activeAppObserver) }
        spaceObserver = nil
        activeAppObserver = nil
    }

    private func reassertOverlayOrder() {
        guard !reasserting, !panels.isEmpty, !authSuspended else { return }
        reasserting = true
        defer { reasserting = false }
        if strictLockActive {
            applyPresentationLock(true)
        }
        for index in panels.keys.sorted() {
            guard let panel = panels[index] else { continue }
            if index == 0 && panel.canBecomeKey {
                panel.makeKeyAndOrderFront(nil)
                panel.orderFrontRegardless()
                panel.makeKey()
            } else {
                panel.orderFrontRegardless()
            }
        }
    }

    func report(_ message: @escaping () -> String) { face?.report(message) }

    func relocalize() { face?.relocalize() }

    func smokeLayoutIssues() -> [String] {
        guard let main = panels[0], let content = main.contentView else { return ["missing main overlay"] }
        content.layoutSubtreeIfNeeded()
        var issues: [String] = []
        if let face = face {
            let faceInContent = face.convert(face.bounds, to: content)
            if !content.bounds.insetBy(dx: -0.5, dy: -0.5).contains(faceInContent) {
                issues.append("BreakFace \(faceInContent) exceeds content \(content.bounds)")
            }
            issues.append(contentsOf: face.smokeLayoutIssues(in: content))
        }
        return issues
    }

    func close(animated: Bool = true) {
        removeWorkspaceObservers()
        strictLockActive = false
        authSuspended = false
        applyPresentationLock(false)
        if let monitor = escapeMonitor { NSEvent.removeMonitor(monitor) }
        escapeMonitor = nil
        previousEscape = nil
        layout = nil
        face?.stop()
        face = nil
        background = nil
        for host in backdrops { host.releaseResources() }
        backdrops.removeAll()
        if !animated {
            retiring.values.forEach { $0.dispose() }
            retiring.removeAll()
        }
        let closing = panels
        panels.removeAll()
        for (index, panel) in closing {
            panel.ignoresMouseEvents = true
            if panel.isKeyWindow { panel.resignKey() }
            if !animated {
                panel.dispose()
                continue
            }
            retiring[index]?.dispose()
            retiring[index] = panel
            panel.fade(to: 0, duration: 0.35) { [weak self, weak panel] in
                guard let panel = panel, self?.retiring[index] === panel else { return }
                panel.dispose()
                self?.retiring.removeValue(forKey: index)
            }
        }
    }
}

private final class BreakFace: NSView {
    var onAction: (BreakAction) -> Void = { _ in }
    private let time: NSTextField
    private let clock = label(size: 14, color: .white.withAlphaComponent(0.78), digits: true)
    private let breath = label(size: 15, weight: .medium, color: .white.withAlphaComponent(0.92))
    private let feedback: NSTextField
    private let kind: BreakKind
    private let full: Bool
    var onBackground: (BreakBackgroundStyle) -> Void = { _ in }
    var onPickWallpaper: () -> Void = {}
    var backgroundStyle: BreakBackgroundStyle = .dynamicSky
    private var localizers: [() -> Void] = []
    private var feedbackText: (() -> String)?
    private let allowsPicking: Bool
    private var halo: BreathHalo?
    private var hold: HoldEscapeButton?
    private var pill: NSView?
    private var foot: NSView?

    init(kind: BreakKind, full: Bool, controls: BreakControls, parentLockProtected: Bool, elapsed: Double) {
        self.kind = kind
        self.full = full
        allowsPicking = controls == .skippable && !parentLockProtected
        time = label(size: full ? 64 : 26, weight: .light, color: full ? .white : .labelColor, digits: true)
        feedback = label(size: 11, color: full ? .white : .labelColor)
        super.init(frame: .zero)
        let buttons: [NSView]
        if full && parentLockProtected {
            let unlock = button({ L10n.parentUnlockBreak }, .escape(.infinity))
            buttons = kind == .long ? [unlock, button({ L10n.lockAndStand }, .lockScreen)] : [unlock]
        } else {
            switch controls {
            case .skippable:
                let common = [button({ L10n.skipBreak }, .skip), button({ full ? L10n.finishBreak : L10n.completeBreak }, .finish)]
                buttons = full ? [button({ L10n.snoozeOneMinute }, .snooze(60))] + common : common
            case .enforced(let duration):
                let escape = HoldEscapeButton(duration: duration)
                escape.onComplete = { [weak self] held in self?.onAction(.escape(held)) }
                hold = escape
                buttons = full && kind == .long ? [escape, button({ L10n.lockAndStand }, .lockScreen)] : [escape]
            }
        }
        let actions = stack(buttons, axis: .horizontal, spacing: 9)
        if full && !parentLockProtected {
            let divider = DividerView(vertical: true)
            divider.heightAnchor.constraint(equalToConstant: 16).isActive = true
            let picker = CapsuleActionButton()
            picker.image = symbolImage("photo.on.rectangle.angled", size: 12)
            picker.imagePosition = .imageLeading
            picker.actionHandler = { [weak self, weak picker] in
                guard let picker = picker else { return }
                self?.showBackgroundMenu(from: picker)
            }
            localizers.append { picker.title = L10n.switchBackground }
            actions.addArrangedSubview(divider)
            actions.addArrangedSubview(picker)
        }
        feedback.isHidden = true
        if full {
            let halo = BreathHalo(long: kind == .long, elapsed: elapsed)
            self.halo = halo
            let guidance = label(size: 21, weight: .medium, color: .white)
            localizers.append { guidance.stringValue = kind == .short ? L10n.shortBreakGuidance : L10n.longBreakGuidance }
            guidance.alignment = .center
            let center = stack([halo, breath, guidance, time, clock], spacing: 10)
            let pill = glass(.hudWindow, radius: 18)
            self.pill = pill
            pin(actions, inside: pill, horizontal: 12, vertical: 7)
            let foot = stack([feedback, pill], spacing: 6)
            self.foot = foot
            for child in [center, foot] {
                addSubview(child)
                child.translatesAutoresizingMaskIntoConstraints = false
            }
            breath.isHidden = kind == .short
            NSLayoutConstraint.activate([
                center.centerXAnchor.constraint(equalTo: centerXAnchor),
                center.centerYAnchor.constraint(equalTo: centerYAnchor, constant: 18),
                foot.centerXAnchor.constraint(equalTo: centerXAnchor),
                foot.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12)
            ])
        } else {
            let title = label(size: 12, weight: .medium, color: .secondaryLabelColor)
            localizers.append { title.stringValue = L10n.breakTitle(kind) }
            let column = stack([title, time, feedback, actions], spacing: 4)
            column.translatesAutoresizingMaskIntoConstraints = false
            addSubview(column)
            NSLayoutConstraint.activate([
                column.centerXAnchor.constraint(equalTo: centerXAnchor),
                column.centerYAnchor.constraint(equalTo: centerYAnchor)
            ])
        }
        relocalize()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func update(remaining: Double, elapsed: Double, clock timeText: String) {
        time.stringValue = countdown(remaining)
        clock.stringValue = timeText
        if full && kind == .long {
            breath.stringValue = elapsed.truncatingRemainder(dividingBy: 10) < 4 ? L10n.inhale : L10n.exhale
        }
    }

    func report(_ message: @escaping () -> String) {
        feedbackText = message
        relocalize()
    }

    func relocalize() {
        localizers.forEach { $0() }
        hold?.relocalize()
        feedback.stringValue = feedbackText?() ?? ""
        feedback.isHidden = feedbackText == nil
    }

    private func showBackgroundMenu(from button: NSButton) {
        let menu = NSMenu()
        for (index, style) in BreakBackgroundStyle.allCases.enumerated() {
            let item = menu.addItem(withTitle: L10n.backgroundTitle(style), action: #selector(changeBackground(_:)),
                                    keyEquivalent: "")
            item.target = self
            item.tag = index
            item.state = style == backgroundStyle ? .on : .off
        }
        if allowsPicking {
            menu.addItem(.separator())
            menu.addItem(withTitle: L10n.wallpaperChoose, action: #selector(pickWallpaper), keyEquivalent: "").target = self
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY), in: button)
    }

    @objc private func changeBackground(_ item: NSMenuItem) {
        onBackground(BreakBackgroundStyle.allCases[item.tag])
    }

    @objc private func pickWallpaper() { onPickWallpaper() }

    func stop() {
        halo?.stop()
        hold?.cancel()
    }

    func smokeLayoutIssues(in container: NSView) -> [String] {
        var issues: [String] = []
        guard full else { return issues }
        if let foot = foot {
            let footInFace = foot.convert(foot.bounds, to: self)
            if !bounds.insetBy(dx: -0.5, dy: -0.5).contains(footInFace) {
                issues.append("BreakFace foot \(footInFace) exceeds face \(bounds)")
            }
            let footInContainer = foot.convert(foot.bounds, to: container)
            if !container.bounds.insetBy(dx: -0.5, dy: -0.5).contains(footInContainer) {
                issues.append("BreakFace foot \(footInContainer) exceeds container \(container.bounds)")
            }
        }
        if let pill = pill {
            let pillInFace = pill.convert(pill.bounds, to: self)
            if !bounds.insetBy(dx: -0.5, dy: -0.5).contains(pillInFace) {
                issues.append("BreakFace pill \(pillInFace) exceeds face \(bounds)")
            }
            if pill.bounds.height < 30 {
                issues.append("BreakFace pill height \(pill.bounds.height) too small")
            }
        }
        return issues
    }

    private func button(_ title: @escaping () -> String, _ action: BreakAction) -> ActionButton {
        let button = CapsuleActionButton(title()) { [weak self] in self?.onAction(action) }
        localizers.append { button.title = title() }
        return button
    }
}

private final class BreathHalo: NSView {
    private let ring = CAShapeLayer()

    init(long: Bool, elapsed: Double) {
        super.init(frame: .zero)
        widthAnchor.constraint(equalToConstant: 132).isActive = true
        heightAnchor.constraint(equalToConstant: 132).isActive = true
        wantsLayer = true
        ring.bounds = CGRect(x: 0, y: 0, width: 132, height: 132)
        ring.position = CGPoint(x: 66, y: 66)
        ring.path = CGPath(ellipseIn: CGRect(x: 17, y: 17, width: 98, height: 98), transform: nil)
        ring.lineWidth = 1.6
        ring.fillColor = NSColor.white.withAlphaComponent(0.07).cgColor
        ring.strokeColor = NSColor.white.withAlphaComponent(0.83).cgColor
        ring.shadowColor = NSColor(srgbRed: 0.70, green: 0.94, blue: 1, alpha: 1).cgColor
        ring.shadowPath = ring.path
        ring.shadowOpacity = 0.65
        layer?.addSublayer(ring)

        let inhale: Double = long ? 4 : 2.3
        let exhale: Double = long ? 6 : 2.7
        let group = CAAnimationGroup()
        group.animations = [
            Self.animation("transform.scale", from: 0.86, to: 1.12, start: 0, duration: inhale),
            Self.animation("transform.scale", from: 1.12, to: 0.86, start: inhale, duration: exhale),
            Self.animation("shadowRadius", from: 5, to: 18, start: 0, duration: inhale),
            Self.animation("shadowRadius", from: 18, to: 5, start: inhale, duration: exhale)
        ]
        group.duration = inhale + exhale
        group.repeatCount = .infinity
        group.beginTime = CACurrentMediaTime() - elapsed.truncatingRemainder(dividingBy: group.duration)
        ring.add(group, forKey: "breath")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func stop() { ring.removeAllAnimations() }

    private static func animation(_ key: String, from: Double, to: Double,
                                  start: Double, duration: Double) -> CABasicAnimation {
        let animation = CABasicAnimation(keyPath: key)
        animation.fromValue = from
        animation.toValue = to
        animation.beginTime = start
        animation.duration = duration
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        return animation
    }
}

private final class HoldEscapeButton: NSView {
    private let duration: Double
    private let caption: NSTextField
    private var started: TimeInterval?
    private var timer: Timer?
    private var monitor: Any?
    private var progress = 0.0
    var onComplete: (Double) -> Void = { _ in }

    init(duration: Double) {
        self.duration = duration
        caption = label(size: 12, weight: .medium)
        super.init(frame: .zero)
        addSubview(caption)
        caption.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            caption.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 29),
            caption.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            caption.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: 28)
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        relocalize()
    }

    func relocalize() {
        caption.stringValue = L10n.holdToExit(seconds: Int(ceil(min(duration, Double(Int32.max)))))
        setAccessibilityLabel(caption.stringValue)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        cancel()
        started = ProcessInfo.processInfo.systemUptime
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp, .leftMouseDragged]) { [weak self] event in
            if let self = self,
               event.type == .leftMouseUp || event.window !== self.window || !self.bounds.contains(self.convert(event.locationInWindow, from: nil)) {
                self.cancel()
            }
            return event
        }
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in self?.advance() }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func cancel() {
        timer?.invalidate()
        timer = nil
        if let monitor = monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        started = nil
        progress = 0
        needsDisplay = true
    }

    private func advance() {
        guard let started = started else { return }
        guard NSEvent.pressedMouseButtons & 1 != 0 else { cancel(); return }
        let held = ProcessInfo.processInfo.systemUptime - started
        progress = min(1, held / duration)
        needsDisplay = true
        if held >= duration {
            cancel()
            onComplete(held)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let ring = NSBezierPath(ovalIn: NSRect(x: 6, y: bounds.midY - 8, width: 16, height: 16))
        NSColor.secondaryLabelColor.withAlphaComponent(0.46).setStroke()
        ring.lineWidth = 1.4
        ring.stroke()
        guard progress > 0 else { return }
        let fill = NSBezierPath()
        fill.appendArc(withCenter: CGPoint(x: 14, y: bounds.midY), radius: 8,
                       startAngle: 90, endAngle: 90 - 360 * progress, clockwise: true)
        fill.lineWidth = 2
        fill.lineCapStyle = .round
        NSColor.systemOrange.setStroke()
        fill.stroke()
    }
}

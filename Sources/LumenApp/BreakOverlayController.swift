import AppKit
import QuartzCore
import LumenCore

final class BreakOverlayController {
    private struct Layout: Equatable {
        let kind: BreakKind
        let presentation: BreakPresentation
        let controls: BreakControls
        let frames: [NSRect]
        let safeFrames: [NSRect]
    }

    var onAction: (BreakAction) -> Void = { _ in }
    private var panels: [Int: RestPanel] = [:]
    private var retiring: [Int: RestPanel] = [:]
    private var layout: Layout?
    private var face: BreakFace?
    private var skies: [SkyView] = []
    private var escapeMonitor: Any?
    private var previousEscape: TimeInterval?
    private let clockFormat = DateFormatter()
    var windowCount: Int { panels.count + retiring.count }
    var visibleCount: Int { panels.values.filter(\.isVisible).count }
    var canReceiveEscape: Bool { panels[0]?.isKeyWindow == true }

    init() {
        clockFormat.setLocalizedDateFormatFromTemplate("HHmm")
    }

    func update(kind: BreakKind, remaining: Double, total: Double, presentation: BreakPresentation,
                controls: BreakControls, date: Date, calendar: Calendar) {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { close(animated: false); return }
        let full = presentation != .cornerHUD
        let next = Layout(kind: kind, presentation: presentation, controls: controls,
                          frames: screens.map(\.frame), safeFrames: screens.map(\.visibleFrame))
        if layout != next {
            close(animated: false)
            layout = next
            build(next, full: full, elapsed: max(0, total - remaining))
        }
        let clock = clockFormat.string(from: date)
        let hour = calendar.component(.hour, from: date)
        skies.forEach { $0.update(hour: hour, clock: clock) }
        face?.update(remaining: remaining, elapsed: max(0, total - remaining), clock: clock)
    }

    private func build(_ layout: Layout, full: Bool, elapsed: Double) {
        let face = BreakFace(kind: layout.kind, full: full, controls: layout.controls, elapsed: elapsed)
        face.onAction = { [weak self] action in self?.onAction(action) }
        self.face = face
        for (index, frame) in layout.frames.enumerated() {
            guard full || index == 0 else { break }
            let main = index == 0
            let safe = layout.safeFrames[index]
            let cardFrame = NSRect(x: safe.maxX - 306, y: safe.maxY - 150, width: 288, height: 132)
            let panel = RestPanel(frame: full ? frame : cardFrame, acceptsKeyboard: full && main)
            panel.hasShadow = !full
            if full {
                let sky = SkyView(secondary: !main)
                skies.append(sky)
                if main { pin(face, inside: sky, horizontal: 20, vertical: 24) }
                panel.contentView = sky
            } else {
                let card = glass(.hudWindow, radius: 16)
                pin(face, inside: card, horizontal: 12, vertical: 10)
                panel.contentView = card
            }
            panels[index] = panel
            if full && main {
                panel.makeKeyAndOrderFront(nil)
                panel.orderFrontRegardless()
                panel.makeKey()
            } else {
                panel.orderFrontRegardless()
            }
        }
        if full && layout.controls == .skippable {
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

    func report(_ message: String) {
        face?.report(message)
    }

    func close(animated: Bool = true) {
        if let monitor = escapeMonitor { NSEvent.removeMonitor(monitor) }
        escapeMonitor = nil
        previousEscape = nil
        layout = nil
        face?.stop()
        face = nil
        skies.removeAll()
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

private final class SkyView: NSVisualEffectView {
    private let gradient = CAGradientLayer()
    private let clock = label(size: 15, weight: .medium, color: .white.withAlphaComponent(0.82), digits: true)
    private var palette: Int?

    init(secondary: Bool) {
        super.init(frame: .zero)
        material = .fullScreenUI
        blendingMode = .behindWindow
        state = .active
        wantsLayer = true
        gradient.startPoint = CGPoint(x: 0.1, y: 1)
        gradient.endPoint = CGPoint(x: 0.83, y: 0)
        gradient.locations = [0, 0.54, 1]
        layer?.insertSublayer(gradient, at: 0)
        if secondary {
            addSubview(clock)
            clock.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                clock.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -34),
                clock.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -24)
            ])
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = bounds
        CATransaction.commit()
    }

    func update(hour: Int, clock time: String) {
        clock.stringValue = time
        let palette: Int
        switch hour {
        case 5..<9: palette = 0
        case 9..<17: palette = 1
        case 17..<21: palette = 2
        default: palette = 3
        }
        guard self.palette != palette else { return }
        self.palette = palette
        let palettes: [[UInt32]] = [
            [0x334968, 0x645873, 0x9D7778],
            [0x26465E, 0x3C666E, 0x648583],
            [0x2C324E, 0x574257, 0x86636B],
            [0x141E35, 0x233748, 0x365258]
        ]
        gradient.colors = palettes[palette].map {
            NSColor(srgbRed: CGFloat(($0 >> 16) & 255) / 255,
                    green: CGFloat(($0 >> 8) & 255) / 255,
                    blue: CGFloat($0 & 255) / 255, alpha: 0.90).cgColor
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
    private var halo: BreathHalo?
    private var hold: HoldEscapeButton?

    init(kind: BreakKind, full: Bool, controls: BreakControls, elapsed: Double) {
        self.kind = kind
        self.full = full
        time = label(size: full ? 64 : 26, weight: .light, color: full ? .white : .labelColor, digits: true)
        feedback = label(size: 11, color: full ? .white : .labelColor)
        super.init(frame: .zero)
        let buttons: [NSView]
        switch controls {
        case .skippable:
            let common = [button("跳过休息", .skip), button(full ? "提前结束" : "完成", .finish)]
            buttons = full ? [button("延后 1 分钟", .snooze(60))] + common : common
        case .enforced(let duration):
            let escape = HoldEscapeButton(duration: duration)
            escape.onComplete = { [weak self] held in self?.onAction(.escape(held)) }
            hold = escape
            buttons = full && kind == .long ? [escape, button("锁屏起身", .lockScreen)] : [escape]
        }
        let actions = stack(buttons, axis: .horizontal, spacing: 9)
        feedback.isHidden = true
        if full {
            let halo = BreathHalo(long: kind == .long, elapsed: elapsed)
            self.halo = halo
            let guidance = label(kind == .short ? "将目光投向 6 米外远方，放松双眼"
                                 : "起身走动一下，喝口水，让眼睛彻底休息",
                                 size: 21, weight: .medium, color: .white)
            guidance.alignment = .center
            let center = stack([halo, breath, guidance, time, clock], spacing: 10)
            let pill = glass(.hudWindow, radius: 18)
            pin(actions, inside: pill, horizontal: 12, vertical: 7)
            let foot = stack([feedback, pill], spacing: 6)
            for child in [center, foot] {
                addSubview(child)
                child.translatesAutoresizingMaskIntoConstraints = false
            }
            breath.isHidden = kind == .short
            NSLayoutConstraint.activate([
                center.centerXAnchor.constraint(equalTo: centerXAnchor),
                center.centerYAnchor.constraint(equalTo: centerYAnchor, constant: 18),
                foot.centerXAnchor.constraint(equalTo: centerXAnchor),
                foot.bottomAnchor.constraint(equalTo: bottomAnchor, constant: 12)
            ])
        } else {
            let title = label(kind == .short ? "远眺休息" : "长休", size: 12,
                              weight: .medium, color: .secondaryLabelColor)
            let column = stack([title, time, feedback, actions], spacing: 4)
            column.translatesAutoresizingMaskIntoConstraints = false
            addSubview(column)
            NSLayoutConstraint.activate([
                column.centerXAnchor.constraint(equalTo: centerXAnchor),
                column.centerYAnchor.constraint(equalTo: centerYAnchor)
            ])
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func update(remaining: Double, elapsed: Double, clock timeText: String) {
        time.stringValue = countdown(remaining)
        clock.stringValue = timeText
        if full && kind == .long {
            breath.stringValue = elapsed.truncatingRemainder(dividingBy: 10) < 4 ? "吸气 · 4 秒" : "呼气 · 6 秒"
        }
    }

    func report(_ message: String) {
        feedback.stringValue = message
        feedback.isHidden = false
    }

    func stop() {
        halo?.stop()
        hold?.cancel()
    }

    private func button(_ title: String, _ action: BreakAction) -> ActionButton {
        let button = ActionButton(title) { [weak self] in self?.onAction(action) }
        button.controlSize = .small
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
        caption = label("长按 \(Int(ceil(min(duration, Double(Int32.max))))) 秒紧急退出", size: 12, weight: .medium)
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

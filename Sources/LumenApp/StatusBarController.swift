import AppKit
import LumenCore

struct StatusReading {
    enum Kind: Equatable {
        case waiting, focus, away, preBreak, resting, meeting, paused
    }

    let kind: Kind
    let seconds: Double?
    let progress: Double

    init(engine: FocusEngine) {
        let focusProgress = engine.focusElapsedSeconds / engine.preset.focusSeconds
        switch engine.phase {
        case .idleWaitingFirstActivity:
            (kind, seconds, progress) = (.waiting, nil, 0)
        case .focusing:
            (kind, seconds, progress) = (.focus, engine.focusRemainingSeconds, focusProgress)
        case .awayPaused:
            (kind, seconds, progress) = (.away, engine.focusRemainingSeconds, focusProgress)
        case .preBreak(_, let remaining, _):
            (kind, seconds, progress) = (.preBreak, remaining, 1)
        case .onBreak(_, let remaining, let total, _, _):
            (kind, seconds, progress) = (.resting, remaining, remaining / total)
        case .meetingSuspended:
            (kind, seconds, progress) = (.meeting, engine.focusRemainingSeconds, focusProgress)
        case .pausedByUser(let until):
            (kind, seconds, progress) = (.paused, until.map { $0 - engine.clock.monotonicSeconds }, focusProgress)
        }
    }

    var title: String {
        switch kind {
        case .waiting: return "等待今日活动"
        case .focus: return "专注中"
        case .away: return "离开已冻结"
        case .preBreak: return "预告中"
        case .resting: return "休息中"
        case .meeting: return "会议中已挂起"
        case .paused: return "已暂停"
        }
    }

    var timeText: String { seconds.map(countdown) ?? "–:––" }
}

final class StatusBarController: NSObject {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private var previousGraphic: (StatusReading.Kind, Int)?
    var onClick: () -> Void = {}
    var button: NSStatusBarButton? { item.button }

    override init() {
        super.init()
        button?.target = self
        button?.action = #selector(clicked)
        button?.imagePosition = .imageLeading
        button?.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
    }

    deinit { NSStatusBar.system.removeStatusItem(item) }

    @objc private func clicked() { onClick() }

    func update(_ reading: StatusReading, mode: StatusBarDisplayMode) {
        let steps = mode == .iconOnly ? -1 : Int(min(1, max(0, reading.progress)) * 720)
        if previousGraphic?.0 != reading.kind || previousGraphic?.1 != steps {
            button?.image = Self.icon(kind: reading.kind, steps: steps)
            previousGraphic = (reading.kind, steps)
        }
        let title = mode == .ringAndCountdown ? " " + reading.timeText : ""
        if button?.title != title { button?.title = title }
        let description = "LumenRest · " + reading.title + " · " + reading.timeText
        if button?.toolTip != description {
            button?.toolTip = description
            button?.setAccessibilityLabel(description)
        }
    }

    private static func icon(kind: StatusReading.Kind, steps: Int) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            let center = NSPoint(x: 9, y: 9)
            let ring = NSBezierPath(ovalIn: NSRect(x: 2, y: 2, width: 14, height: 14))
            NSColor.black.withAlphaComponent(steps < 0 ? 0.9 : 0.28).setStroke()
            ring.lineWidth = 1
            ring.stroke()
            NSColor.black.set()
            if steps > 0 {
                let arc = NSBezierPath()
                arc.appendArc(withCenter: center, radius: 7, startAngle: 90,
                              endAngle: 90 - CGFloat(steps) / 2, clockwise: true)
                arc.lineWidth = 1.6
                arc.lineCapStyle = .round
                arc.stroke()
            }
            switch kind {
            case .paused:
                NSBezierPath(rect: NSRect(x: 7, y: 6.5, width: 1.3, height: 5)).fill()
                NSBezierPath(rect: NSRect(x: 9.7, y: 6.5, width: 1.3, height: 5)).fill()
            case .away:
                NSBezierPath(ovalIn: NSRect(x: 6.5, y: 6.5, width: 5, height: 5)).stroke()
            case .meeting:
                for x in [6.0, 8.5, 11.0] {
                    NSBezierPath(ovalIn: NSRect(x: x, y: 8.3, width: 1.6, height: 1.6)).fill()
                }
            case .resting:
                NSBezierPath(ovalIn: NSRect(x: 6.8, y: 6.8, width: 4.4, height: 4.4)).fill()
            case .preBreak:
                NSBezierPath(rect: NSRect(x: 8.4, y: 8, width: 1.2, height: 4)).fill()
                NSBezierPath(ovalIn: NSRect(x: 8.4, y: 6, width: 1.2, height: 1.2)).fill()
            case .focus:
                NSBezierPath(ovalIn: NSRect(x: 8, y: 8, width: 2, height: 2)).fill()
            case .waiting:
                break
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}

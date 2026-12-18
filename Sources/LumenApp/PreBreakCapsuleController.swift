import AppKit
import LumenCore

final class PreBreakCapsuleController {
    var onAction: (BreakAction) -> Void = { _ in }
    private var panel: RestPanel?
    private var mode: EnforcementMode?
    private let title = label(size: 15, weight: .semibold, digits: true)
    private let note = label(size: 12, color: .secondaryLabelColor)
    var isShowing: Bool { panel?.isVisible == true }

    func update(kind: BreakKind, remaining: Double, presentation: BreakPresentation, mode: EnforcementMode) {
        if panel != nil && self.mode != mode { close() }
        guard let screen = primaryScreen else { close(); return }
        title.stringValue = "\(Int(ceil(remaining)))s 后进入" + (kind == .long ? "长休" : "远眺休息")
        if panel == nil {
            let background = glass(.hudWindow, radius: 18)
            let actions = stack([button("立即休息", .start)], axis: .horizontal, spacing: 5)
            if mode == .skippable {
                actions.addArrangedSubview(button("+1m", .snooze(60)))
                actions.addArrangedSubview(button("+5m", .snooze(300)))
                actions.addArrangedSubview(button("跳过", .skip))
            }
            pin(stack([title, note, actions], spacing: 6), inside: background, horizontal: 14, vertical: 9)
            let window = RestPanel(frame: .zero)
            window.contentView = background
            self.mode = mode
            panel = window
        }
        if presentation == .urgentFullOverlay {
            note.stringValue = "已达延后上限，即将开始休息"
        }
        note.isHidden = note.stringValue.isEmpty
        position(on: screen)
        panel?.orderFrontRegardless()
    }

    func report(_ message: String) {
        note.stringValue = message
        note.isHidden = false
        if let screen = primaryScreen { position(on: screen) }
    }

    private func position(on screen: NSScreen) {
        guard let panel = panel, let view = panel.contentView else { return }
        let size = view.fittingSize
        let visible = screen.visibleFrame
        let width = max(260, size.width)
        panel.setFrame(NSRect(x: visible.midX - width / 2, y: visible.minY + 48,
                              width: width, height: size.height), display: true)
    }

    func close() {
        panel?.dispose()
        panel = nil
        note.stringValue = ""
    }

    private func button(_ title: String, _ action: BreakAction) -> ActionButton {
        let button = ActionButton(title) { [weak self] in self?.onAction(action) }
        button.controlSize = .small
        return button
    }
}

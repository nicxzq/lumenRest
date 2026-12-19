import AppKit
import LumenCore

final class PreBreakCapsuleController {
    var onAction: (BreakAction) -> Void = { _ in }
    private var panel: RestPanel?
    private var mode: EnforcementMode?
    private var kind: BreakKind = .short
    private var seconds = 0
    private var urgent = false
    private var feedback: (() -> String)?
    private let title = label(size: 14, weight: .semibold, digits: true)
    private let note = label(size: 11, color: .secondaryLabelColor)
    private var buttons: [(CapsuleActionButton, () -> String)] = []
    var isShowing: Bool { panel?.isVisible == true }

    func update(kind: BreakKind, remaining: Double, presentation: BreakPresentation, mode: EnforcementMode) {
        if panel != nil && self.mode != mode { close() }
        guard primaryScreen != nil else { close(); return }
        self.kind = kind
        seconds = Int(ceil(remaining))
        urgent = presentation == .urgentFullOverlay
        if panel == nil {
            let background = glass(.hudWindow, radius: 26)
            addButton({ L10n.startBreak }, .start, emphasized: true)
            if mode == .skippable {
                addButton({ "+1m" }, .snooze(60))
                addButton({ "+5m" }, .snooze(300))
                addButton({ L10n.skip }, .skip)
            }
            let message = stack([title, note], spacing: 3)
            message.alignment = .leading
            let row = stack([IconBadgeView("eye.fill", color: .systemIndigo, size: 26), message]
                            + buttons.map(\.0), axis: .horizontal, spacing: 7)
            pin(row, inside: background, horizontal: 13, vertical: 10)
            let window = RestPanel(frame: .zero)
            window.contentView = background
            self.mode = mode
            panel = window
        }
        relocalize()
        panel?.orderFrontRegardless()
    }

    func relocalize() {
        guard let panel = panel, let view = panel.contentView, let screen = primaryScreen else { return }
        title.stringValue = L10n.preBreakTitle(kind: kind, seconds: seconds)
        note.stringValue = feedback?() ?? (urgent ? L10n.preBreakDeferralLimit : "")
        note.isHidden = note.stringValue.isEmpty
        for (button, title) in buttons { button.title = title() }
        let size = view.fittingSize
        let visible = screen.visibleFrame
        panel.setFrame(NSRect(x: visible.midX - size.width / 2, y: visible.minY + 48,
                              width: size.width, height: size.height), display: true)
    }

    func report(_ message: @escaping () -> String) {
        feedback = message
        relocalize()
    }

    func close() {
        panel?.dispose()
        panel = nil
        buttons.removeAll()
        feedback = nil
    }

    private func addButton(_ title: @escaping () -> String, _ action: BreakAction, emphasized: Bool = false) {
        let button = CapsuleActionButton(title(), emphasized: emphasized) { [weak self] in self?.onAction(action) }
        buttons.append((button, title))
    }
}

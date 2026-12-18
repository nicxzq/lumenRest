import AppKit

final class BlinkPromptController {
    private var panel: RestPanel?
    private var retiring: RestPanel?
    var isShowing: Bool { panel?.isVisible == true }
    var windowCount: Int { (panel == nil ? 0 : 1) + (retiring == nil ? 0 : 1) }

    func show() {
        guard panel == nil, let screen = primaryScreen else { return }
        retiring?.dispose()
        retiring = nil
        let frame = screen.visibleFrame
        let window = RestPanel(frame: NSRect(x: frame.midX - 80, y: frame.maxY - 56, width: 160, height: 34))
        window.ignoresMouseEvents = true
        window.alphaValue = 0
        let background = glass(.hudWindow, radius: 17)
        let text = label("轻眨双眼 2 秒", size: 13, weight: .medium)
        text.alignment = .center
        pin(text, inside: background, horizontal: 12, vertical: 8)
        window.contentView = background
        panel = window
        window.orderFrontRegardless()
        window.fade(to: 1, duration: 0.25)
    }

    func close(animated: Bool = true) {
        if !animated {
            retiring?.dispose()
            retiring = nil
        }
        guard let window = panel else { return }
        panel = nil
        guard animated else { window.dispose(); return }
        retiring = window
        window.fade(to: 0, duration: 0.25) { [weak self, weak window] in
            guard let window = window, self?.retiring === window else { return }
            window.dispose()
            self?.retiring = nil
        }
    }
}

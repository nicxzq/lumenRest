import AppKit

final class BlinkPromptController {
    private var panel: RestPanel?
    private weak var text: NSTextField?
    private var retiring: RestPanel?
    var isShowing: Bool { panel?.isVisible == true }
    var windowCount: Int { (panel == nil ? 0 : 1) + (retiring == nil ? 0 : 1) }

    func show() {
        relocalize()
        guard panel == nil, primaryScreen != nil else { return }
        retiring?.dispose()
        retiring = nil
        let window = RestPanel(frame: .zero)
        window.ignoresMouseEvents = true
        window.alphaValue = 0
        let background = glass(.hudWindow, radius: 17)
        let text = label(size: 13, weight: .medium)
        self.text = text
        text.alignment = .center
        let icon = NSImageView()
        icon.image = symbolImage("eye", size: 14)
        icon.contentTintColor = .secondaryLabelColor
        pin(stack([icon, text], axis: .horizontal, spacing: 7), inside: background, horizontal: 14, vertical: 8)
        window.contentView = background
        panel = window
        relocalize()
        window.orderFrontRegardless()
        window.fade(to: 1, duration: 0.25)
    }

    func relocalize() {
        guard let panel = panel, let text = text, let screen = primaryScreen else { return }
        let title = L10n.blinkPrompt(seconds: 2)
        guard text.stringValue != title else { return }
        text.stringValue = title
        let size = panel.contentView?.fittingSize ?? .zero
        let frame = screen.visibleFrame
        panel.setFrame(NSRect(x: frame.midX - size.width / 2, y: frame.maxY - size.height - 22,
                              width: size.width, height: size.height), display: true)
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

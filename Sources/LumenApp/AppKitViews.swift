import AppKit
import LumenCore

final class ActionButton: NSButton {
    var actionHandler: () -> Void = {}

    convenience init(_ title: String, action: @escaping () -> Void) {
        self.init(frame: .zero)
        self.title = title
        self.bezelStyle = .rounded
        self.target = self
        self.action = #selector(invoke)
        actionHandler = action
    }

    @objc private func invoke() { actionHandler() }
}

final class RestPanel: NSPanel {
    private let acceptsKeyboard: Bool
    override var canBecomeKey: Bool { acceptsKeyboard }

    init(frame: NSRect, acceptsKeyboard: Bool = false) {
        self.acceptsKeyboard = acceptsKeyboard
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hidesOnDeactivate = false
        hasShadow = !acceptsKeyboard
    }

    func dispose() {
        orderOut(nil)
        contentView = nil
        close()
    }

    func fade(to alpha: CGFloat, duration: TimeInterval, completion: (() -> Void)? = nil) {
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            animator().alphaValue = alpha
        }, completionHandler: completion)
    }
}

func glass(_ material: NSVisualEffectView.Material, radius: CGFloat = 0) -> NSVisualEffectView {
    let view = NSVisualEffectView()
    view.material = material
    view.blendingMode = .behindWindow
    view.state = .active
    if radius > 0 {
        view.wantsLayer = true
        view.layer?.cornerRadius = radius
        view.layer?.masksToBounds = true
    }
    return view
}

func label(_ title: String = "", size: CGFloat, weight: NSFont.Weight = .regular,
           color: NSColor = .labelColor, digits: Bool = false) -> NSTextField {
    let label = NSTextField(labelWithString: title)
    label.font = digits ? .monospacedDigitSystemFont(ofSize: size, weight: weight)
        : .systemFont(ofSize: size, weight: weight)
    label.textColor = color
    return label
}

func stack(_ views: [NSView], axis: NSUserInterfaceLayoutOrientation = .vertical,
           spacing: CGFloat = 8) -> NSStackView {
    let stack = NSStackView(views: views)
    stack.orientation = axis
    stack.spacing = spacing
    stack.alignment = axis == .vertical ? .centerX : .centerY
    return stack
}

func pin(_ child: NSView, inside parent: NSView, horizontal: CGFloat, vertical: CGFloat) {
    child.translatesAutoresizingMaskIntoConstraints = false
    parent.addSubview(child)
    NSLayoutConstraint.activate([
        child.leadingAnchor.constraint(equalTo: parent.leadingAnchor, constant: horizontal),
        child.trailingAnchor.constraint(equalTo: parent.trailingAnchor, constant: -horizontal),
        child.topAnchor.constraint(equalTo: parent.topAnchor, constant: vertical),
        child.bottomAnchor.constraint(equalTo: parent.bottomAnchor, constant: -vertical)
    ])
}

var primaryScreen: NSScreen? { NSScreen.screens.first }

func countdown(_ seconds: Double) -> String {
    let rounded = Int(min(max(0, seconds.rounded(.up)), Double(Int32.max)))
    return String(format: "%02d:%02d", rounded / 60, rounded % 60)
}

enum BreakAction {
    case start, snooze(Double), skip, finish, escape(Double), lockScreen
}

import AppKit
import LumenCore

class ActionButton: NSButton {
    var actionHandler: () -> Void = {}

    convenience init(_ title: String, action: @escaping () -> Void) {
        self.init(frame: .zero)
        self.title = title
        self.bezelStyle = .rounded
        self.target = self
        self.action = #selector(invoke)
        actionHandler = action
    }

    @objc fileprivate func invoke() { actionHandler() }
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

func symbolImage(_ name: String, size: CGFloat, weight: NSFont.Weight = .medium,
                 color: NSColor? = nil) -> NSImage? {
    var configuration = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
    if let color = color { configuration = configuration.applying(.init(hierarchicalColor: color)) }
    let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
        .withSymbolConfiguration(configuration)
    image?.isTemplate = color == nil
    return image
}

final class HIGCardView: NSView {
    private let tint: NSColor?
    private var highlighted = false

    init(tint: NSColor? = nil) {
        self.tint = tint
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.masksToBounds = true
        updateLayerColors()
    }

    required init?(coder: NSCoder) { nil }

    func setHighlighted(_ highlighted: Bool) {
        guard self.highlighted != highlighted else { return }
        self.highlighted = highlighted
        updateLayerColors()
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { updateLayerColors() }
    override func viewDidChangeEffectiveAppearance() { updateLayerColors() }

    private func updateLayerColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = (tint?.withAlphaComponent(0.10) ?? NSColor.labelColor.withAlphaComponent(0.055)).cgColor
            layer?.borderColor = (highlighted ? NSColor.controlAccentColor.withAlphaComponent(0.68)
                                              : NSColor.separatorColor.withAlphaComponent(0.22)).cgColor
            layer?.borderWidth = highlighted ? 1.6 : 1
        }
    }
}

final class DividerView: NSView {
    init(vertical: Bool = false) {
        super.init(frame: .zero)
        wantsLayer = true
        (vertical ? widthAnchor : heightAnchor).constraint(equalToConstant: 1).isActive = true
        updateLayerColors()
    }

    required init?(coder: NSCoder) { nil }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { updateLayerColors() }
    override func viewDidChangeEffectiveAppearance() { updateLayerColors() }

    private func updateLayerColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.35).cgColor
        }
    }
}

final class IconBadgeView: NSView {
    private let icon = NSImageView()
    private var color: NSColor
    private let size: CGFloat

    init(_ symbol: String, color: NSColor, size: CGFloat = 22) {
        self.color = color
        self.size = size
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = size * 0.27
        layer?.masksToBounds = true
        widthAnchor.constraint(equalToConstant: size).isActive = true
        heightAnchor.constraint(equalToConstant: size).isActive = true
        icon.contentTintColor = .white
        icon.setAccessibilityElement(false)
        pin(icon, inside: self, horizontal: 4, vertical: 4)
        update(symbol, color: color)
    }

    required init?(coder: NSCoder) { nil }

    func update(_ symbol: String, color: NSColor) {
        self.color = color
        icon.image = symbolImage(symbol, size: size * 0.52, weight: .semibold)
        updateLayerColors()
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { updateLayerColors() }
    override func viewDidChangeEffectiveAppearance() { updateLayerColors() }

    private func updateLayerColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = color.cgColor
        }
    }
}

final class CapsuleActionButton: ActionButton {
    init(_ title: String = "", emphasized: Bool = false, action: @escaping () -> Void = {}) {
        super.init(frame: .zero)
        self.title = title
        actionHandler = action
        target = self
        self.action = #selector(invoke)
        controlSize = .small
        bezelStyle = .recessed
        setButtonType(.momentaryPushIn)
        isBordered = false
        font = .systemFont(ofSize: 11, weight: .semibold)
        wantsLayer = true
        layer?.masksToBounds = true
        setEmphasized(emphasized)
    }

    required init?(coder: NSCoder) { nil }

    private var emphasized = false
    private var onboardingHighlight = false

    override var isEnabled: Bool {
        didSet { updateLayerColors() }
    }

    func setOnboardingHighlight(_ highlighted: Bool) {
        guard onboardingHighlight != highlighted else { return }
        onboardingHighlight = highlighted
        updateLayerColors()
    }

    func setEmphasized(_ emphasized: Bool) {
        self.emphasized = emphasized
        contentTintColor = emphasized ? .white : .labelColor
        updateLayerColors()
    }

    override var intrinsicContentSize: NSSize {
        let size = super.intrinsicContentSize
        return NSSize(width: size.width + 12, height: max(24, size.height))
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
    }

    override func viewDidChangeEffectiveAppearance() { updateLayerColors() }

    private func updateLayerColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let color: NSColor = emphasized ? .controlAccentColor : .labelColor.withAlphaComponent(0.07)
            layer?.backgroundColor = color.withAlphaComponent(isEnabled ? color.alphaComponent : color.alphaComponent * 0.45).cgColor
            layer?.borderWidth = onboardingHighlight ? 1.6 : 0
            layer?.borderColor = onboardingHighlight ? NSColor.white.withAlphaComponent(0.85).cgColor : nil
        }
    }
}

func replaceTitles(_ menu: NSPopUpButton, with titles: [String]) {
    let selection = menu.indexOfSelectedItem
    if menu.numberOfItems == titles.count {
        for (item, title) in zip(menu.itemArray, titles) { item.title = title }
        menu.synchronizeTitleAndSelectedItem()
    } else {
        menu.removeAllItems()
        menu.addItems(withTitles: titles)
    }
    if titles.indices.contains(selection) { menu.selectItem(at: selection) }
}

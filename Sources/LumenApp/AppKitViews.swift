import AppKit
import Darwin
import LumenCore

func reclaimFreedMemory() {
    malloc_zone_pressure_relief(nil, 0)
}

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
    private let strictLock: Bool
    override var canBecomeKey: Bool { acceptsKeyboard }
    override var canBecomeMain: Bool { strictLock && acceptsKeyboard }

    init(frame: NSRect, acceptsKeyboard: Bool = false, strictLock: Bool = false) {
        self.acceptsKeyboard = acceptsKeyboard
        self.strictLock = strictLock
        let style: NSWindow.StyleMask = strictLock ? [.borderless] : [.borderless, .nonactivatingPanel]
        super.init(contentRect: frame, styleMask: style, backing: .buffered, defer: false)
        level = strictLock ? NSWindow.Level(rawValue: Int(CGShieldingWindowLevel())) : .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hidesOnDeactivate = false
        hasShadow = !acceptsKeyboard
    }

    func setShieldSuspended(_ suspended: Bool) {
        guard strictLock else { return }
        level = suspended ? .floating : NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
    }

    func dispose() {
        orderOut(nil)
        contentView = nil
        close()
        reclaimFreedMemory()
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

func flexibleSpacer() -> NSView {
    let spacer = NSView()
    for axis: NSLayoutConstraint.Orientation in [.horizontal, .vertical] {
        spacer.setContentHuggingPriority(.init(1), for: axis)
        spacer.setContentCompressionResistancePriority(.init(1), for: axis)
    }
    return spacer
}

func fullWidthStack(_ views: [NSView], spacing: CGFloat = 8) -> NSStackView {
    let column = stack([], spacing: spacing)
    column.alignment = .leading
    views.forEach(column.addFullWidthSubview)
    return column
}

extension NSStackView {
    func addFullWidthSubview(_ view: NSView) {
        if let label = view as? NSTextField, label.cell?.wraps == true {
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
    }
}

private func updateBorderPulse(for view: NSView, active: Bool, restart: Bool = false) {
    guard let layer = view.layer else { return }
    let key = "onboardingBorderPulse"
    guard active, !view.isHiddenOrHasHiddenAncestor, view.window != nil,
          !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
        layer.removeAnimation(forKey: key)
        return
    }
    guard restart || layer.animation(forKey: key) == nil else { return }
    let pulse = CABasicAnimation(keyPath: "borderWidth")
    pulse.fromValue = restart ? 4.0 : 2.0
    pulse.toValue = restart ? 2.0 : 4.0
    pulse.duration = 1.05
    pulse.autoreverses = true
    pulse.repeatCount = .infinity
    pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
    layer.add(pulse, forKey: key)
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
    private(set) var isHighlighted = false
    private var pulsing = false

    init(tint: NSColor? = nil) {
        self.tint = tint
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.masksToBounds = true
        updateLayerColors()
    }

    required init?(coder: NSCoder) { nil }

    func setHighlighted(_ highlighted: Bool, pulsing: Bool = false, restartPulse: Bool = false) {
        if isHighlighted != highlighted {
            isHighlighted = highlighted
            updateLayerColors()
        }
        self.pulsing = highlighted && pulsing
        updateBorderPulse(for: self, active: self.pulsing, restart: restartPulse)
    }

    override var isHidden: Bool {
        didSet { updateBorderPulse(for: self, active: pulsing) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateBorderPulse(for: self, active: pulsing)
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { updateLayerColors() }
    override func viewDidChangeEffectiveAppearance() { updateLayerColors() }

    private func updateLayerColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = (tint?.withAlphaComponent(0.10) ?? NSColor.labelColor.withAlphaComponent(0.055)).cgColor
            layer?.borderColor = (isHighlighted ? NSColor.controlAccentColor.withAlphaComponent(0.88)
                                              : NSColor.separatorColor.withAlphaComponent(0.22)).cgColor
            layer?.borderWidth = isHighlighted ? 2 : 1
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

private final class CapsuleButtonCell: NSButtonCell {
    private static let horizontalPadding: CGFloat = 10
    private static let imageSpacing: CGFloat = 5
    private static let targetHeight: CGFloat = 24

    override var isHighlighted: Bool {
        didSet { (controlView as? CapsuleActionButton)?.setPressed(isHighlighted) }
    }

    override func titleRect(forBounds rect: NSRect) -> NSRect {
        contentLayout(in: rect).titleRect
    }

    override func imageRect(forBounds rect: NSRect) -> NSRect {
        contentLayout(in: rect).imageRect
    }

    override var cellSize: NSSize {
        let imageSize = image?.size ?? .zero
        let hasImage = image != nil && imagePosition != .noImage
        let hasTitle = imagePosition != .imageOnly && !title.isEmpty
        let titleSize = hasTitle ? attributedTitle(color: .labelColor).size() : .zero

        var contentWidth: CGFloat = 0
        if hasImage { contentWidth += imageSize.width }
        if hasImage && hasTitle { contentWidth += Self.imageSpacing }
        if hasTitle { contentWidth += ceil(titleSize.width) }

        let width = ceil(contentWidth + Self.horizontalPadding * 2)
        return NSSize(width: max(Self.targetHeight, width),
                      height: max(Self.targetHeight, ceil(max(imageSize.height, titleSize.height) + 8)))
    }

    override func drawBezel(withFrame frame: NSRect, in controlView: NSView) {}

    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        let tint = resolvedTintColor(in: controlView)
        let layout = contentLayout(in: cellFrame)

        if let image = image, !layout.imageRect.isEmpty {
            let rendered = image.isTemplate ? tintedTemplateImage(image, color: tint) : image
            rendered.draw(in: layout.imageRect, from: .zero, operation: .sourceOver,
                          fraction: isEnabled ? 1 : 0.45, respectFlipped: true, hints: nil)
        }

        if !layout.titleRect.isEmpty, imagePosition != .imageOnly, !title.isEmpty {
            let text = attributedTitle(color: tint)
            let size = text.size()
            let drawRect = NSRect(
                x: layout.titleRect.minX,
                y: floor(layout.titleRect.midY - size.height / 2),
                width: layout.titleRect.width,
                height: ceil(size.height)
            )
            text.draw(with: drawRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
    }

    override func highlight(_ flag: Bool, withFrame cellFrame: NSRect, in controlView: NSView) {
        isHighlighted = flag
        (controlView as? CapsuleActionButton)?.setPressed(flag)
    }

    private func resolvedTintColor(in controlView: NSView) -> NSColor {
        let base = (controlView as? NSButton)?.contentTintColor ?? .labelColor
        return base.withAlphaComponent(isEnabled ? base.alphaComponent : base.alphaComponent * 0.45)
    }

    private func attributedTitle(color: NSColor) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        paragraph.alignment = alignment
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font ?? NSFont.systemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: color,
            .paragraphStyle: paragraph
        ]
        return NSAttributedString(string: title, attributes: attributes)
    }

    private func contentLayout(in rect: NSRect) -> (imageRect: NSRect, titleRect: NSRect) {
        let inset = rect.insetBy(dx: Self.horizontalPadding, dy: 0)
        let hasImage = image != nil && imagePosition != .noImage
        let hasTitle = imagePosition != .imageOnly && !title.isEmpty

        if hasImage && hasTitle, let image = image {
            let imageSize = image.size
            let titleSize = attributedTitle(color: .labelColor).size()
            let maxTitleWidth = max(0, inset.width - imageSize.width - Self.imageSpacing)
            let titleWidth = min(ceil(titleSize.width), maxTitleWidth)
            let totalWidth = imageSize.width + Self.imageSpacing + titleWidth
            let startX: CGFloat
            switch alignment {
            case .left: startX = inset.minX
            case .right: startX = inset.maxX - totalWidth
            default: startX = inset.minX + floor((inset.width - totalWidth) / 2)
            }
            let imageRect = NSRect(x: startX, y: floor(inset.midY - imageSize.height / 2),
                                   width: imageSize.width, height: imageSize.height)
            let titleRect = NSRect(x: startX + imageSize.width + Self.imageSpacing,
                                   y: floor(inset.midY - ceil(titleSize.height) / 2),
                                   width: titleWidth, height: ceil(titleSize.height))
            return (imageRect, titleRect)
        }

        if hasImage, let image = image {
            let imageSize = image.size
            let startX = inset.minX + floor((inset.width - imageSize.width) / 2)
            let imageRect = NSRect(x: startX, y: floor(inset.midY - imageSize.height / 2),
                                   width: imageSize.width, height: imageSize.height)
            return (imageRect, .zero)
        }

        if hasTitle {
            let titleSize = attributedTitle(color: .labelColor).size()
            let titleWidth = min(ceil(titleSize.width), max(0, inset.width))
            let startX: CGFloat
            switch alignment {
            case .left: startX = inset.minX
            case .right: startX = inset.maxX - titleWidth
            default: startX = inset.minX + floor((inset.width - titleWidth) / 2)
            }
            let titleRect = NSRect(x: startX, y: floor(inset.midY - ceil(titleSize.height) / 2),
                                   width: titleWidth, height: ceil(titleSize.height))
            return (.zero, titleRect)
        }

        return (.zero, .zero)
    }

    private func tintedTemplateImage(_ image: NSImage, color: NSColor) -> NSImage {
        let tinted = NSImage(size: image.size, flipped: false) { rect in
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
            color.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        tinted.isTemplate = false
        return tinted
    }
}

final class CapsuleActionButton: ActionButton {
    override class var cellClass: AnyClass? {
        get { CapsuleButtonCell.self }
        set {}
    }

    init(_ title: String = "", emphasized: Bool = false, action: @escaping () -> Void = {}) {
        super.init(frame: .zero)
        self.title = title
        actionHandler = action
        target = self
        self.action = #selector(invoke)
        controlSize = .small
        bezelStyle = .inline
        setButtonType(.momentaryChange)
        isBordered = false
        alignment = .center
        font = .systemFont(ofSize: 11, weight: .semibold)
        wantsLayer = true
        layer?.masksToBounds = true
        setEmphasized(emphasized)
    }

    required init?(coder: NSCoder) { nil }

    private var emphasized = false
    private var pressed = false
    private(set) var onboardingHighlight = false

    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }

    override var isEnabled: Bool {
        didSet { updateLayerColors() }
    }

    fileprivate func setPressed(_ pressed: Bool) {
        guard self.pressed != pressed else { return }
        self.pressed = pressed
        updateLayerColors()
    }

    func setOnboardingHighlight(_ highlighted: Bool, restartPulse: Bool = false) {
        if onboardingHighlight != highlighted {
            onboardingHighlight = highlighted
            updateLayerColors()
        }
        updateBorderPulse(for: self, active: highlighted, restart: restartPulse)
    }

    override var isHidden: Bool {
        didSet { updateBorderPulse(for: self, active: onboardingHighlight) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateBorderPulse(for: self, active: onboardingHighlight)
    }

    func setEmphasized(_ emphasized: Bool) {
        self.emphasized = emphasized
        contentTintColor = emphasized ? .white : .labelColor
        updateLayerColors()
    }

    override var intrinsicContentSize: NSSize {
        cell?.cellSize ?? super.intrinsicContentSize
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
    }

    override func viewDidChangeEffectiveAppearance() { updateLayerColors() }

    private func updateLayerColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let base: NSColor = emphasized ? .controlAccentColor : .labelColor.withAlphaComponent(0.07)
            let color: NSColor
            if pressed && isEnabled {
                color = emphasized ? (base.blended(withFraction: 0.18, of: .black) ?? base)
                    : .labelColor.withAlphaComponent(0.14)
            } else {
                color = base
            }
            layer?.backgroundColor = color.withAlphaComponent(isEnabled ? color.alphaComponent : color.alphaComponent * 0.45).cgColor
            layer?.borderWidth = onboardingHighlight ? 2 : 0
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

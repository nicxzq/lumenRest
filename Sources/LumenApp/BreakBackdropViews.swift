import AppKit
import LumenCore
import QuartzCore

private protocol BackdropRendering: AnyObject {
    func update(hour: Int, clockText: String)
    func releaseResources()
}

final class BreakBackdropHostView: NSView {
    private var backdrop: (NSView & BackdropRendering)?
    private var fadingBackdrop: (NSView & BackdropRendering)?
    private var renderedStyle: BreakBackgroundStyle?
    var displayedStyle: BreakBackgroundStyle? { renderedStyle }
    private var isSecondary = false

    func setStyle(_ style: BreakBackgroundStyle, image: CGImage?, secondary: Bool,
                  hour: Int, clockText: String, animated: Bool) {
        let renderedStyle: BreakBackgroundStyle = style == .customImage && image == nil ? .dynamicSky : style
        if self.renderedStyle == renderedStyle, isSecondary == secondary,
           renderedStyle != .customImage || (backdrop as? WallpaperBackdropView)?.displays(image) == true {
            update(hour: hour, clockText: clockText)
            return
        }

        discard(fadingBackdrop)
        fadingBackdrop = nil
        let crossfade = animated && renderedStyle != .customImage && self.renderedStyle != .customImage
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if crossfade {
            fadingBackdrop = backdrop
        } else {
            discard(backdrop)
        }
        let next: NSView & BackdropRendering
        switch renderedStyle {
        case .dynamicSky:
            next = SkyBackdropView(secondary: secondary)
        case .auroraWave:
            next = AuroraBackdropView()
        case .starlightfield:
            next = StarlightBackdropView()
        case .minimalFlipClock:
            next = MinimalClockBackdropView(secondary: secondary)
        case .customImage:
            // A missing custom image resolves to the sky above.
            guard let image = image else { return }
            next = WallpaperBackdropView(image: image)
        }

        self.renderedStyle = renderedStyle
        isSecondary = secondary
        backdrop = next
        next.frame = bounds
        next.autoresizingMask = [.width, .height]
        next.update(hour: hour, clockText: clockText)
        if let previous = fadingBackdrop, let layer = next.layer {
            addSubview(next, positioned: .above, relativeTo: previous)
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.0
            fade.toValue = 1.0
            fade.duration = 0.25
            layer.add(fade, forKey: "fadeIn")
            DispatchQueue.main.asyncAfter(deadline: .now() + fade.duration) { [weak self, weak previous] in
                guard let self = self, let previous = previous, self.fadingBackdrop === previous else { return }
                self.discard(previous)
                self.fadingBackdrop = nil
            }
        } else {
            discard(fadingBackdrop)
            fadingBackdrop = nil
            addSubview(next, positioned: .below, relativeTo: nil)
        }
    }

    func update(hour: Int, clockText: String) {
        backdrop?.update(hour: hour, clockText: clockText)
    }

    func releaseResources() {
        discard(fadingBackdrop)
        discard(backdrop)
        fadingBackdrop = nil
        backdrop = nil
        renderedStyle = nil
    }

    private func discard(_ view: (NSView & BackdropRendering)?) {
        view?.releaseResources()
        view?.layer?.removeAllAnimations()
        view?.removeFromSuperview()
    }
}

private func backdropColor(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255,
            green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: alpha).cgColor
}

private func withoutLayerActions(_ changes: () -> Void) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    changes()
    CATransaction.commit()
}

private func addBackdropClock(to view: NSView, size: CGFloat, opacity: CGFloat) -> NSTextField {
    let clock = label(size: size, weight: .light, color: .white.withAlphaComponent(opacity), digits: true)
    view.addSubview(clock)
    clock.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
        clock.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -34),
        clock.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -24)
    ])
    return clock
}

private final class SkyBackdropView: NSVisualEffectView, BackdropRendering {
    private static let palettes: [[UInt32]] = [
        [0x334968, 0x645873, 0x9D7778],
        [0x26465E, 0x3C666E, 0x648583],
        [0x2C324E, 0x574257, 0x86636B],
        [0x141E35, 0x233748, 0x365258]
    ]
    private let gradient = CAGradientLayer()
    private var clock: NSTextField?
    private var paletteIndex: Int?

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
        if secondary { clock = addBackdropClock(to: self, size: 15, opacity: 0.82) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func layout() {
        super.layout()
        withoutLayerActions { gradient.frame = bounds }
    }

    func update(hour: Int, clockText: String) {
        if let clock = clock, clock.stringValue != clockText { clock.stringValue = clockText }
        let index: Int
        switch hour {
        case 5..<9: index = 0
        case 9..<17: index = 1
        case 17..<21: index = 2
        default: index = 3
        }
        guard paletteIndex != index else { return }
        paletteIndex = index
        withoutLayerActions {
            gradient.colors = Self.palettes[index].map { backdropColor($0, alpha: 0.90) }
        }
    }

    func releaseResources() {
        gradient.removeAllAnimations()
    }
}

private class LayerBackdropView: NSView, BackdropRendering {
    let decoration = CALayer()

    init(background: UInt32) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = backdropColor(background)
        layer?.masksToBounds = true
        layer?.addSublayer(decoration)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func layout() {
        super.layout()
        withoutLayerActions {
            decoration.frame = bounds
            decoration.sublayers?.forEach { $0.frame = decoration.bounds }
        }
    }

    func update(hour: Int, clockText: String) {}

    func releaseResources() {
        decoration.sublayers?.forEach { $0.removeAllAnimations() }
    }
}

private final class AuroraBackdropView: LayerBackdropView {
    init() {
        super.init(background: 0x0A1528)
        addWave(colors: [0x0A1528, 0x1B756E, 0x75D6AA],
                shifted: [0x0A1528, 0x246976, 0x65CDBE], start: CGPoint(x: 0.10, y: 1),
                end: CGPoint(x: 0.72, y: 0.16), displacement: 72, phase: 0)
        addWave(colors: [0x0A1528, 0x493F8C, 0x8D7BD0],
                shifted: [0x0A1528, 0x3F508C, 0x8697DA], start: CGPoint(x: 0.87, y: 0.84),
                end: CGPoint(x: 0.24, y: 0.08), displacement: -96, phase: 3.5)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private func addWave(colors: [UInt32], shifted: [UInt32], start: CGPoint, end: CGPoint,
                         displacement: CGFloat, phase: CFTimeInterval) {
        let wave = CAGradientLayer()
        wave.startPoint = start
        wave.endPoint = end
        wave.locations = [0, 0.60, 1]
        let alphas: [CGFloat] = [0, 0.28, 0.55]
        wave.colors = zip(colors, alphas).map { backdropColor($0.0, alpha: $0.1) }
        decoration.addSublayer(wave)
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }

        let drift = CABasicAnimation(keyPath: "transform.translation.x")
        drift.fromValue = -displacement
        drift.toValue = displacement
        let tint = CABasicAnimation(keyPath: "colors")
        tint.fromValue = wave.colors
        tint.toValue = zip(shifted, alphas).map { backdropColor($0.0, alpha: $0.1) }
        for animation in [drift, tint] {
            animation.duration = 7
            animation.autoreverses = true
            animation.repeatCount = .infinity
            animation.beginTime = wave.convertTime(CACurrentMediaTime(), from: nil) - phase
            animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        }
        wave.add(drift, forKey: "drift")
        wave.add(tint, forKey: "tint")
    }

    override func layout() {
        super.layout()
        withoutLayerActions {
            // Give both waves room to drift past the window edges.
            decoration.sublayers?.forEach { $0.frame = decoration.bounds.insetBy(dx: -100, dy: 0) }
        }
    }
}

private final class StarlightBackdropView: LayerBackdropView {
    private let stars = [CAShapeLayer(), CAShapeLayer()]
    private var starFieldSize: CGSize?

    init() {
        super.init(background: 0x080F20)
        for (index, group) in stars.enumerated() {
            group.fillColor = backdropColor(index == 0 ? 0xDAE8FF : 0xA3C3F1)
            group.opacity = 0.58
            decoration.addSublayer(group)
            guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { continue }

            let twinkle = CABasicAnimation(keyPath: "opacity")
            twinkle.fromValue = 0.30
            twinkle.toValue = 0.76
            twinkle.duration = 5
            twinkle.autoreverses = true
            twinkle.repeatCount = .infinity
            twinkle.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            twinkle.beginTime = group.convertTime(CACurrentMediaTime(), from: nil) - Double(index) * 5
            group.add(twinkle, forKey: "twinkle")
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func layout() {
        super.layout()
        guard starFieldSize != bounds.size else { return }
        starFieldSize = bounds.size
        withoutLayerActions {
            var seed: UInt32 = 0x4C554D45
            func nextFraction() -> CGFloat {
                seed = 1_664_525 &* seed &+ 1_013_904_223
                return CGFloat(seed >> 8) / 16_777_216
            }

            for group in stars {
                let path = CGMutablePath()
                for _ in 0..<80 {
                    let x = nextFraction() * bounds.width
                    let y = nextFraction() * bounds.height
                    let diameter = 0.7 + nextFraction() * 1.8
                    path.addEllipse(in: CGRect(x: x, y: y, width: diameter, height: diameter))
                }
                group.path = path
            }
        }
    }
}

private final class MinimalClockBackdropView: LayerBackdropView {
    private var clock: NSTextField?

    init(secondary: Bool) {
        super.init(background: 0x0E1116)
        let glow = CAGradientLayer()
        glow.type = .radial
        glow.colors = [backdropColor(0x617087, alpha: 0.20), backdropColor(0x617087, alpha: 0)]
        glow.startPoint = CGPoint(x: 0.83, y: 0.13)
        glow.endPoint = CGPoint(x: 0.32, y: 0.65)
        decoration.addSublayer(glow)
        if secondary { clock = addBackdropClock(to: self, size: 28, opacity: 0.72) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func update(hour: Int, clockText: String) {
        if let clock = clock, clock.stringValue != clockText { clock.stringValue = clockText }
    }
}

private final class WallpaperBackdropView: LayerBackdropView {
    private let bitmap = CALayer()

    func displays(_ image: CGImage?) -> Bool { (bitmap.contents as AnyObject?) === image }

    init(image: CGImage) {
        super.init(background: 0x0E1116)
        bitmap.contents = image
        bitmap.contentsGravity = .resizeAspectFill
        decoration.addSublayer(bitmap)
        let shade = CALayer()
        shade.backgroundColor = backdropColor(0x000000, alpha: 0.60)
        decoration.addSublayer(shade)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func releaseResources() {
        withoutLayerActions { bitmap.contents = nil }
        super.releaseResources()
    }
}

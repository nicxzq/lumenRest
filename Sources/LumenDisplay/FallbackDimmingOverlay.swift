import AppKit
import CoreGraphics
import LumenCore

final class FallbackDimmingOverlay {
    private var windows: [CGDirectDisplayID: NSWindow] = [:]

    func update(id: CGDirectDisplayID, kelvin: Int, brightness: Double, strength: Double) {
        guard let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
        }) else {
            remove(id)
            return
        }
        let rgb = EyeShieldModel.kelvinToRGB(kelvin: kelvin)
        let tintAlpha = (1 - rgb.b) * 0.16 * strength
        let dimAlpha = (1 - brightness) * 0.65 * strength
        let alpha = dimAlpha + tintAlpha * (1 - dimAlpha)
        guard alpha > 0 else {
            remove(id)
            return
        }
        let tintFraction = tintAlpha * (1 - dimAlpha) / alpha
        let window = windows[id] ?? makeWindow(for: screen)
        windows[id] = window
        window.setFrame(screen.frame, display: false)
        window.backgroundColor = NSColor(
            srgbRed: CGFloat(tintFraction), green: CGFloat(rgb.g * tintFraction),
            blue: CGFloat(rgb.b * tintFraction), alpha: CGFloat(alpha)
        )
        window.orderFrontRegardless()
    }

    func remove(_ id: CGDirectDisplayID) {
        windows.removeValue(forKey: id)?.close()
    }

    func retainDisplays(_ ids: Set<CGDirectDisplayID>) {
        for id in Array(windows.keys) where !ids.contains(id) { remove(id) }
    }

    func removeAll() {
        retainDisplays([])
    }

    private func makeWindow(for screen: NSScreen) -> NSWindow {
        let window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        window.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue - 1)
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        window.isOpaque = false
        window.hasShadow = false
        window.animationBehavior = .none
        return window
    }
}

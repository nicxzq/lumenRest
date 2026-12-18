import AppKit
import CoreGraphics
import LumenCore

public struct AppContext: Equatable {
    public let frontmostBundleID: String?
    public let isFullscreen: Bool
    public let isFullscreenExcluded: Bool
    public let isColorExcluded: Bool
}

/// Use on the main thread. Reads window geometry only.
public struct AppContextSensor {
    public var excludedFullscreenBundleIDs: Set<String>
    public var excludedColorBundleIDs: Set<String>

    public init(excludedFullscreenBundleIDs: Set<String> = [], excludedColorBundleIDs: Set<String> = []) {
        self.excludedFullscreenBundleIDs = excludedFullscreenBundleIDs
        self.excludedColorBundleIDs = excludedColorBundleIDs
    }

    public func sample() -> AppContext {
        let app = NSWorkspace.shared.frontmostApplication
        let id = app?.bundleIdentifier
        return AppContext(
            frontmostBundleID: id,
            isFullscreen: app.map { isFullscreen(pid: $0.processIdentifier) } ?? false,
            isFullscreenExcluded: id.map { excludedFullscreenBundleIDs.contains($0) } ?? false,
            isColorExcluded: id.map {
                LumenSettings.defaultColorBundleIDs.contains($0) || excludedColorBundleIDs.contains($0)
            } ?? false
        )
    }

    private func isFullscreen(pid: pid_t) -> Bool {
        let screens = NSScreen.screens.compactMap { screen -> CGRect? in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            // CG window bounds and display bounds both use the global top-left coordinate system.
            return CGDisplayBounds(id.uint32Value)
        }
        guard let windows = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
        ) as? [[String: Any]] else { return false }
        return windows.contains { window in
            guard window[kCGWindowOwnerPID as String] as? pid_t == pid,
                  window[kCGWindowLayer as String] as? Int == 0,
                  let bounds = window[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return false }
            return screens.contains { screen in
                let tolerance: CGFloat = 2
                return abs(frame.minX - screen.minX) <= tolerance && abs(frame.minY - screen.minY) <= tolerance
                    && abs(frame.maxX - screen.maxX) <= tolerance && abs(frame.maxY - screen.maxY) <= tolerance
            }
        }
    }
}

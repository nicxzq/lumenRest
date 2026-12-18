import AppKit
import CoreGraphics
import LumenCore

private let displayReconfigured = Notification.Name("LumenDisplay.displayReconfigured")
private let reconfigurationCallback: CGDisplayReconfigurationCallBack = { _, flags, context in
    guard !flags.contains(.beginConfigurationFlag), let context = context else { return }
    let identity = UInt(bitPattern: context)
    DispatchQueue.main.async {
        NotificationCenter.default.post(name: displayReconfigured, object: nil, userInfo: ["identity": identity])
    }
}

/// Own one controller per app. Create, use, and release it on the main thread.
public final class DisplayController {
    /// JSON-encodable per-display calibration, keyed by `displayUUID(for:)`.
    public var calibrations: [UUID: DisplayCalibrationOffset] = [:] {
        didSet { if calibrations != oldValue { reapply() } }
    }
    public let nightShiftMonitor = NightShiftMonitor()

    private let gamma = GammaLUTEngine()
    private let overlay = FallbackDimmingOverlay()
    private let hotkey = GlobalHotkeyManager()
    private var observations: [(NotificationCenter, NSObjectProtocol)] = []
    private var registeredDisplayCallback = false
    private var pendingRefresh: DispatchWorkItem?
    private var fade: Timer?
    private var latestApplied: EyeShieldOutput?
    private var strength: Double = 1
    private var emergencySuspended = false
    private var refreshNeeded = false

    public init() {
        let context = Unmanaged.passUnretained(self).toOpaque()
        let identity = UInt(bitPattern: context)
        registeredDisplayCallback = CGDisplayRegisterReconfigurationCallback(reconfigurationCallback, context) == .success
        observe(.default, name: displayReconfigured) { [weak self] notification in
            guard notification.userInfo?["identity"] as? UInt == identity else { return }
            self?.scheduleRefresh()
        }
        observe(.default, name: NSApplication.didChangeScreenParametersNotification) { [weak self] _ in
            self?.scheduleRefresh()
        }
        observe(NSWorkspace.shared.notificationCenter, name: NSWorkspace.didWakeNotification) { [weak self] _ in
            self?.scheduleRefresh()
        }
        observe(.default, name: NSApplication.willTerminateNotification) { [weak self] _ in
            self?.shutdown()
        }
    }

    deinit { shutdown() }

    public static func displayUUID(for id: CGDirectDisplayID) -> UUID? {
        guard let raw = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return nil }
        return UUID(uuidString: CFUUIDCreateString(nil, raw) as String)
    }

    public func loadCalibrations(from url: URL) throws {
        calibrations = try JSONDecoder().decode([UUID: DisplayCalibrationOffset].self, from: Data(contentsOf: url))
    }

    public func saveCalibrations(to url: URL) throws {
        try JSONEncoder().encode(calibrations).write(to: url, options: .atomic)
    }

    /// Call with the latest app context and schedule time. Professional app suppression fades to ColorSync.
    @discardableResult
    public func update(
        model: EyeShieldModel,
        at date: Date = Date(),
        calendar: Calendar = .current,
        frontmostBundleID: String? = nil,
        excludedColorBundleIDs: Set<String> = [],
        yieldToNightShift: Bool = false
    ) -> EyeShieldOutput {
        let reason: String?
        if let id = frontmostBundleID,
           LumenSettings.defaultColorBundleIDs.contains(id) || excludedColorBundleIDs.contains(id) {
            reason = "Color-sensitive app: \(id)"
        } else if yieldToNightShift && nightShiftMonitor.isNightShiftActive {
            reason = "Night Shift"
        } else if emergencySuspended {
            reason = "Emergency reset"
        } else {
            reason = nil
        }
        let output = model.evaluate(at: date, calendar: calendar, suppressedReason: reason)
        if output.active {
            let needsApply = latestApplied != output || fade != nil || refreshNeeded
            fade?.invalidate()
            fade = nil
            strength = 1
            latestApplied = output
            if needsApply { reapply() }
        } else if output.suppressedReason != nil && !emergencySuspended {
            fadeToColorSync()
        } else {
            restore()
        }
        return output
    }

    /// Restores display color immediately and removes all dimming windows.
    public func restore(forceSystemReset: Bool = false) {
        fade?.invalidate()
        fade = nil
        latestApplied = nil
        refreshNeeded = false
        strength = 1
        overlay.removeAll()
        gamma.restore(forceSystemReset: forceSystemReset)
    }

    /// Register the safety reset. The coordinator callback should reset the focus engine and close break UI.
    @discardableResult
    public func configureEmergencyReset(enabled: Bool = true, onReset: @escaping () -> Void) -> OSStatus {
        guard enabled else {
            hotkey.unregister()
            return noErr
        }
        return hotkey.register { [weak self] in
            guard let self = self else { return }
            self.emergencySuspended = true
            self.restore()
            onReset()
        }
    }

    /// Allows subsequent updates to enable color again after an emergency reset.
    public func resumeAfterEmergencyReset() {
        emergencySuspended = false
    }

    public func shutdown() {
        pendingRefresh?.cancel()
        pendingRefresh = nil
        observations.forEach { $0.0.removeObserver($0.1) }
        observations.removeAll()
        if registeredDisplayCallback {
            CGDisplayRemoveReconfigurationCallback(reconfigurationCallback, Unmanaged.passUnretained(self).toOpaque())
            registeredDisplayCallback = false
        }
        hotkey.unregister()
        restore()
    }

    private func observe(_ center: NotificationCenter, name: Notification.Name, handler: @escaping (Notification) -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main, using: handler)
        observations.append((center, token))
    }

    private func scheduleRefresh() {
        pendingRefresh?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.pendingRefresh = nil
            self?.reapply()
        }
        pendingRefresh = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(500), execute: work)
    }

    private func reapply() {
        guard let output = latestApplied else { return }
        guard let ids = gamma.onlineDisplays() else {
            refreshNeeded = true
            return
        }
        refreshNeeded = false
        let idsSet = Set(ids)
        gamma.retainDisplays(idsSet)
        overlay.retainDisplays(idsSet)
        for id in ids {
            let calibration = Self.displayUUID(for: id).flatMap { calibrations[$0] } ?? DisplayCalibrationOffset()
            let target = calibration.adjusted(kelvin: output.kelvin, brightness: output.brightness)
            if target.kelvin == EyeShieldConstants.maxKelvin && target.brightness == 1 {
                gamma.restoreDisplay(id)
                overlay.remove(id)
            } else if gamma.apply(to: id, kelvin: target.kelvin, brightness: target.brightness, strength: strength) {
                overlay.remove(id)
            } else {
                overlay.update(id: id, kelvin: target.kelvin, brightness: target.brightness, strength: strength)
            }
        }
    }

    private func fadeToColorSync() {
        guard latestApplied != nil, fade == nil else { return }
        let started = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            let progress = min(1, (ProcessInfo.processInfo.systemUptime - started) / 0.35)
            if progress >= 1 {
                self.restore()
            } else {
                self.strength = 1 - progress * progress * (3 - 2 * progress)
                self.reapply()
            }
        }
        fade = timer
        RunLoop.main.add(timer, forMode: .common)
    }
}

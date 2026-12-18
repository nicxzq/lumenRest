import AppKit

public enum SystemLifecycleEvent {
    case willSleep, didWake, screenLocked, screenUnlocked
}

/// Delivers lifecycle events on the main thread.
public final class SystemLifecycleSensor {
    public var onEvent: ((SystemLifecycleEvent) -> Void)?
    private var observations: [(NotificationCenter, NSObjectProtocol)] = []

    public init() {}
    deinit { stopMonitoring() }

    public func startMonitoring() {
        guard observations.isEmpty else { return }
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        observe(workspace, name: NSWorkspace.willSleepNotification, event: .willSleep)
        observe(workspace, name: NSWorkspace.didWakeNotification, event: .didWake)
        observe(distributed, name: Notification.Name("com.apple.screenIsLocked"), event: .screenLocked)
        observe(distributed, name: Notification.Name("com.apple.screenIsUnlocked"), event: .screenUnlocked)
    }

    public func stopMonitoring() {
        observations.forEach { $0.0.removeObserver($0.1) }
        observations.removeAll()
    }

    private func observe(_ center: NotificationCenter, name: Notification.Name, event: SystemLifecycleEvent) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            self?.onEvent?(event)
        }
        observations.append((center, token))
    }
}

import AppKit
import Darwin

public final class SingleInstanceGuard {
    public static let shared = SingleInstanceGuard()
    public static let activatePrimaryNotification = Notification.Name("com.lumenrest.app.activatePrimary")

    private var lockFD: Int32?
    private var observer: NSObjectProtocol?

    private init() {}

    deinit {
        stopObserving()
        if let lockFD = lockFD { Darwin.close(lockFD) }
    }

    public static func tryAcquireLock(at lockURL: URL) -> Int32? {
        let fd = Darwin.open(lockURL.path, O_CREAT | O_RDWR | O_CLOEXEC, mode_t(0o600))
        guard fd >= 0 else { return nil }
        // Swift 5.7 resolves Darwin.flock to the fcntl struct when qualified.
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            Darwin.close(fd)
            return nil
        }
        return fd
    }

    // App startup and observer registration are owned by the main thread.
    public func acquireOrNotifyPrimary(lockDirectory: URL) -> Bool {
        if lockFD != nil { return true }
        if let fd = Self.tryAcquireLock(at: lockDirectory.appendingPathComponent("instance.lock")) {
            lockFD = fd
            return true
        }

        DistributedNotificationCenter.default().postNotificationName(
            Self.activatePrimaryNotification, object: nil,
            userInfo: ["action": "openPopover"], deliverImmediately: true
        )
        let identifier = Bundle.main.bundleIdentifier ?? "com.lumenrest.app"
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
            where app.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            if app.activate(options: [.activateIgnoringOtherApps]) { break }
        }
        return false
    }

    public func observeActivation(onActivate: @escaping () -> Void) {
        stopObserving()
        observer = DistributedNotificationCenter.default().addObserver(
            forName: Self.activatePrimaryNotification, object: nil, queue: .main
        ) { _ in onActivate() }
    }

    public func stopObserving() {
        guard let observer = observer else { return }
        DistributedNotificationCenter.default().removeObserver(observer)
        self.observer = nil
    }
}

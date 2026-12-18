import LumenCore

/// Main-thread entry point for the focus engine and display coordinator.
public final class SensorHub {
    public let idle = IdleSensor()
    public let meeting = MeetingSensor()
    public let lifecycle = SystemLifecycleSensor()
    public var appContext: AppContextSensor

    public init(settings: LumenSettings = LumenSettings()) {
        appContext = AppContextSensor(
            excludedFullscreenBundleIDs: settings.excludedFullscreenBundleIDs,
            excludedColorBundleIDs: settings.excludedColorBundleIDs
        )
    }

    public func updateSettings(_ settings: LumenSettings) {
        appContext.excludedFullscreenBundleIDs = settings.excludedFullscreenBundleIDs
        appContext.excludedColorBundleIDs = settings.excludedColorBundleIDs
    }

    public func startMonitoring() {
        lifecycle.startMonitoring()
        meeting.startMonitoring()
    }

    public func stopMonitoring() {
        lifecycle.stopMonitoring()
        meeting.stopMonitoring()
    }

    public func sample() -> (snapshot: SensorSnapshot, idleSeconds: Double, frontmostBundleID: String?) {
        let context = appContext.sample()
        let snapshot = SensorSnapshot(
            isInMeeting: meeting.lastSample ?? meeting.isInMeeting(),
            isFullscreenApp: context.isFullscreen,
            isFrontmostExcluded: context.isFullscreenExcluded,
            secondsSinceLastKeystroke: idle.secondsSinceLastKeystroke
        )
        return (snapshot, idle.idleSeconds, context.frontmostBundleID)
    }
}

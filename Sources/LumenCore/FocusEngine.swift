import Foundation

public enum BreakKind: Equatable, Codable {
    case short
    case long
}

public enum RhythmPreset: Equatable, Codable {
    /// 20m focus -> 20s short break
    case twentyTwentyTwenty
    /// 25m focus -> 5m short break, every 4 rounds -> 15m long break
    case pomodoro
    /// 50m focus -> 10m short break
    case deepWork
    /// Fully custom durations in seconds
    case custom(
        focusSeconds: Double,
        shortBreakSeconds: Double,
        longBreakSeconds: Double?,
        roundsBeforeLongBreak: Int?
    )

    public var focusSeconds: Double {
        switch self {
        case .twentyTwentyTwenty: return 20 * 60
        case .pomodoro: return 25 * 60
        case .deepWork: return 50 * 60
        case let .custom(focus, _, _, _): return max(1, focus)
        }
    }

    public var shortBreakSeconds: Double {
        switch self {
        case .twentyTwentyTwenty: return 20
        case .pomodoro: return 5 * 60
        case .deepWork: return 10 * 60
        case let .custom(_, shortBreak, _, _): return max(1, shortBreak)
        }
    }

    public var longBreakSeconds: Double? {
        switch self {
        case .twentyTwentyTwenty: return nil
        case .pomodoro: return 15 * 60
        case .deepWork: return nil
        case let .custom(_, _, longBreak, _): return longBreak.map { max(1, $0) }
        }
    }

    public var roundsBeforeLongBreak: Int? {
        switch self {
        case .twentyTwentyTwenty: return nil
        case .pomodoro: return 4
        case .deepWork: return nil
        case let .custom(_, _, _, rounds): return rounds.map { max(1, $0) }
        }
    }

    public func nextBreakKind(completedRoundsInCycle: Int) -> BreakKind {
        guard let longRounds = roundsBeforeLongBreak, longBreakSeconds != nil else {
            return .short
        }
        return (completedRoundsInCycle + 1) >= longRounds ? .long : .short
    }

    public func duration(for kind: BreakKind) -> Double {
        switch kind {
        case .short:
            return shortBreakSeconds
        case .long:
            return longBreakSeconds ?? shortBreakSeconds
        }
    }

    public var maxBreakDuration: Double {
        max(shortBreakSeconds, longBreakSeconds ?? shortBreakSeconds)
    }
}

public struct BlinkConfig: Equatable, Codable {
    public var enabled: Bool
    /// Interval between blink prompts while focusing (default 8m = 480s).
    public var intervalSeconds: Double
    /// Duration of the gentle edge breathing prompt (default 2s).
    public var durationSeconds: Double

    public init(enabled: Bool = true, intervalSeconds: Double = 480, durationSeconds: Double = 2) {
        self.enabled = enabled
        self.intervalSeconds = max(1, intervalSeconds)
        self.durationSeconds = max(0.5, durationSeconds)
    }
}

public struct IdleConfig: Equatable, Codable {
    /// T1: Short idle threshold to freeze timer (default 3m = 180s).
    public var shortIdleThresholdSeconds: Double
    /// T2: Long idle threshold to record a natural break & reset round (default 10m = 600s).
    public var longIdleThresholdSeconds: Double

    public init(shortIdleThresholdSeconds: Double = 180, longIdleThresholdSeconds: Double = 600) {
        self.shortIdleThresholdSeconds = max(1, shortIdleThresholdSeconds)
        self.longIdleThresholdSeconds = max(shortIdleThresholdSeconds, longIdleThresholdSeconds)
    }

    /// Enforces `T2 >= current preset break duration`.
    public func effectiveLongIdleThreshold(for breakDuration: Double) -> Double {
        max(longIdleThresholdSeconds, breakDuration)
    }
}

public enum FocusPhase: Equatable {
    case idleWaitingFirstActivity
    case focusing
    case awayPaused(idleDuration: Double)
    case preBreak(kind: BreakKind, remainingSeconds: Double, presentation: BreakPresentation)
    case onBreak(
        kind: BreakKind,
        remainingSeconds: Double,
        totalDuration: Double,
        presentation: BreakPresentation,
        controls: BreakControls
    )
    case meetingSuspended(kind: BreakKind)
    case pausedByUser(untilMonotonic: Double?)
}

/// Core multi-rhythm focus & eye-rest state machine (pure Swift, zero AppKit dependency).
public final class FocusEngine {
    public let clock: LumenClock
    public var preset: RhythmPreset
    public var blinkConfig: BlinkConfig
    public var idleConfig: IdleConfig
    public var arbiterConfig: ArbiterConfig
    public var preBreakDurationSeconds: Double

    /// Called synchronously after leaving pre-break, including when the break starts.
    public var onPreBreakEnded: (() -> Void)?
    public private(set) var phase: FocusPhase = .idleWaitingFirstActivity {
        didSet {
            guard case .preBreak = oldValue else { return }
            if case .preBreak = phase { return }
            onPreBreakEnded?()
        }
    }
    public private(set) var focusElapsedSeconds: Double = 0
    public private(set) var completedRoundsInCycle: Int = 0
    public private(set) var stats: StatsStore

    // Deferral & snooze tracking
    public private(set) var snoozeCount: Int = 0
    public private(set) var totalDeferredSeconds: Double = 0
    public private(set) var typingGraceUsedSeconds: Double = 0

    // Blink micro-prompt tracking
    public private(set) var blinkElapsedSeconds: Double = 0
    public private(set) var isBlinkPromptActive: Bool = false
    public private(set) var blinkPromptRemainingSeconds: Double = 0

    // Internal timing & meeting edge detection
    private var lastTickMonotonic: Double
    private var wasInMeeting: Bool = false
    private var lastMeetingEndedMonotonic: Double?

    public init(
        clock: LumenClock,
        preset: RhythmPreset = .twentyTwentyTwenty,
        blinkConfig: BlinkConfig = BlinkConfig(),
        idleConfig: IdleConfig = IdleConfig(),
        arbiterConfig: ArbiterConfig = ArbiterConfig(),
        preBreakDurationSeconds: Double = 10.0
    ) {
        self.clock = clock
        self.preset = preset
        self.blinkConfig = blinkConfig
        self.idleConfig = idleConfig
        self.arbiterConfig = arbiterConfig
        self.preBreakDurationSeconds = max(1.0, preBreakDurationSeconds)
        self.stats = StatsStore(initialDate: clock.currentDate, calendar: clock.calendar)
        self.lastTickMonotonic = clock.monotonicSeconds
    }

    public var focusRemainingSeconds: Double {
        max(0, preset.focusSeconds - focusElapsedSeconds)
    }

    public var nextBreakKind: BreakKind {
        preset.nextBreakKind(completedRoundsInCycle: completedRoundsInCycle)
    }

    public var effectiveLongIdleThresholdSeconds: Double {
        idleConfig.effectiveLongIdleThreshold(for: preset.maxBreakDuration)
    }

    /// Main deterministic tick. Advances state based on `clock.monotonicSeconds` and `clock.currentDate`.
    public func tick(idleSeconds: Double, sensorSnapshot rawSnapshot: SensorSnapshot = SensorSnapshot()) {
        let nowMono = clock.monotonicSeconds
        let dt = max(0, nowMono - lastTickMonotonic)
        lastTickMonotonic = nowMono

        // 1. Cross-day rollover check.
        if stats.rolloverIfNeeded(for: clock.currentDate, calendar: clock.calendar) {
            resetCurrentRoundState()
            phase = .idleWaitingFirstActivity
        }

        // 2. Track meeting-end timestamp if caller didn't explicitly supply secondsSinceMeetingEnded.
        var snapshot = rawSnapshot
        if snapshot.isInMeeting {
            wasInMeeting = true
        } else {
            if wasInMeeting {
                wasInMeeting = false
                lastMeetingEndedMonotonic = nowMono
            }
            if snapshot.secondsSinceMeetingEnded == nil, let endedAt = lastMeetingEndedMonotonic {
                snapshot.secondsSinceMeetingEnded = max(0, nowMono - endedAt)
            }
        }

        // 3. State dispatch.
        switch phase {
        case .idleWaitingFirstActivity:
            // First user activity starts the day / new round.
            if idleSeconds < idleConfig.shortIdleThresholdSeconds {
                if stats.currentDay.firstActivityTimestamp == nil {
                    stats.currentDay.firstActivityTimestamp = clock.currentDate
                }
                phase = .focusing
            }

        case .pausedByUser(let untilMonotonic):
            if let until = untilMonotonic, nowMono >= until {
                phase = .focusing
            }

        case .onBreak(let kind, let remaining, let total, let presentation, let controls):
            // CRITICAL INVARIANT: Suspend idle detection while onBreak to prevent deadlock/false resets.
            let nextRemaining = remaining - dt
            if nextRemaining <= 0 {
                completeBreak(kind: kind)
            } else {
                phase = .onBreak(
                    kind: kind,
                    remainingSeconds: nextRemaining,
                    totalDuration: total,
                    presentation: presentation,
                    controls: controls
                )
            }

        case .awayPaused:
            if idleSeconds >= effectiveLongIdleThresholdSeconds {
                recordNaturalBreakAndWaitForActivity()
            } else if idleSeconds < idleConfig.shortIdleThresholdSeconds {
                // Immediately resume from exact frozen focusElapsedSeconds.
                phase = .focusing
            } else {
                phase = .awayPaused(idleDuration: idleSeconds)
            }

        case .meetingSuspended(let kind):
            if idleSeconds >= effectiveLongIdleThresholdSeconds {
                recordNaturalBreakAndWaitForActivity()
                return
            }
            let decision = BreakArbiter.evaluate(
                snapshot: snapshot,
                state: ArbiterState(
                    snoozeCount: snoozeCount,
                    totalDeferredSeconds: totalDeferredSeconds,
                    typingGraceUsedSeconds: typingGraceUsedSeconds,
                    isInPreBreak: false,
                    secondsUntilBreak: 0
                ),
                config: arbiterConfig
            )
            switch decision {
            case .suspendForMeeting, .cooldownAfterMeeting:
                if !snapshot.isInMeeting {
                    totalDeferredSeconds += dt
                }
            case .deferForFullscreenWhitelist:
                totalDeferredSeconds += dt
            case .extendForTyping:
                totalDeferredSeconds += dt
            case .allowBreak(let presentation, _):
                phase = .preBreak(
                    kind: kind,
                    remainingSeconds: preBreakDurationSeconds,
                    presentation: presentation
                )
            }

        case .preBreak(let kind, let remaining, let currentPresentation):
            if idleSeconds >= effectiveLongIdleThresholdSeconds {
                recordNaturalBreakAndWaitForActivity()
                return
            }
            let decision = BreakArbiter.evaluate(
                snapshot: snapshot,
                state: ArbiterState(
                    snoozeCount: snoozeCount,
                    totalDeferredSeconds: totalDeferredSeconds,
                    typingGraceUsedSeconds: typingGraceUsedSeconds,
                    isInPreBreak: true,
                    secondsUntilBreak: remaining
                ),
                config: arbiterConfig
            )
            switch decision {
            case .suspendForMeeting, .cooldownAfterMeeting:
                phase = .meetingSuspended(kind: kind)

            case .deferForFullscreenWhitelist:
                totalDeferredSeconds += dt
                phase = .focusing

            case .extendForTyping:
                // Hold countdown in typing grace window up to maxTypingGraceSeconds.
                let allowedDelta = min(dt, max(0, arbiterConfig.maxTypingGraceSeconds - typingGraceUsedSeconds))
                typingGraceUsedSeconds += allowedDelta
                totalDeferredSeconds += allowedDelta
                let heldRemaining = max(remaining, min(preBreakDurationSeconds, arbiterConfig.typingGraceWindowSeconds))
                phase = .preBreak(kind: kind, remainingSeconds: heldRemaining, presentation: currentPresentation)

            case .allowBreak(let presentation, let controls):
                let nextRemaining = remaining - dt
                if nextRemaining <= 0 {
                    let duration = preset.duration(for: kind)
                    deactivateBlinkPrompt()
                    phase = .onBreak(
                        kind: kind,
                        remainingSeconds: duration,
                        totalDuration: duration,
                        presentation: presentation,
                        controls: controls
                    )
                } else {
                    phase = .preBreak(kind: kind, remainingSeconds: nextRemaining, presentation: presentation)
                }
            }

        case .focusing:
            // Idle check only during focusing.
            if idleSeconds >= effectiveLongIdleThresholdSeconds {
                recordNaturalBreakAndWaitForActivity()
                return
            }
            if idleSeconds >= idleConfig.shortIdleThresholdSeconds {
                deactivateBlinkPrompt()
                phase = .awayPaused(idleDuration: idleSeconds)
                return
            }

            if stats.currentDay.firstActivityTimestamp == nil {
                stats.currentDay.firstActivityTimestamp = clock.currentDate
            }

            // Advance focus and daily stats.
            focusElapsedSeconds += dt
            stats.currentDay.totalFocusSeconds += dt

            // Advance independent blink micro-prompt rhythm.
            advanceBlinkRhythm(dt: dt)

            // Check if focus round reached target.
            if focusElapsedSeconds >= preset.focusSeconds {
                let kind = nextBreakKind
                let decision = BreakArbiter.evaluate(
                    snapshot: snapshot,
                    state: ArbiterState(
                        snoozeCount: snoozeCount,
                        totalDeferredSeconds: totalDeferredSeconds,
                        typingGraceUsedSeconds: typingGraceUsedSeconds,
                        isInPreBreak: false,
                        secondsUntilBreak: 0
                    ),
                    config: arbiterConfig
                )
                switch decision {
                case .suspendForMeeting:
                    deactivateBlinkPrompt()
                    phase = .meetingSuspended(kind: kind)
                case .cooldownAfterMeeting:
                    totalDeferredSeconds += dt
                    deactivateBlinkPrompt()
                    phase = .meetingSuspended(kind: kind)
                case .deferForFullscreenWhitelist:
                    totalDeferredSeconds += dt
                case .extendForTyping:
                    totalDeferredSeconds += dt
                case .allowBreak(let presentation, _):
                    deactivateBlinkPrompt()
                    phase = .preBreak(
                        kind: kind,
                        remainingSeconds: preBreakDurationSeconds,
                        presentation: presentation
                    )
                }
            }
        }
    }

    /// Handles system screen lock or sleep: records a natural break, resets current round, preserves daily stats.
    public func handleSystemLockOrSleep() {
        switch phase {
        case .focusing, .awayPaused, .preBreak, .meetingSuspended:
            recordNaturalBreakAndWaitForActivity()
        case .onBreak:
            // Ending a break due to lock/sleep counts as a natural break and clears round cleanly.
            recordNaturalBreakAndWaitForActivity()
        case .idleWaitingFirstActivity, .pausedByUser:
            break
        }
    }

    public func handleSystemUnlockOrWake() {
        lastTickMonotonic = clock.monotonicSeconds
    }

    /// Manually start a break immediately ("立即休息").
    public func startBreakNow(kind: BreakKind? = nil) {
        let breakKind = kind ?? nextBreakKind
        let duration = preset.duration(for: breakKind)
        let controls: BreakControls
        switch arbiterConfig.enforcementMode {
        case .skippable:
            controls = .skippable
        case let .enforced(hold):
            controls = .enforced(escapeHoldSeconds: max(1.0, hold))
        }
        deactivateBlinkPrompt()
        phase = .onBreak(
            kind: breakKind,
            remainingSeconds: duration,
            totalDuration: duration,
            presentation: .fullOverlay,
            controls: controls
        )
    }

    /// Restores an interrupted break (e.g., after abnormal termination when KeepAlive restarts the app).
    public func resumeBreak(kind: BreakKind, remainingSeconds: Double, totalSeconds: Double) {
        let clampedTotal = max(1.0, totalSeconds)
        let clampedRemaining = max(1.0, min(remainingSeconds, clampedTotal))
        let effectiveTotal = max(clampedRemaining, clampedTotal)
        let controls: BreakControls
        switch arbiterConfig.enforcementMode {
        case .skippable:
            controls = .skippable
        case let .enforced(hold):
            controls = .enforced(escapeHoldSeconds: max(1.0, hold))
        }
        resetCurrentRoundState()
        lastTickMonotonic = clock.monotonicSeconds
        phase = .onBreak(
            kind: kind,
            remainingSeconds: clampedRemaining,
            totalDuration: effectiveTotal,
            presentation: .fullOverlay,
            controls: controls
        )
    }

    /// Snooze an upcoming or active break by `seconds` (e.g., 60s or 300s).
    /// Returns `false` if blocked by deferral cap or enforced mode during an active break.
    @discardableResult
    public func snoozeBreak(seconds: Double) -> Bool {
        guard seconds > 0 else { return false }
        if case .onBreak(_, _, _, _, let controls) = phase, case .enforced = controls {
            return false
        }
        guard totalDeferredSeconds + seconds <= arbiterConfig.maxTotalDeferredSeconds else {
            return false
        }
        snoozeCount += 1
        totalDeferredSeconds += seconds
        focusElapsedSeconds = max(0, preset.focusSeconds - seconds)
        typingGraceUsedSeconds = 0
        phase = .focusing
        return true
    }

    /// Skip the current break or preBreak. Rejected in `.enforced` mode.
    @discardableResult
    public func skipBreak() -> Bool {
        switch phase {
        case .preBreak:
            if case .enforced = arbiterConfig.enforcementMode {
                return false
            }
            stats.currentDay.skippedBreaks += 1
            resetCurrentRoundState()
            phase = .focusing
            return true

        case .onBreak(_, _, _, _, let controls):
            if case .enforced = controls {
                return false
            }
            stats.currentDay.skippedBreaks += 1
            resetCurrentRoundState()
            phase = .focusing
            return true

        default:
            return false
        }
    }

    /// Emergency escape for enforced breaks (requires holding for >= escapeHoldSeconds, default 5s).
    @discardableResult
    public func emergencyEscapeBreak(heldSeconds: Double) -> Bool {
        guard case .onBreak(_, _, _, _, let controls) = phase else {
            return false
        }
        switch controls {
        case .skippable:
            stats.currentDay.skippedBreaks += 1
            resetCurrentRoundState()
            phase = .focusing
            return true
        case let .enforced(escapeHoldSeconds):
            guard heldSeconds >= escapeHoldSeconds else {
                return false
            }
            stats.currentDay.skippedBreaks += 1
            resetCurrentRoundState()
            phase = .focusing
            return true
        }
    }

    public func pause(durationSeconds: Double? = nil) {
        deactivateBlinkPrompt()
        if let duration = durationSeconds, duration > 0 {
            phase = .pausedByUser(untilMonotonic: clock.monotonicSeconds + duration)
        } else {
            phase = .pausedByUser(untilMonotonic: nil)
        }
    }

    public func resume() {
        if case .pausedByUser = phase {
            lastTickMonotonic = clock.monotonicSeconds
            phase = .focusing
        }
    }

    /// Clears the current round and any break UI while preserving daily statistics.
    public func reset() {
        resetCurrentRoundState()
        lastTickMonotonic = clock.monotonicSeconds
        phase = .idleWaitingFirstActivity
    }

    /// Records a parent-lock blocked exit/escape attempt in today's stats.
    public func recordBlockedExitAttempt() {
        stats.rolloverIfNeeded(for: clock.currentDate, calendar: clock.calendar)
        stats.currentDay.blockedExitAttempts += 1
    }

    public func setPreset(_ newPreset: RhythmPreset) {
        preset = newPreset
        completedRoundsInCycle = 0
        resetCurrentRoundState()
        if case .onBreak = phase {
            phase = .focusing
        } else if case .preBreak = phase {
            phase = .focusing
        }
    }

    // MARK: - Private Helpers

    private func completeBreak(kind: BreakKind) {
        stats.currentDay.completedBreaks += 1
        if kind == .long {
            completedRoundsInCycle = 0
        } else if let longRounds = preset.roundsBeforeLongBreak {
            completedRoundsInCycle = (completedRoundsInCycle + 1) % longRounds
        } else {
            completedRoundsInCycle += 1
        }
        resetCurrentRoundState()
        phase = .focusing
    }

    private func recordNaturalBreakAndWaitForActivity() {
        stats.currentDay.naturalBreaks += 1
        resetCurrentRoundState()
        phase = .idleWaitingFirstActivity
    }

    private func resetCurrentRoundState() {
        focusElapsedSeconds = 0
        snoozeCount = 0
        totalDeferredSeconds = 0
        typingGraceUsedSeconds = 0
        blinkElapsedSeconds = 0
        deactivateBlinkPrompt()
    }

    private func advanceBlinkRhythm(dt: Double) {
        guard blinkConfig.enabled else {
            deactivateBlinkPrompt()
            return
        }
        if isBlinkPromptActive {
            blinkPromptRemainingSeconds -= dt
            if blinkPromptRemainingSeconds <= 0 {
                deactivateBlinkPrompt()
            }
            return
        }
        blinkElapsedSeconds += dt
        if blinkElapsedSeconds >= blinkConfig.intervalSeconds {
            blinkElapsedSeconds = 0
            isBlinkPromptActive = true
            blinkPromptRemainingSeconds = blinkConfig.durationSeconds
            stats.currentDay.blinkPromptsShown += 1
        }
    }

    private func deactivateBlinkPrompt() {
        isBlinkPromptActive = false
        blinkPromptRemainingSeconds = 0
    }
}

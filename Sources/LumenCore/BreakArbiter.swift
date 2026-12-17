import Foundation

public struct SensorSnapshot: Equatable, Codable {
    public var isInMeeting: Bool
    /// Seconds elapsed since the last meeting ended, if known.
    public var secondsSinceMeetingEnded: Double?
    public var isFullscreenApp: Bool
    /// True when the frontmost app matches the user's video/game/presentation exclusion whitelist.
    public var isFrontmostExcluded: Bool
    /// Seconds elapsed since the last keystroke.
    public var secondsSinceLastKeystroke: Double

    public init(
        isInMeeting: Bool = false,
        secondsSinceMeetingEnded: Double? = nil,
        isFullscreenApp: Bool = false,
        isFrontmostExcluded: Bool = false,
        secondsSinceLastKeystroke: Double = .infinity
    ) {
        self.isInMeeting = isInMeeting
        self.secondsSinceMeetingEnded = secondsSinceMeetingEnded
        self.isFullscreenApp = isFullscreenApp
        self.isFrontmostExcluded = isFrontmostExcluded
        self.secondsSinceLastKeystroke = secondsSinceLastKeystroke
    }
}

public enum FullscreenPolicy: Equatable, Codable {
    /// Default: overlay penetrates fullscreen Spaces without switching Spaces.
    case overlayThrough
    /// Downgrade to an unobtrusive corner HUD when an excluded app is fullscreen.
    case cornerHUDForExcluded
    /// Defer the break while an excluded app is fullscreen (subject to deferral cap).
    case deferForExcluded
}

public enum EnforcementMode: Equatable, Codable {
    /// Default gentle mode: user can skip, snooze, or double-Esc.
    case skippable
    /// Enforced mode: hides skip button, only allows emergency escape after holding for `escapeHoldSeconds` (default 5s).
    case enforced(escapeHoldSeconds: Double)

    public static let defaultEnforced = EnforcementMode.enforced(escapeHoldSeconds: 5.0)
}

public enum BreakPresentation: Equatable, Codable {
    case fullOverlay
    case cornerHUD
    case urgentFullOverlay
}

public enum BreakControls: Equatable, Codable {
    case skippable
    case enforced(escapeHoldSeconds: Double)
}

public struct ArbiterConfig: Equatable, Codable {
    public var meetingCooldownSeconds: Double
    public var typingGraceWindowSeconds: Double
    public var maxTypingGraceSeconds: Double
    public var fullscreenPolicy: FullscreenPolicy
    public var maxTotalDeferredSeconds: Double
    public var enforcementMode: EnforcementMode

    public init(
        meetingCooldownSeconds: Double = 60.0,
        typingGraceWindowSeconds: Double = 5.0,
        maxTypingGraceSeconds: Double = 30.0,
        fullscreenPolicy: FullscreenPolicy = .overlayThrough,
        maxTotalDeferredSeconds: Double = 900.0, // 15 minutes
        enforcementMode: EnforcementMode = .skippable
    ) {
        self.meetingCooldownSeconds = meetingCooldownSeconds
        self.typingGraceWindowSeconds = typingGraceWindowSeconds
        self.maxTypingGraceSeconds = maxTypingGraceSeconds
        self.fullscreenPolicy = fullscreenPolicy
        self.maxTotalDeferredSeconds = maxTotalDeferredSeconds
        self.enforcementMode = enforcementMode
    }
}

public struct ArbiterState: Equatable, Codable {
    public var snoozeCount: Int
    public var totalDeferredSeconds: Double
    public var typingGraceUsedSeconds: Double
    public var isInPreBreak: Bool
    public var secondsUntilBreak: Double

    public init(
        snoozeCount: Int = 0,
        totalDeferredSeconds: Double = 0,
        typingGraceUsedSeconds: Double = 0,
        isInPreBreak: Bool = false,
        secondsUntilBreak: Double = 0
    ) {
        self.snoozeCount = snoozeCount
        self.totalDeferredSeconds = totalDeferredSeconds
        self.typingGraceUsedSeconds = typingGraceUsedSeconds
        self.isInPreBreak = isInPreBreak
        self.secondsUntilBreak = secondsUntilBreak
    }
}

public enum BreakArbitrationDecision: Equatable {
    case allowBreak(presentation: BreakPresentation, controls: BreakControls)
    case suspendForMeeting
    case cooldownAfterMeeting(remainingSeconds: Double)
    case extendForTyping(graceRemainingSeconds: Double)
    case deferForFullscreenWhitelist
}

/// Pure-function arbiter evaluating whether a break should start, defer, extend, or downgrade.
public enum BreakArbiter {
    public static func evaluate(
        snapshot: SensorSnapshot,
        state: ArbiterState,
        config: ArbiterConfig
    ) -> BreakArbitrationDecision {
        // 1. Active meeting (camera/mic hardware in use) always suspends breaks.
        if snapshot.isInMeeting {
            return .suspendForMeeting
        }

        // 2. Post-meeting cooldown (default 60s).
        if let sinceEnd = snapshot.secondsSinceMeetingEnded,
           sinceEnd >= 0,
           sinceEnd < config.meetingCooldownSeconds {
            return .cooldownAfterMeeting(remainingSeconds: config.meetingCooldownSeconds - sinceEnd)
        }

        let controls: BreakControls
        switch config.enforcementMode {
        case .skippable:
            controls = .skippable
        case let .enforced(escapeHoldSeconds):
            controls = .enforced(escapeHoldSeconds: max(1.0, escapeHoldSeconds))
        }

        // 3. Consecutive deferral cap (default 15m): force urgent break unless in meeting.
        if state.totalDeferredSeconds >= config.maxTotalDeferredSeconds {
            return .allowBreak(presentation: .urgentFullOverlay, controls: controls)
        }

        // 4. Typing-flow grace during the final 5s of preBreak, up to 30s max.
        if state.isInPreBreak,
           state.secondsUntilBreak <= config.typingGraceWindowSeconds,
           snapshot.secondsSinceLastKeystroke <= config.typingGraceWindowSeconds,
           state.typingGraceUsedSeconds < config.maxTypingGraceSeconds {
            let remaining = max(0.0, config.maxTypingGraceSeconds - state.typingGraceUsedSeconds)
            return .extendForTyping(graceRemainingSeconds: remaining)
        }

        // 5. Fullscreen & whitelist app handling.
        if snapshot.isFullscreenApp && snapshot.isFrontmostExcluded {
            switch config.fullscreenPolicy {
            case .overlayThrough:
                return .allowBreak(presentation: .fullOverlay, controls: controls)
            case .cornerHUDForExcluded:
                return .allowBreak(presentation: .cornerHUD, controls: controls)
            case .deferForExcluded:
                return .deferForFullscreenWhitelist
            }
        }

        // 6. Standard break allowance.
        return .allowBreak(presentation: .fullOverlay, controls: controls)
    }
}

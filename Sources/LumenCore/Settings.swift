import Foundation

public enum StatusBarDisplayMode: String, Codable, CaseIterable {
    case ringAndCountdown
    case ringOnly
    case iconOnly
}

public struct WakeUpAnchorSchedule: Codable, Equatable {
    public var wakeUpMinute: Int
    public var awakeHours: Double
    public var transitionHours: Double
    public var dayKelvin: Int
    public var dayBrightness: Double
    public var nightKelvin: Int
    public var nightBrightness: Double

    public init(
        wakeUpMinute: Int = 7 * 60,
        awakeHours: Double = 16.0,
        transitionHours: Double = 2.0,
        dayKelvin: Int = 6500,
        dayBrightness: Double = 1.0,
        nightKelvin: Int = 2700,
        nightBrightness: Double = 0.80
    ) {
        self.wakeUpMinute = wakeUpMinute
        self.awakeHours = awakeHours
        self.transitionHours = transitionHours
        self.dayKelvin = dayKelvin
        self.dayBrightness = dayBrightness
        self.nightKelvin = nightKelvin
        self.nightBrightness = nightBrightness
    }

    public var mode: EyeShieldMode {
        .wakeUpAnchor(
            wakeUpMinute: wakeUpMinute,
            awakeHours: awakeHours,
            transitionHours: transitionHours,
            dayKelvin: dayKelvin,
            dayBrightness: dayBrightness,
            nightKelvin: nightKelvin,
            nightBrightness: nightBrightness
        )
    }
}

public struct TimedSchedule: Codable, Equatable {
    public var dayKelvin: Int
    public var dayBrightness: Double
    public var nightKelvin: Int
    public var nightBrightness: Double
    public var nightStartMinute: Int
    public var nightEndMinute: Int
    public var transitionMinutes: Int

    public init(
        dayKelvin: Int = 6500,
        dayBrightness: Double = 1.0,
        nightKelvin: Int = 2700,
        nightBrightness: Double = 0.80,
        nightStartMinute: Int = 22 * 60,
        nightEndMinute: Int = 7 * 60,
        transitionMinutes: Int = 120
    ) {
        self.dayKelvin = dayKelvin
        self.dayBrightness = dayBrightness
        self.nightKelvin = nightKelvin
        self.nightBrightness = nightBrightness
        self.nightStartMinute = nightStartMinute
        self.nightEndMinute = nightEndMinute
        self.transitionMinutes = transitionMinutes
    }

    public var mode: EyeShieldMode {
        .scheduled(
            dayKelvin: dayKelvin,
            dayBrightness: dayBrightness,
            nightKelvin: nightKelvin,
            nightBrightness: nightBrightness,
            nightStartMinute: nightStartMinute,
            nightEndMinute: nightEndMinute,
            transitionMinutes: transitionMinutes
        )
    }
}

public struct LumenSettings: Codable, Equatable {
    public static let defaultColorBundleIDs: Set<String> = [
        "com.adobe.Photoshop", "com.adobe.LightroomClassicCC", "com.adobe.LightroomCC",
        "com.apple.FinalCut", "com.blackmagic-design.DaVinciResolve",
        "com.blackmagic-design.DaVinciResolveAppStore"
    ]

    public var eyeShieldConfig: EyeShieldConfig
    public var preset: RhythmPreset
    public var blinkConfig: BlinkConfig
    public var idleConfig: IdleConfig
    public var arbiterConfig: ArbiterConfig
    public var excludedColorBundleIDs: Set<String>
    public var excludedFullscreenBundleIDs: Set<String>
    public var globalResetHotkeyEnabled: Bool
    public var statusBarMode: StatusBarDisplayMode
    public var yieldToNightShift: Bool
    public var preBreakDurationSeconds: Double
    public var launchAtLogin: Bool
    public var wakeUpAnchorSchedule: WakeUpAnchorSchedule {
        didSet {
            if case .wakeUpAnchor = eyeShieldConfig.mode {
                eyeShieldConfig.mode = wakeUpAnchorSchedule.mode
            }
        }
    }
    public var timedSchedule: TimedSchedule {
        didSet {
            if case .scheduled = eyeShieldConfig.mode {
                eyeShieldConfig.mode = timedSchedule.mode
            }
        }
    }

    public init(
        eyeShieldConfig: EyeShieldConfig = EyeShieldConfig(),
        preset: RhythmPreset = .twentyTwentyTwenty,
        blinkConfig: BlinkConfig = BlinkConfig(),
        idleConfig: IdleConfig = IdleConfig(),
        arbiterConfig: ArbiterConfig = ArbiterConfig(),
        excludedColorBundleIDs: Set<String> = [],
        excludedFullscreenBundleIDs: Set<String> = [],
        globalResetHotkeyEnabled: Bool = true,
        statusBarMode: StatusBarDisplayMode = .ringAndCountdown,
        yieldToNightShift: Bool = false,
        preBreakDurationSeconds: Double = 10.0,
        launchAtLogin: Bool = false,
        wakeUpAnchorSchedule: WakeUpAnchorSchedule = WakeUpAnchorSchedule(),
        timedSchedule: TimedSchedule = TimedSchedule()
    ) {
        self.eyeShieldConfig = eyeShieldConfig
        self.preset = preset
        self.blinkConfig = blinkConfig
        self.idleConfig = idleConfig
        self.arbiterConfig = arbiterConfig
        self.excludedColorBundleIDs = excludedColorBundleIDs
        self.excludedFullscreenBundleIDs = excludedFullscreenBundleIDs
        self.globalResetHotkeyEnabled = globalResetHotkeyEnabled
        self.statusBarMode = statusBarMode
        self.yieldToNightShift = yieldToNightShift
        self.preBreakDurationSeconds = preBreakDurationSeconds
        self.launchAtLogin = launchAtLogin
        self.wakeUpAnchorSchedule = wakeUpAnchorSchedule
        self.timedSchedule = timedSchedule
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = LumenSettings()
        eyeShieldConfig = try values.decodeIfPresent(EyeShieldConfig.self, forKey: .eyeShieldConfig) ?? defaults.eyeShieldConfig
        preset = try values.decodeIfPresent(RhythmPreset.self, forKey: .preset) ?? defaults.preset
        blinkConfig = try values.decodeIfPresent(BlinkConfig.self, forKey: .blinkConfig) ?? defaults.blinkConfig
        idleConfig = try values.decodeIfPresent(IdleConfig.self, forKey: .idleConfig) ?? defaults.idleConfig
        arbiterConfig = try values.decodeIfPresent(ArbiterConfig.self, forKey: .arbiterConfig) ?? defaults.arbiterConfig
        excludedColorBundleIDs = try values.decodeIfPresent(Set<String>.self, forKey: .excludedColorBundleIDs) ?? defaults.excludedColorBundleIDs
        excludedFullscreenBundleIDs = try values.decodeIfPresent(Set<String>.self, forKey: .excludedFullscreenBundleIDs) ?? defaults.excludedFullscreenBundleIDs
        globalResetHotkeyEnabled = try values.decodeIfPresent(Bool.self, forKey: .globalResetHotkeyEnabled) ?? defaults.globalResetHotkeyEnabled
        statusBarMode = try values.decodeIfPresent(StatusBarDisplayMode.self, forKey: .statusBarMode) ?? defaults.statusBarMode
        yieldToNightShift = try values.decodeIfPresent(Bool.self, forKey: .yieldToNightShift) ?? defaults.yieldToNightShift
        preBreakDurationSeconds = try values.decodeIfPresent(Double.self, forKey: .preBreakDurationSeconds) ?? defaults.preBreakDurationSeconds
        launchAtLogin = try values.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? defaults.launchAtLogin

        var anchorDefault = defaults.wakeUpAnchorSchedule
        var timedDefault = defaults.timedSchedule
        switch eyeShieldConfig.mode {
        case let .wakeUpAnchor(wakeUpMinute, awakeHours, transitionHours, dayKelvin, dayBrightness, nightKelvin, nightBrightness):
            if !values.contains(.wakeUpAnchorSchedule) {
                anchorDefault = WakeUpAnchorSchedule(
                    wakeUpMinute: wakeUpMinute,
                    awakeHours: awakeHours,
                    transitionHours: transitionHours,
                    dayKelvin: dayKelvin,
                    dayBrightness: dayBrightness,
                    nightKelvin: nightKelvin,
                    nightBrightness: nightBrightness
                )
            }
        case let .scheduled(dayKelvin, dayBrightness, nightKelvin, nightBrightness, nightStartMinute, nightEndMinute, transitionMinutes):
            if !values.contains(.timedSchedule) {
                timedDefault = TimedSchedule(
                    dayKelvin: dayKelvin,
                    dayBrightness: dayBrightness,
                    nightKelvin: nightKelvin,
                    nightBrightness: nightBrightness,
                    nightStartMinute: nightStartMinute,
                    nightEndMinute: nightEndMinute,
                    transitionMinutes: transitionMinutes
                )
            }
        case .manual:
            break
        }
        wakeUpAnchorSchedule = try values.decodeIfPresent(WakeUpAnchorSchedule.self, forKey: .wakeUpAnchorSchedule) ?? anchorDefault
        timedSchedule = try values.decodeIfPresent(TimedSchedule.self, forKey: .timedSchedule) ?? timedDefault
    }

    public mutating func applyEyeShieldScheduleKind(_ index: Int, fallbackManual: (kelvin: Int, brightness: Double)) {
        switch index {
        case 0:
            eyeShieldConfig.mode = wakeUpAnchorSchedule.mode
        case 1:
            eyeShieldConfig.mode = timedSchedule.mode
        default:
            eyeShieldConfig.mode = .manual(kelvin: fallbackManual.kelvin, brightness: fallbackManual.brightness)
        }
    }
}

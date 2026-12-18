import Foundation

public enum StatusBarDisplayMode: String, Codable, CaseIterable {
    case ringAndCountdown
    case ringOnly
    case iconOnly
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
        yieldToNightShift: Bool = false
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
    }
}

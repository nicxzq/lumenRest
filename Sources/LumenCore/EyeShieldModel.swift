import Foundation

public enum EyeShieldConstants {
    public static let minKelvin: Int = 1900
    public static let maxKelvin: Int = 6500
    public static let minBrightness: Double = 0.35
    public static let maxBrightness: Double = 1.00
}

public struct EyeShieldOutput: Equatable, Codable {
    public let kelvin: Int
    public let brightness: Double
    public let active: Bool
    public let suppressedReason: String?

    public init(kelvin: Int, brightness: Double, active: Bool, suppressedReason: String?) {
        self.kelvin = kelvin
        self.brightness = brightness
        self.active = active
        self.suppressedReason = suppressedReason
    }
}

public enum EyeShieldMode: Equatable, Codable {
    case manual(kelvin: Int, brightness: Double)
    case scheduled(
        dayKelvin: Int,
        dayBrightness: Double,
        nightKelvin: Int,
        nightBrightness: Double,
        nightStartMinute: Int,
        nightEndMinute: Int,
        transitionMinutes: Int
    )
    case wakeUpAnchor(
        wakeUpMinute: Int,
        awakeHours: Double,
        transitionHours: Double,
        dayKelvin: Int,
        dayBrightness: Double,
        nightKelvin: Int,
        nightBrightness: Double
    )
}

public struct EyeShieldConfig: Equatable, Codable {
    public var isEnabled: Bool
    public var mode: EyeShieldMode
    /// Dark-room dual-low coupling: when color temperature drops below threshold,
    /// software brightness is proportionally lowered (never below 0.35 floor).
    public var darkRoomCouplingEnabled: Bool
    public var darkRoomCouplingThresholdKelvin: Int
    public var darkRoomMaxBrightnessReduction: Double

    public init(
        isEnabled: Bool = true,
        mode: EyeShieldMode = .wakeUpAnchor(
            wakeUpMinute: 7 * 60,
            awakeHours: 16.0,
            transitionHours: 2.0,
            dayKelvin: 6500,
            dayBrightness: 1.0,
            nightKelvin: 2700,
            nightBrightness: 0.80
        ),
        darkRoomCouplingEnabled: Bool = true,
        darkRoomCouplingThresholdKelvin: Int = 4500,
        darkRoomMaxBrightnessReduction: Double = 0.45
    ) {
        self.isEnabled = isEnabled
        self.mode = mode
        self.darkRoomCouplingEnabled = darkRoomCouplingEnabled
        self.darkRoomCouplingThresholdKelvin = darkRoomCouplingThresholdKelvin
        self.darkRoomMaxBrightnessReduction = darkRoomMaxBrightnessReduction
    }
}

/// Pure EyeShield color temperature & software brightness model (zero AppKit dependency).
public struct EyeShieldModel {
    public var config: EyeShieldConfig

    public init(config: EyeShieldConfig = EyeShieldConfig()) {
        self.config = config
    }

    public func evaluate(
        at date: Date,
        calendar: Calendar,
        suppressedReason: String? = nil
    ) -> EyeShieldOutput {
        guard config.isEnabled else {
            return EyeShieldOutput(
                kelvin: EyeShieldConstants.maxKelvin,
                brightness: EyeShieldConstants.maxBrightness,
                active: false,
                suppressedReason: nil
            )
        }

        if let reason = suppressedReason {
            return EyeShieldOutput(
                kelvin: EyeShieldConstants.maxKelvin,
                brightness: EyeShieldConstants.maxBrightness,
                active: false,
                suppressedReason: reason
            )
        }

        let comps = calendar.dateComponents([.hour, .minute, .second], from: date)
        let minuteOfDay = Double(comps.hour ?? 0) * 60.0
            + Double(comps.minute ?? 0)
            + Double(comps.second ?? 0) / 60.0

        let rawKelvin: Double
        let rawBrightness: Double

        switch config.mode {
        case let .manual(kelvin, brightness):
            rawKelvin = Double(kelvin)
            rawBrightness = brightness

        case let .scheduled(dayK, dayB, nightK, nightB, nightStart, nightEnd, transitionMinutes):
            let warmth = Self.scheduledWarmthFactor(
                minuteOfDay: minuteOfDay,
                nightStartMinute: nightStart,
                nightEndMinute: nightEnd,
                transitionMinutes: transitionMinutes
            )
            rawKelvin = Self.lerp(Double(dayK), Double(nightK), warmth)
            rawBrightness = Self.lerp(dayB, nightB, warmth)

        case let .wakeUpAnchor(wakeUpMinute, awakeHours, transitionHours, dayK, dayB, nightK, nightB):
            let warmth = Self.wakeUpAnchorWarmthFactor(
                minuteOfDay: minuteOfDay,
                wakeUpMinute: wakeUpMinute,
                awakeHours: awakeHours,
                transitionHours: transitionHours
            )
            rawKelvin = Self.lerp(Double(dayK), Double(nightK), warmth)
            rawBrightness = Self.lerp(dayB, nightB, warmth)
        }

        let clampedKelvin = Self.clampKelvin(Int(rawKelvin.rounded()))
        let baseBrightness = Self.clampBrightness(rawBrightness)
        let finalBrightness = applyDarkRoomCoupling(kelvin: clampedKelvin, baseBrightness: baseBrightness)

        return EyeShieldOutput(
            kelvin: clampedKelvin,
            brightness: finalBrightness,
            active: true,
            suppressedReason: nil
        )
    }

    private func applyDarkRoomCoupling(kelvin: Int, baseBrightness: Double) -> Double {
        guard config.darkRoomCouplingEnabled else {
            return Self.clampBrightness(baseBrightness)
        }
        let threshold = Self.clampKelvin(config.darkRoomCouplingThresholdKelvin)
        guard kelvin < threshold else {
            return Self.clampBrightness(baseBrightness)
        }
        let span = Double(max(1, threshold - EyeShieldConstants.minKelvin))
        let warmthRatio = min(1.0, max(0.0, Double(threshold - kelvin) / span))
        let maxReduction = min(0.65, max(0.0, config.darkRoomMaxBrightnessReduction))
        let coupledCap = 1.0 - warmthRatio * maxReduction
        return Self.clampBrightness(min(baseBrightness, coupledCap))
    }

    public static func clampKelvin(_ kelvin: Int) -> Int {
        min(EyeShieldConstants.maxKelvin, max(EyeShieldConstants.minKelvin, kelvin))
    }

    public static func clampBrightness(_ brightness: Double) -> Double {
        min(EyeShieldConstants.maxBrightness, max(EyeShieldConstants.minBrightness, brightness))
    }

    public static func scheduledWarmthFactor(
        minuteOfDay: Double,
        nightStartMinute: Int,
        nightEndMinute: Int,
        transitionMinutes: Int
    ) -> Double {
        let start = normalizeMinute(Double(nightStartMinute))
        let end = normalizeMinute(Double(nightEndMinute))
        let current = normalizeMinute(minuteOfDay)

        let nightLength = normalizeMinute(end - start)
        if nightLength == 0 {
            return 0.0
        }

        let elapsed = normalizeMinute(current - start)
        guard elapsed < nightLength else {
            return 0.0
        }

        let trans = min(max(0.0, Double(transitionMinutes)), nightLength / 2.0)
        if trans <= 0 {
            return 1.0
        }

        if elapsed < trans {
            return smoothstep(elapsed / trans)
        }
        let remaining = nightLength - elapsed
        if remaining < trans {
            return smoothstep(remaining / trans)
        }
        return 1.0
    }

    public static func wakeUpAnchorWarmthFactor(
        minuteOfDay: Double,
        wakeUpMinute: Int,
        awakeHours: Double,
        transitionHours: Double
    ) -> Double {
        let wake = normalizeMinute(Double(wakeUpMinute))
        let current = normalizeMinute(minuteOfDay)
        let elapsedSinceWake = normalizeMinute(current - wake)

        let awakeMinutes = min(23.0 * 60.0, max(60.0, awakeHours * 60.0))
        let transMinutes = min(awakeMinutes, max(0.0, transitionHours * 60.0))
        let rampStart = awakeMinutes - transMinutes

        if elapsedSinceWake < rampStart {
            return 0.0
        }
        if elapsedSinceWake < awakeMinutes {
            if transMinutes <= 0 {
                return 1.0
            }
            let t = (elapsedSinceWake - rampStart) / transMinutes
            return smoothstep(t)
        }
        return 1.0
    }

    /// Blackbody approximation converting Kelvin (1900K–6500K) to normalized RGB multipliers.
    public static func kelvinToRGB(kelvin: Int) -> (r: Double, g: Double, b: Double) {
        let clamped = Double(clampKelvin(kelvin))
        if clamped >= 6500.0 {
            return (1.0, 1.0, 1.0)
        }
        let temp = clamped / 100.0
        let r: Double = 1.0
        let g = min(1.0, max(0.0, (99.4708025861 * log(temp) - 161.1195681661) / 255.0))
        let b: Double
        if temp <= 19.0 {
            b = 0.0
        } else {
            b = min(1.0, max(0.0, (138.5177312231 * log(temp - 10.0) - 305.0447927307) / 255.0))
        }
        return (r, g, b)
    }

    private static func normalizeMinute(_ value: Double) -> Double {
        let mod = value.truncatingRemainder(dividingBy: 1440.0)
        return mod < 0 ? mod + 1440.0 : mod
    }

    private static func smoothstep(_ x: Double) -> Double {
        let t = min(1.0, max(0.0, x))
        return t * t * (3.0 - 2.0 * t)
    }

    private static func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double {
        a + (b - a) * t
    }
}

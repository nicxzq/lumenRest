import CoreGraphics
import Foundation
import LumenCore

public struct DisplayCalibrationOffset: Codable, Equatable {
    public var kelvinDelta: Int
    public var brightnessScale: Double

    public init(kelvinDelta: Int = 0, brightnessScale: Double = 1) {
        self.kelvinDelta = kelvinDelta
        self.brightnessScale = brightnessScale
    }

    public func adjusted(kelvin: Int, brightness: Double) -> (kelvin: Int, brightness: Double) {
        let adjustedKelvin = Double(kelvin) + Double(kelvinDelta)
        let scale = brightnessScale.isFinite ? brightnessScale : 1
        let safeBrightness = brightness.isFinite ? brightness : 1
        return (
            Int(min(Double(EyeShieldConstants.maxKelvin), max(Double(EyeShieldConstants.minKelvin), adjustedKelvin))),
            EyeShieldModel.clampBrightness(safeBrightness * scale)
        )
    }
}

public struct GammaLUT: Equatable {
    public static let sampleCount = 256
    public let red: [CGGammaValue]
    public let green: [CGGammaValue]
    public let blue: [CGGammaValue]

    public static func make(
        kelvin: Int,
        brightness: Double,
        calibration: DisplayCalibrationOffset = DisplayCalibrationOffset()
    ) -> GammaLUT {
        let target = calibration.adjusted(kelvin: kelvin, brightness: brightness)
        return identityRamp.scaled(kelvin: target.kelvin, brightness: target.brightness, strength: 1)
    }

    private static let identityRamp = {
        let ramp = (0..<sampleCount).map { CGGammaValue($0) / CGGammaValue(sampleCount - 1) }
        return GammaLUT(red: ramp, green: ramp, blue: ramp)
    }()

    func scaled(kelvin: Int, brightness: Double, strength: Double) -> GammaLUT {
        let rgb = EyeShieldModel.kelvinToRGB(kelvin: kelvin)
        func scale(_ channel: [CGGammaValue], by multiplier: Double) -> [CGGammaValue] {
            let factor = CGGammaValue(1 + (brightness * multiplier - 1) * strength)
            return channel.map { $0 * factor }
        }
        return GammaLUT(red: scale(red, by: rgb.r), green: scale(green, by: rgb.g), blue: scale(blue, by: rgb.b))
    }

    func resampled(to count: Int) -> GammaLUT {
        func resample(_ channel: [CGGammaValue]) -> [CGGammaValue] {
            (0..<count).map { index in
                let position = Double(index) * Double(channel.count - 1) / Double(count - 1)
                let lower = Int(position)
                let upper = min(lower + 1, channel.count - 1)
                return channel[lower] + (channel[upper] - channel[lower]) * CGGammaValue(position - Double(lower))
            }
        }
        return GammaLUT(red: resample(red), green: resample(green), blue: resample(blue))
    }

    func matchesReadback(_ table: GammaLUT) -> Bool {
        let expected = resampled(to: table.red.count)
        // Accommodate LUT interpolation and quantization by display drivers.
        let pairs = [(expected.red, table.red), (expected.green, table.green), (expected.blue, table.blue)]
        return pairs.allSatisfy { pair in
            zip(pair.0, pair.1).allSatisfy { abs($0 - $1) <= 0.015 }
        }
    }
}

final class GammaLUTEngine {
    private var baselines: [CGDirectDisplayID: GammaLUT] = [:]
    private var modifiedDisplays: Set<CGDirectDisplayID> = []

    /// Returns nil on transient enumeration failure so existing overlays are kept.
    func onlineDisplays() -> [CGDirectDisplayID]? {
        for _ in 0..<3 {
            var count: UInt32 = 0
            guard CGGetOnlineDisplayList(0, nil, &count) == .success else { return nil }
            if count == 0 { return [] }
            // Request an extra slot to detect a topology change between calls.
            var displays = [CGDirectDisplayID](repeating: 0, count: Int(count) + 1)
            var actual: UInt32 = 0
            guard CGGetOnlineDisplayList(count + 1, &displays, &actual) == .success else { return nil }
            if actual <= count { return Array(displays.prefix(Int(actual))) }
        }
        return nil
    }

    func retainDisplays(_ ids: Set<CGDirectDisplayID>) {
        baselines = baselines.filter { ids.contains($0.key) }
        modifiedDisplays.formIntersection(ids)
    }

    func apply(to id: CGDirectDisplayID, kelvin: Int, brightness: Double, strength: Double) -> Bool {
        if baselines[id] == nil { baselines[id] = read(id) }
        // A readable baseline is required for a verifiable, reversible write.
        guard let baseline = baselines[id] else { return false }
        let table = baseline.resampled(to: GammaLUT.sampleCount)
            .scaled(kelvin: kelvin, brightness: brightness, strength: strength)
        if write(table, to: id) == .success {
            modifiedDisplays.insert(id)
            if let readback = read(id), table.matchesReadback(readback) { return true }
        }
        restoreDisplay(id)
        return false
    }

    func restoreDisplay(_ id: CGDirectDisplayID) {
        guard modifiedDisplays.contains(id), let baseline = baselines[id] else { return }
        if write(baseline, to: id) == .success,
           let readback = read(id), baseline.matchesReadback(readback) {
            modifiedDisplays.remove(id)
            baselines[id] = nil
        }
    }

    func restore(forceSystemReset: Bool = false) {
        if forceSystemReset || !modifiedDisplays.isEmpty { CGDisplayRestoreColorSyncSettings() }
        baselines.removeAll()
        modifiedDisplays.removeAll()
    }

    private func write(_ table: GammaLUT, to id: CGDirectDisplayID) -> CGError {
        CGSetDisplayTransferByTable(id, UInt32(table.red.count), table.red, table.green, table.blue)
    }

    private func read(_ id: CGDirectDisplayID) -> GammaLUT? {
        let capacity = CGDisplayGammaTableCapacity(id)
        guard capacity >= 2 else { return nil }
        var red = [CGGammaValue](repeating: 0, count: Int(capacity))
        var green = red
        var blue = red
        var count: UInt32 = 0
        guard CGGetDisplayTransferByTable(id, capacity, &red, &green, &blue, &count) == .success,
              count >= 2, count <= capacity else { return nil }
        return GammaLUT(red: Array(red.prefix(Int(count))),
                        green: Array(green.prefix(Int(count))),
                        blue: Array(blue.prefix(Int(count))))
    }
}

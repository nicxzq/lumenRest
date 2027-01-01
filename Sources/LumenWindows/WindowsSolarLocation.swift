import Dispatch
import Foundation
import LumenCore
import LumenWindowsLocation

/// Coordinates and the active source are consumed on the Win32 message-loop thread.
final class WindowsSolarLocation {
    enum Source {
        case manual(SolarCoordinates), windows, ip, waiting, proxy, ipMismatch, fixed, disabled

        func label(in language: ResolvedLanguage) -> String {
            func tr(_ en: String, _ zh: String) -> String { language == .zhHans ? zh : en }
            switch self {
            case .manual(let coords):
                return tr("Manual · ", "手动 · ") + (coords.label ?? coords.formattedCoordinates)
            case .windows: return tr("Windows location", "Windows 定位")
            case .ip: return tr("Approximate IP location", "IP 粗略定位")
            case .waiting: return tr("Locating · using fixed times", "正在定位 · 使用固定时间")
            case .proxy: return tr("Proxy configured or unknown · fixed times", "检测到代理或无法核验 · 使用固定时间")
            case .ipMismatch: return tr("IP location conflicts with time zone · fixed times", "IP 位置与时区不符 · 使用固定时间")
            case .fixed: return tr("Using fixed times", "使用固定时间")
            case .disabled: return tr("Solar schedule inactive", "日出日落计划未启用")
            }
        }
    }

    private enum IPResult {
        case coordinates(SolarCoordinates), proxy, unavailable
    }

    private final class Lookup {
        private let lock = NSLock()
        private var result: IPResult?
        private var cancelled = false

        func cancel() {
            lock.lock()
            cancelled = true
            lock.unlock()
        }

        func read() -> IPResult? {
            lock.lock()
            defer { lock.unlock() }
            return result
        }

        func run() {
            lock.lock()
            let allowed = !cancelled
            lock.unlock()
            guard allowed else { return }
            var bytes = [UInt8](repeating: 0, count: 8192)
            let count = bytes.withUnsafeMutableBufferPointer {
                lumen_windows_ip_location($0.baseAddress, UInt32($0.count))
            }
            let value: IPResult
            if count == -1 {
                value = .proxy
            } else if count > 0,
                      let json = try? JSONSerialization.jsonObject(with: Data(bytes.prefix(Int(count)))),
                      let location = json as? [String: Any],
                      let lat = location["latitude"] as? String,
                      let lon = location["longitude"] as? String,
                      let pair = SolarSchedule.parseCoordinates("\(lat), \(lon)") {
                value = .coordinates(SolarCoordinates(latitude: pair.latitude, longitude: pair.longitude))
            } else {
                value = .unavailable
            }
            lock.lock()
            if !cancelled { result = value }
            lock.unlock()
        }
    }

    private let worker = DispatchQueue(label: "LumenRest.IPLocation", qos: .utility)
    private var location: OpaquePointer?
    private var enabled = false
    private var manual: SolarCoordinates?
    private var allowIP = false
    private var nextLookup = Double.infinity
    private var lookup: Lookup?

    deinit { configure(enabled: false, manual: nil, allowIP: false, now: 0) }

    func configure(enabled: Bool, manual: SolarCoordinates?, allowIP: Bool, now: Double) {
        let validManual = manual.flatMap { $0.isValid ? $0 : nil }
        guard self.enabled != enabled || self.manual != validManual || self.allowIP != allowIP else { return }
        let wasAutomatic = self.enabled && self.manual == nil
        let automatic = enabled && validManual == nil
        self.enabled = enabled
        self.manual = validManual
        self.allowIP = allowIP
        lookup?.cancel()
        lookup = nil
        nextLookup = now + 15
        if automatic && !wasAutomatic {
            location = lumen_windows_location_start()
        } else if !automatic, let location = location {
            lumen_windows_location_stop(location)
            self.location = nil
        }
    }

    func resolve(at date: Date, calendar: Calendar, now: Double, active: Bool)
        -> (times: (sunrise: Int, sunset: Int)?, source: Source) {
        guard enabled else { return (nil, .disabled) }
        func times(_ coords: SolarCoordinates) -> (sunrise: Int, sunset: Int)? {
            SolarSchedule.times(at: date, calendar: calendar, latitude: coords.latitude, longitude: coords.longitude)
        }
        if let manual = manual {
            let sample = times(manual)
            return (sample, sample == nil ? .fixed : .manual(manual))
        }
        var latitude = 0.0
        var longitude = 0.0
        if let location = location, lumen_windows_location_read(location, &latitude, &longitude) {
            lookup?.cancel()
            lookup = nil
            nextLookup = now + 15
            let sample = times(SolarCoordinates(latitude: latitude, longitude: longitude))
            return (sample, sample == nil ? .fixed : .windows)
        }
        guard allowIP else { return (nil, .fixed) }
        if active, now >= nextLookup, lookup == nil || lookup?.read() != nil {
            let request = Lookup()
            lookup = request
            nextLookup = now + 1800
            worker.async { request.run() }
        }
        switch lookup?.read() {
        case .coordinates(let coords):
            guard SolarSchedule.isTimezoneConsistent(longitude: coords.longitude, calendar: calendar, at: date)
            else { return (nil, .ipMismatch) }
            let sample = times(coords)
            return (sample, sample == nil ? .fixed : .ip)
        case .proxy: return (nil, .proxy)
        case .unavailable: return (nil, .fixed)
        case nil: return (nil, .waiting)
        }
    }
}

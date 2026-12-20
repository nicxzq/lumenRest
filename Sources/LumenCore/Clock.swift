import Foundation
#if os(Windows)
import WinSDK
#else
import Darwin
#endif

/// Clock abstraction for deterministic, monotonic time progression in LumenCore.
public protocol LumenClock: AnyObject {
    /// Monotonic time in seconds (immune to wall-clock adjustments).
    var monotonicSeconds: Double { get }
    /// Current wall-clock date (for circadian/schedule curves and calendar day rollover).
    var currentDate: Date { get }
    /// Calendar used for local day-of-year and minute-of-day calculations.
    var calendar: Calendar { get }
}

/// Production clock backed by the platform's monotonic boot clock and `Date()`.
public final class SystemLumenClock: LumenClock {
    #if !os(Windows)
    private let timebaseNumer: UInt64
    private let timebaseDenom: UInt64
    #endif
    public let calendar: Calendar

    public init(calendar: Calendar = .autoupdatingCurrent) {
        #if !os(Windows)
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        self.timebaseNumer = UInt64(info.numer)
        self.timebaseDenom = UInt64(max(1, info.denom))
        #endif
        self.calendar = calendar
    }

    public var monotonicSeconds: Double {
        #if os(Windows)
        return Double(GetTickCount64()) / 1_000
        #else
        let ticks = mach_continuous_time()
        let nanos = (Double(ticks) * Double(timebaseNumer)) / Double(timebaseDenom)
        return nanos / 1_000_000_000.0
        #endif
    }

    public var currentDate: Date {
        Date()
    }
}

/// Deterministic test clock supporting manual time advances and date jumps.
public final class ManualClock: LumenClock {
    public var monotonicSeconds: Double
    public var currentDate: Date
    public var calendar: Calendar

    public init(
        monotonicSeconds: Double = 0,
        currentDate: Date = Date(timeIntervalSince1970: 1_797_494_400), // 2026-12-17 08:00:00 UTC
        calendar: Calendar = {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600) ?? .current
            return cal
        }()
    ) {
        self.monotonicSeconds = monotonicSeconds
        self.currentDate = currentDate
        self.calendar = calendar
    }

    public func advance(by seconds: Double) {
        precondition(seconds >= 0, "ManualClock cannot advance backward")
        monotonicSeconds += seconds
        currentDate = currentDate.addingTimeInterval(seconds)
    }

    public func setDate(_ date: Date) {
        currentDate = date
    }
}

import Foundation
import LumenCore
import LumenWindowsLocation

/// Own and call on the Win32 message-loop thread. Inactive until the user opts in.
final class WindowsSolarLocation {
    static let shared = WindowsSolarLocation()

    private var enabled = false
    private var location: OpaquePointer?

    deinit {
        if let location = location { lumen_windows_location_stop(location) }
    }

    /// Enable from the foreground when Windows needs to ask for consent.
    func setEnabled(_ enabled: Bool) {
        guard self.enabled != enabled else { return }
        self.enabled = enabled
        if enabled {
            location = lumen_windows_location_start()
        } else if let location = location {
            self.location = nil
            lumen_windows_location_stop(location)
        }
    }

    /// Call from the normal scheduling tick. A nil result calls for the fixed schedule.
    func times(at date: Date, calendar localCalendar: Calendar) -> (sunrise: Int, sunset: Int)? {
        guard let location = location else { return nil }
        var latitude = 0.0
        var longitude = 0.0
        guard lumen_windows_location_read(location, &latitude, &longitude) else { return nil }
        return SolarSchedule.times(at: date, calendar: localCalendar,
                                   latitude: latitude, longitude: longitude)
    }
}

import CoreLocation
import Foundation
import LumenCore

final class SolarLocation: NSObject, CLLocationManagerDelegate {
    enum Status: Equatable {
        case disabled
        case authorizing
        case denied
        case unavailable
        case ready(sunrise: Int, sunset: Int)
    }

    static func usesSolarSchedule(_ settings: LumenSettings) -> Bool {
        guard settings.useSolarSchedule == true, case .scheduled = settings.eyeShieldConfig.mode else { return false }
        return true
    }

    var onChange: () -> Void = {}
    private(set) var enabled = false
    private let dryRun: Bool
    private lazy var manager: CLLocationManager = {
        let manager = CLLocationManager()
        manager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
        manager.distanceFilter = 20_000
        manager.delegate = self
        return manager
    }()
    private var authorization: CLAuthorizationStatus = .notDetermined
    private var coordinate: CLLocationCoordinate2D?
    private var awaitingLocation = false

    init(dryRun: Bool) {
        self.dryRun = dryRun
        super.init()
    }

    func setEnabled(_ enabled: Bool) {
        guard self.enabled != enabled else { return }
        self.enabled = enabled
        if enabled {
            updateAuthorization(dryRun ? .notDetermined : manager.authorizationStatus)
            // On macOS, starting updates with undetermined authorization prompts
            // using NSLocationUsageDescription.
            if !dryRun && authorization == .notDetermined { manager.startUpdatingLocation() }
        } else {
            if !dryRun { manager.stopUpdatingLocation() }
            coordinate = nil
            awaitingLocation = false
        }
    }

    private func updateAuthorization(_ status: CLAuthorizationStatus) {
        authorization = status
        // The legacy macOS .authorized value is an alias of .authorizedAlways.
        if status == .authorizedAlways {
            awaitingLocation = coordinate == nil
            if !dryRun { manager.startUpdatingLocation() }
        } else {
            coordinate = nil
            awaitingLocation = false
            if !dryRun && status != .notDetermined { manager.stopUpdatingLocation() }
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard enabled else { return }
        updateAuthorization(manager.authorizationStatus)
        onChange()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last(where: { $0.horizontalAccuracy >= 0 }) else { return }
        accept(location.coordinate)
    }

    private func accept(_ coordinate: CLLocationCoordinate2D) {
        guard enabled, authorization == .authorizedAlways, CLLocationCoordinate2DIsValid(coordinate) else { return }
        self.coordinate = coordinate
        awaitingLocation = false
        onChange()
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard enabled else { return }
        if (error as? CLError)?.code == .denied {
            authorization = .denied
            manager.stopUpdatingLocation()
            coordinate = nil
        }
        awaitingLocation = false
        onChange()
    }

    func status(at date: Date, calendar: Calendar) -> Status {
        guard enabled else { return .disabled }
        switch authorization {
        case .notDetermined: return .authorizing
        case .denied, .restricted: return .denied
        default: break
        }
        if awaitingLocation { return .authorizing }
        guard let coordinate = coordinate,
              let times = SolarSchedule.times(at: date, calendar: calendar,
                                             latitude: coordinate.latitude, longitude: coordinate.longitude) else {
            return .unavailable
        }
        return .ready(sunrise: times.sunrise, sunset: times.sunset)
    }

    func smokeAuthorization(_ status: CLAuthorizationStatus) {
        guard dryRun, enabled else { return }
        updateAuthorization(status)
        onChange()
    }

    func smokeCoordinate(latitude: Double, longitude: Double) {
        guard dryRun else { return }
        accept(CLLocationCoordinate2D(latitude: latitude, longitude: longitude))
    }
}

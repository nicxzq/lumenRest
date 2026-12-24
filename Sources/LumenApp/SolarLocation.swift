import CoreLocation
import Foundation
import LumenCore

final class SolarLocation: NSObject, CLLocationManagerDelegate {
    enum Status: Equatable {
        case disabled
        case authorizing
        case denied
        case proxyMismatch(String)
        case lookupFailed(String)
        case unavailable
        case ready(sunrise: Int, sunset: Int, label: String?)
    }

    enum AutoLocateError: Error, Equatable {
        case proxyMismatch(String)
        case unavailable
    }

    struct LookupError: Error, Equatable {
        let query: String
    }

    static func usesSolarSchedule(_ settings: LumenSettings) -> Bool {
        guard settings.useSolarSchedule == true, case .scheduled = settings.eyeShieldConfig.mode else { return false }
        return true
    }

    var onChange: () -> Void = {}
    var onAutoDetected: (SolarCoordinates) -> Void = { _ in }
    var clockProvider: () -> (Date, Calendar) = { (Date(), .autoupdatingCurrent) }

    private(set) var enabled = false
    private(set) var savedCoordinates: SolarCoordinates?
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
    private var resolving = false
    private var transientFailure: Status?
    private var hasAttemptedIPFallback = false
    private var pendingAutoLocateCompletion: ((Result<SolarCoordinates, AutoLocateError>) -> Void)?
    private var pendingAutoLocateTimeout: DispatchWorkItem?
    private var pendingAutoLocateContext: (date: Date, calendar: Calendar)?

    init(dryRun: Bool) {
        self.dryRun = dryRun
        super.init()
    }

    func setSavedCoordinates(_ coordinates: SolarCoordinates?) {
        let valid = (coordinates?.isValid == true) ? coordinates : nil
        guard savedCoordinates != valid else { return }
        savedCoordinates = valid
        if valid != nil {
            if !dryRun { manager.stopUpdatingLocation() }
            awaitingLocation = false
            transientFailure = nil
            resolving = false
            cancelPendingAutoLocate()
        } else if enabled && !dryRun {
            hasAttemptedIPFallback = false
            startCoreLocationOrFallback()
        }
        onChange()
    }

    func clearTransientFailure() {
        guard transientFailure != nil else { return }
        transientFailure = nil
        onChange()
    }

    func reportLookupFailure(_ query: String) {
        resolving = false
        transientFailure = .lookupFailed(query)
        onChange()
    }

    func setEnabled(_ enabled: Bool) {
        guard self.enabled != enabled else { return }
        self.enabled = enabled
        if enabled {
            if savedCoordinates != nil {
                if !dryRun { manager.stopUpdatingLocation() }
                awaitingLocation = false
                transientFailure = nil
                return
            }
            if dryRun {
                updateAuthorization(.notDetermined)
            } else {
                hasAttemptedIPFallback = false
                startCoreLocationOrFallback()
            }
        } else {
            if !dryRun { manager.stopUpdatingLocation() }
            coordinate = nil
            awaitingLocation = false
            resolving = false
            transientFailure = nil
            cancelPendingAutoLocate()
        }
    }

    private func startCoreLocationOrFallback() {
        guard !dryRun else { return }
        guard CLLocationManager.locationServicesEnabled() else {
            authorization = .denied
            coordinate = nil
            awaitingLocation = false
            attemptAutomaticIPFallbackOnce()
            return
        }
        updateAuthorization(manager.authorizationStatus)
        // On macOS, starting updates with undetermined authorization prompts
        // using NSLocationUsageDescription.
        if authorization == .notDetermined {
            manager.startUpdatingLocation()
        } else if authorization == .denied || authorization == .restricted {
            attemptAutomaticIPFallbackOnce()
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
        guard enabled, savedCoordinates == nil else { return }
        updateAuthorization(manager.authorizationStatus)
        if !dryRun && (authorization == .denied || authorization == .restricted) {
            attemptAutomaticIPFallbackOnce()
        }
        onChange()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last(where: { $0.horizontalAccuracy >= 0 }) else { return }
        if let completion = pendingAutoLocateCompletion, CLLocationCoordinate2DIsValid(location.coordinate) {
            cancelPendingAutoLocate()
            manager.stopUpdatingLocation()
            let coords = SolarCoordinates(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude)
            resolving = false
            transientFailure = nil
            completion(.success(coords))
            onChange()
            return
        }
        accept(location.coordinate)
    }

    private func accept(_ coordinate: CLLocationCoordinate2D) {
        guard enabled, authorization == .authorizedAlways, CLLocationCoordinate2DIsValid(coordinate) else { return }
        self.coordinate = coordinate
        awaitingLocation = false
        transientFailure = nil
        onChange()
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let clCode = (error as? CLError)?.code
        if clCode == .locationUnknown {
            // Transient CoreLocation condition; keep waiting.
            return
        }
        if let completion = pendingAutoLocateCompletion, let context = pendingAutoLocateContext {
            cancelPendingAutoLocate()
            if clCode == .denied {
                authorization = .denied
                manager.stopUpdatingLocation()
                coordinate = nil
            }
            performIPGeolocation(calendar: context.calendar, at: context.date) { [weak self] result in
                guard let self = self else { return }
                self.resolving = false
                switch result {
                case .success(let coords):
                    self.transientFailure = nil
                    completion(.success(coords))
                case .failure(let err):
                    self.applyAutoLocateFailure(err)
                    completion(.failure(err))
                }
                self.onChange()
            }
            return
        }
        guard enabled else { return }
        if clCode == .denied {
            authorization = .denied
            manager.stopUpdatingLocation()
            coordinate = nil
        }
        awaitingLocation = false
        if !dryRun && savedCoordinates == nil {
            attemptAutomaticIPFallbackOnce()
        }
        onChange()
    }

    private func attemptAutomaticIPFallbackOnce() {
        guard !dryRun, enabled, savedCoordinates == nil, !hasAttemptedIPFallback, !resolving else { return }
        hasAttemptedIPFallback = true
        let (date, calendar) = clockProvider()
        resolving = true
        onChange()
        performIPGeolocation(calendar: calendar, at: date) { [weak self] result in
            guard let self = self else { return }
            self.resolving = false
            guard self.enabled, self.savedCoordinates == nil else {
                self.onChange()
                return
            }
            switch result {
            case .success(let coords):
                self.transientFailure = nil
                self.onAutoDetected(coords)
            case .failure(let error):
                self.applyAutoLocateFailure(error)
            }
            self.onChange()
        }
    }

    private func applyAutoLocateFailure(_ error: AutoLocateError) {
        switch error {
        case .proxyMismatch(let city):
            transientFailure = .proxyMismatch(city)
        case .unavailable:
            if savedCoordinates == nil {
                transientFailure = nil
            }
        }
    }

    private func cancelPendingAutoLocate() {
        pendingAutoLocateTimeout?.cancel()
        pendingAutoLocateTimeout = nil
        pendingAutoLocateCompletion = nil
        pendingAutoLocateContext = nil
    }

    func status(at date: Date, calendar: Calendar) -> Status {
        guard enabled else { return .disabled }
        if resolving { return .authorizing }
        if let transientFailure = transientFailure { return transientFailure }
        if let saved = savedCoordinates, saved.isValid {
            guard let times = SolarSchedule.times(at: date, calendar: calendar,
                                                  latitude: saved.latitude, longitude: saved.longitude) else {
                return .unavailable
            }
            return .ready(sunrise: times.sunrise, sunset: times.sunset, label: saved.label)
        }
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
        return .ready(sunrise: times.sunrise, sunset: times.sunset, label: nil)
    }

    func resolveInput(_ query: String, language: ResolvedLanguage,
                      completion: @escaping (Result<SolarCoordinates, LookupError>) -> Void) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            completion(.failure(LookupError(query: query)))
            return
        }
        if let pair = SolarSchedule.parseCoordinates(trimmed) {
            completion(.success(SolarCoordinates(latitude: pair.latitude, longitude: pair.longitude, label: nil)))
            return
        }
        if let city = SolarSchedule.lookupBuiltInCity(trimmed, language: language) {
            completion(.success(city))
            return
        }
        if dryRun {
            completion(.failure(LookupError(query: trimmed)))
            return
        }
        resolving = true
        transientFailure = nil
        onChange()
        Self.geocodeNominatim(query: trimmed, language: language) { [weak self] found in
            if let coords = found {
                DispatchQueue.main.async {
                    self?.resolving = false
                    completion(.success(coords))
                    self?.onChange()
                }
                return
            }
            Self.geocodeOpenMeteo(query: trimmed, language: language) { fallback in
                DispatchQueue.main.async {
                    self?.resolving = false
                    if let coords = fallback {
                        completion(.success(coords))
                    } else {
                        completion(.failure(LookupError(query: trimmed)))
                    }
                    self?.onChange()
                }
            }
        }
    }

    func autoLocate(calendar: Calendar, at date: Date,
                    completion: @escaping (Result<SolarCoordinates, AutoLocateError>) -> Void) {
        guard !dryRun else { return }
        cancelPendingAutoLocate()
        transientFailure = nil
        resolving = true
        onChange()

        let clEnabled = CLLocationManager.locationServicesEnabled()
        let auth = clEnabled ? manager.authorizationStatus : .denied
        if clEnabled && (auth == .authorizedAlways || auth == .notDetermined) {
            authorization = auth
            pendingAutoLocateCompletion = completion
            pendingAutoLocateContext = (date: date, calendar: calendar)
            let timeout = DispatchWorkItem { [weak self] in
                guard let self = self, let pending = self.pendingAutoLocateCompletion else { return }
                self.cancelPendingAutoLocate()
                self.performIPGeolocation(calendar: calendar, at: date) { [weak self] result in
                    guard let self = self else { return }
                    self.resolving = false
                    switch result {
                    case .success(let coords):
                        self.transientFailure = nil
                        pending(.success(coords))
                    case .failure(let error):
                        self.applyAutoLocateFailure(error)
                        pending(.failure(error))
                    }
                    self.onChange()
                }
            }
            pendingAutoLocateTimeout = timeout
            DispatchQueue.main.asyncAfter(deadline: .now() + 6.0, execute: timeout)
            manager.startUpdatingLocation()
            return
        }

        performIPGeolocation(calendar: calendar, at: date) { [weak self] result in
            guard let self = self else { return }
            self.resolving = false
            switch result {
            case .success(let coords):
                self.transientFailure = nil
                completion(.success(coords))
            case .failure(let error):
                self.applyAutoLocateFailure(error)
                completion(.failure(error))
            }
            self.onChange()
        }
    }

    private func performIPGeolocation(calendar: Calendar, at date: Date,
                                      completion: @escaping (Result<SolarCoordinates, AutoLocateError>) -> Void) {
        Self.fetchGeoJS { geojsResult in
            let handle: (SolarCoordinates?) -> Void = { coords in
                DispatchQueue.main.async {
                    guard let coords = coords, coords.isValid else {
                        completion(.failure(.unavailable))
                        return
                    }
                    if SolarSchedule.isTimezoneConsistent(longitude: coords.longitude, calendar: calendar, at: date) {
                        completion(.success(coords))
                    } else {
                        let cityName = coords.label ?? coords.formattedCoordinates
                        completion(.failure(.proxyMismatch(cityName)))
                    }
                }
            }
            if let coords = geojsResult {
                handle(coords)
            } else {
                Self.fetchIPWhoIs(completion: handle)
            }
        }
    }

    // MARK: - Open / Public HTTPS Helpers (No API Keys)

    private static func geocodeNominatim(query: String, language: ResolvedLanguage,
                                         completion: @escaping (SolarCoordinates?) -> Void) {
        var components = URLComponents(string: "https://nominatim.openstreetmap.org/search")
        components?.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "limit", value: "1"),
            URLQueryItem(name: "addressdetails", value: "1")
        ]
        guard let url = components?.url else {
            completion(nil)
            return
        }
        let acceptLang = language == .zhHans ? "zh-CN,zh;q=0.9,en;q=0.5" : "en,zh-CN;q=0.5"
        fetchJSON(url: url, timeout: 8.0, headers: [
            "User-Agent": "LumenRest/1.0",
            "Accept-Language": acceptLang
        ]) { json in
            guard let array = json as? [[String: Any]], let first = array.first,
                  let lat = doubleValue(first["lat"]), let lon = doubleValue(first["lon"]) else {
                completion(nil)
                return
            }
            let rawName = (first["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayName = (first["display_name"] as? String)?
                .components(separatedBy: ",").first?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let label = (rawName?.isEmpty == false ? rawName : nil)
                ?? (displayName?.isEmpty == false ? displayName : nil)
                ?? query
            let coords = SolarCoordinates(latitude: lat, longitude: lon, label: label)
            completion(coords.isValid ? coords : nil)
        }
    }

    private static func geocodeOpenMeteo(query: String, language: ResolvedLanguage,
                                         completion: @escaping (SolarCoordinates?) -> Void) {
        var components = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")
        components?.queryItems = [
            URLQueryItem(name: "name", value: query),
            URLQueryItem(name: "count", value: "1"),
            URLQueryItem(name: "language", value: language == .zhHans ? "zh" : "en"),
            URLQueryItem(name: "format", value: "json")
        ]
        guard let url = components?.url else {
            completion(nil)
            return
        }
        fetchJSON(url: url, timeout: 8.0) { json in
            guard let dict = json as? [String: Any],
                  let results = dict["results"] as? [[String: Any]],
                  let first = results.first,
                  let lat = doubleValue(first["latitude"]),
                  let lon = doubleValue(first["longitude"]) else {
                completion(nil)
                return
            }
            let name = (first["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let coords = SolarCoordinates(latitude: lat, longitude: lon,
                                          label: (name?.isEmpty == false) ? name : query)
            completion(coords.isValid ? coords : nil)
        }
    }

    private static func fetchGeoJS(completion: @escaping (SolarCoordinates?) -> Void) {
        guard let url = URL(string: "https://get.geojs.io/v1/ip/geo.json") else {
            completion(nil)
            return
        }
        fetchJSON(url: url, timeout: 6.0) { json in
            guard let dict = json as? [String: Any],
                  let lat = doubleValue(dict["latitude"]),
                  let lon = doubleValue(dict["longitude"]) else {
                completion(nil)
                return
            }
            let city = (dict["city"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let coords = SolarCoordinates(latitude: lat, longitude: lon,
                                          label: (city?.isEmpty == false) ? city : nil)
            completion(coords.isValid ? coords : nil)
        }
    }

    private static func fetchIPWhoIs(completion: @escaping (SolarCoordinates?) -> Void) {
        guard let url = URL(string: "https://ipwho.is/") else {
            completion(nil)
            return
        }
        fetchJSON(url: url, timeout: 6.0) { json in
            guard let dict = json as? [String: Any],
                  (dict["success"] as? Bool) != false,
                  let lat = doubleValue(dict["latitude"]),
                  let lon = doubleValue(dict["longitude"]) else {
                completion(nil)
                return
            }
            let city = (dict["city"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let coords = SolarCoordinates(latitude: lat, longitude: lon,
                                          label: (city?.isEmpty == false) ? city : nil)
            completion(coords.isValid ? coords : nil)
        }
    }

    private static func fetchJSON(url: URL, timeout: TimeInterval, headers: [String: String] = [:],
                                  completion: @escaping (Any?) -> Void) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: config)
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        let task = session.dataTask(with: request) { data, response, error in
            defer { session.finishTasksAndInvalidate() }
            guard error == nil,
                  let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let data = data,
                  let json = try? JSONSerialization.jsonObject(with: data) else {
                completion(nil)
                return
            }
            completion(json)
        }
        task.resume()
    }

    private static func doubleValue(_ value: Any?) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        if let string = value as? String { return Double(string.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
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

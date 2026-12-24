import Foundation

public struct SolarCoordinates: Codable, Equatable {
    public var latitude: Double
    public var longitude: Double
    public var label: String?

    public init(latitude: Double, longitude: Double, label: String? = nil) {
        self.latitude = latitude
        self.longitude = longitude
        self.label = label
    }

    public var isValid: Bool {
        latitude.isFinite && longitude.isFinite
            && (-90...90).contains(latitude)
            && (-180...180).contains(longitude)
    }

    public var formattedCoordinates: String {
        String(format: "%.4f, %.4f", latitude, longitude)
    }
}

public enum SolarSchedule {
    private static func findBuiltInCity(_ normalized: String, lowered: String)
        -> (zh: String, en: String, lat: Double, lon: Double)? {
        let cities: [(zh: String, en: String, aliases: String, lat: Double, lon: Double)] = [
            // China (Major Cities & Provincial Capitals)
            ("北京", "Beijing", "beijing|peking", 39.9042, 116.4074),
            ("上海", "Shanghai", "shanghai", 31.2304, 121.4737),
            ("广州", "Guangzhou", "guangzhou|canton", 23.1291, 113.2644),
            ("深圳", "Shenzhen", "shenzhen", 22.5431, 114.0579),
            ("长沙", "Changsha", "changsha", 28.2282, 112.9388),
            ("杭州", "Hangzhou", "hangzhou", 30.2741, 120.1551),
            ("成都", "Chengdu", "chengdu", 30.5728, 104.0668),
            ("重庆", "Chongqing", "chongqing|chungking", 29.5630, 106.5516),
            ("武汉", "Wuhan", "wuhan", 30.5928, 114.3055),
            ("南京", "Nanjing", "nanjing|nanking", 32.0603, 118.7969),
            ("西安", "Xi'an", "xian|xi'an|si'an", 34.3416, 108.9398),
            ("天津", "Tianjin", "tianjin", 39.3434, 117.3616),
            ("苏州", "Suzhou", "suzhou", 31.2989, 120.5853),
            ("郑州", "Zhengzhou", "zhengzhou", 34.7466, 113.6253),
            ("青岛", "Qingdao", "qingdao|tsingtao", 36.0671, 120.3826),
            ("厦门", "Xiamen", "xiamen|amoy", 24.4798, 118.0894),
            ("昆明", "Kunming", "kunming", 24.8801, 102.8329),
            ("哈尔滨", "Harbin", "harbin|haerbin", 45.8038, 126.5350),
            ("沈阳", "Shenyang", "shenyang", 41.8057, 123.4315),
            ("大连", "Dalian", "dalian", 38.9140, 121.6147),
            ("福州", "Fuzhou", "fuzhou", 26.0745, 119.2965),
            ("合肥", "Hefei", "hefei", 31.8206, 117.2272),
            ("济南", "Jinan", "jinan", 36.6512, 117.1201),
            ("贵阳", "Guiyang", "guiyang", 26.6470, 106.6302),
            ("南昌", "Nanchang", "nanchang", 28.6820, 115.8579),
            ("南宁", "Nanning", "nanning", 22.8170, 108.3665),
            ("太原", "Taiyuan", "taiyuan", 37.8706, 112.5489),
            ("石家庄", "Shijiazhuang", "shijiazhuang", 38.0428, 114.5149),
            ("乌鲁木齐", "Urumqi", "urumqi|wulumuqi", 43.8256, 87.6168),
            ("兰州", "Lanzhou", "lanzhou", 36.0611, 103.8343),
            ("拉萨", "Lhasa", "lhasa|lasa", 29.6500, 91.1000),
            ("香港", "Hong Kong", "hong kong|hongkong|hk", 22.3193, 114.1694),
            ("澳门", "Macau", "macau|macao", 22.1987, 113.5439),
            ("台北", "Taipei", "taipei|taibei|臺北", 25.0330, 121.5654),
            // International
            ("东京", "Tokyo", "tokyo", 35.6762, 139.6503),
            ("新加坡", "Singapore", "singapore", 1.3521, 103.8198),
            ("首尔", "Seoul", "seoul", 37.5665, 126.9780),
            ("悉尼", "Sydney", "sydney", -33.8688, 151.2093),
            ("伦敦", "London", "london", 51.5074, -0.1278),
            ("巴黎", "Paris", "paris", 48.8566, 2.3522),
            ("柏林", "Berlin", "berlin", 52.5200, 13.4050),
            ("纽约", "New York", "new york|newyork|nyc", 40.7128, -74.0060),
            ("旧金山", "San Francisco", "san francisco|sf", 37.7749, -122.4194),
            ("洛杉矶", "Los Angeles", "los angeles|la", 34.0522, -118.2437),
            ("西雅图", "Seattle", "seattle", 47.6062, -122.3321),
            ("多伦多", "Toronto", "toronto", 43.6532, -79.3832)
        ]
        for city in cities {
            if city.zh == normalized || city.en.lowercased() == lowered
                || city.aliases.split(separator: "|").contains(Substring(lowered)) {
                return (city.zh, city.en, city.lat, city.lon)
            }
        }
        return nil
    }

    public static func parseCoordinates(_ input: String) -> (latitude: Double, longitude: Double)? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let normalized = trimmed
            .replacingOccurrences(of: "，", with: ",")
            .replacingOccurrences(of: "；", with: ";")
        let separators = CharacterSet(charactersIn: ",;").union(.whitespacesAndNewlines)
        let parts = normalized.components(separatedBy: separators).filter { !$0.isEmpty }
        guard parts.count == 2,
              let latitude = Double(parts[0]),
              let longitude = Double(parts[1]),
              latitude.isFinite, longitude.isFinite,
              (-90...90).contains(latitude),
              (-180...180).contains(longitude) else {
            return nil
        }
        return (latitude, longitude)
    }

    public static func lookupBuiltInCity(_ input: String, language: ResolvedLanguage) -> SolarCoordinates? {
        var normalized = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return nil }
        if normalized.count > 1, let last = normalized.last, ["市", "区", "县"].contains(last) {
            normalized.removeLast()
            normalized = normalized.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let lowered = normalized.lowercased()
        guard let city = findBuiltInCity(normalized, lowered: lowered) else {
            return nil
        }
        return SolarCoordinates(
            latitude: city.lat,
            longitude: city.lon,
            label: language == .zhHans ? city.zh : city.en
        )
    }

    public static func isTimezoneConsistent(
        longitude: Double,
        calendar: Calendar,
        at date: Date,
        maxOffsetDegrees: Double = 50
    ) -> Bool {
        guard longitude.isFinite, (-180...180).contains(longitude), maxOffsetDegrees >= 0 else { return false }
        let standardMeridian = Double(calendar.timeZone.secondsFromGMT(for: date)) / 3600.0 * 15.0
        let raw = abs((longitude - standardMeridian).truncatingRemainder(dividingBy: 360.0))
        let distance = min(raw, 360.0 - raw)
        return distance <= maxOffsetDegrees
    }

    public static func times(at date: Date, calendar localCalendar: Calendar,
                             latitude latitudeDegrees: Double, longitude longitudeDegrees: Double)
        -> (sunrise: Int, sunset: Int)? {
        guard latitudeDegrees.isFinite, longitudeDegrees.isFinite,
              (-90...90).contains(latitudeDegrees), (-180...180).contains(longitudeDegrees) else { return nil }
        // NOAA General Solar Position Calculations, evaluated at local noon.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = localCalendar.timeZone
        guard let day = calendar.ordinality(of: .day, in: .year, for: date),
              let days = calendar.range(of: .day, in: .year, for: date)?.count,
              let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: date) else { return nil }
        let angle = 2 * Double.pi * Double(day - 1) / Double(days)
        let equation = 229.18 * (0.000075 + 0.001868 * cos(angle) - 0.032077 * sin(angle)
            - 0.014615 * cos(2 * angle) - 0.040849 * sin(2 * angle))
        let declination = 0.006918 - 0.399912 * cos(angle) + 0.070257 * sin(angle)
            - 0.006758 * cos(2 * angle) + 0.000907 * sin(2 * angle)
            - 0.002697 * cos(3 * angle) + 0.001480 * sin(3 * angle)
        let latitude = latitudeDegrees * .pi / 180
        let zenith = 90.833 * Double.pi / 180
        let hourAngleCosine = cos(zenith) / (cos(latitude) * cos(declination)) - tan(latitude) * tan(declination)
        guard (-1...1).contains(hourAngleCosine) else { return nil }
        let halfDay = acos(hourAngleCosine) * 720 / .pi
        let solarNoon = 720 - 4 * longitudeDegrees - equation
            + Double(calendar.timeZone.secondsFromGMT(for: noon)) / 60
        func minute(_ value: Double) -> Int { (Int(value.rounded()) % 1440 + 1440) % 1440 }
        return (minute(solarNoon - halfDay), minute(solarNoon + halfDay))
    }
}

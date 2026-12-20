import Foundation

public enum SolarSchedule {
    public static func times(at date: Date, calendar localCalendar: Calendar,
                             latitude latitudeDegrees: Double, longitude longitudeDegrees: Double)
        -> (sunrise: Int, sunset: Int)? {
        guard (-90...90).contains(latitudeDegrees), (-180...180).contains(longitudeDegrees) else { return nil }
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

import Foundation

public struct DailyRecord: Equatable, Codable {
    public var dayKey: String
    public var firstActivityTimestamp: Date?
    public var totalFocusSeconds: Double
    public var completedBreaks: Int
    public var skippedBreaks: Int
    public var naturalBreaks: Int
    public var blinkPromptsShown: Int

    public init(
        dayKey: String,
        firstActivityTimestamp: Date? = nil,
        totalFocusSeconds: Double = 0,
        completedBreaks: Int = 0,
        skippedBreaks: Int = 0,
        naturalBreaks: Int = 0,
        blinkPromptsShown: Int = 0
    ) {
        self.dayKey = dayKey
        self.firstActivityTimestamp = firstActivityTimestamp
        self.totalFocusSeconds = totalFocusSeconds
        self.completedBreaks = completedBreaks
        self.skippedBreaks = skippedBreaks
        self.naturalBreaks = naturalBreaks
        self.blinkPromptsShown = blinkPromptsShown
    }
}

public struct StatsStore: Equatable, Codable {
    public static let defaultMaxHistoryDays = 30

    public var currentDay: DailyRecord
    public var history: [DailyRecord]
    public var maxHistoryDays: Int

    public init(
        initialDate: Date,
        calendar: Calendar,
        maxHistoryDays: Int = StatsStore.defaultMaxHistoryDays
    ) {
        let key = Self.dayKey(for: initialDate, calendar: calendar)
        self.currentDay = DailyRecord(dayKey: key)
        self.history = []
        self.maxHistoryDays = max(1, maxHistoryDays)
    }

    public static func dayKey(for date: Date, calendar: Calendar) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        let y = comps.year ?? 1970
        let m = comps.month ?? 1
        let d = comps.day ?? 1
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    /// Rolls over `currentDay` into `history` when crossing a local calendar day boundary.
    /// Returns `true` if a rollover occurred.
    @discardableResult
    public mutating func rolloverIfNeeded(for date: Date, calendar: Calendar) -> Bool {
        let newKey = Self.dayKey(for: date, calendar: calendar)
        guard newKey != currentDay.dayKey else {
            return false
        }
        history.append(currentDay)
        if history.count > maxHistoryDays {
            history.removeFirst(history.count - maxHistoryDays)
        }
        currentDay = DailyRecord(dayKey: newKey)
        return true
    }

    public func encodeJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    public static func decodeJSON(_ data: Data) throws -> StatsStore {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(StatsStore.self, from: data)
    }
}

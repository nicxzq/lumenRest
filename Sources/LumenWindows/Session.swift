import Foundation
import LumenCore

final class SessionClock: LumenClock {
    private let base: LumenClock
    private var completionOffset = 0.0

    init(base: LumenClock = SystemLumenClock()) { self.base = base }

    var monotonicSeconds: Double { base.monotonicSeconds + completionOffset }
    var currentDate: Date { base.currentDate }
    var calendar: Calendar { base.calendar }

    func finishBreak(in engine: FocusEngine, snapshot: SensorSnapshot) {
        guard case .onBreak(_, let remaining, _, _, .skippable) = engine.phase else { return }
        // Use the normal completion path for statistics and long-break cycles.
        completionOffset = remaining + 0.001
        engine.tick(idleSeconds: 0, sensorSnapshot: snapshot)
        completionOffset = 0
        engine.handleSystemUnlockOrWake()
    }
}

struct SessionStore {
    let directory: URL

    init(directory: URL? = nil) {
        let local = ProcessInfo.processInfo.environment["LOCALAPPDATA"].map {
            URL(fileURLWithPath: $0, isDirectory: true)
        } ?? FileManager.default.homeDirectoryForCurrentUser
        self.directory = directory ?? local.appendingPathComponent("LumenRest", isDirectory: true)
    }

    func loadSettings() throws -> LumenSettings {
        let data = try read("settings.json")
        return try data.map { try JSONDecoder().decode(LumenSettings.self, from: $0) } ?? LumenSettings()
    }

    func loadStats() throws -> StatsStore? {
        try read("stats.json").map { try StatsStore.decodeJSON($0) }
    }

    func loadDisplayCalibrations() throws -> [String: WindowsDisplayCalibration] {
        guard let data = try read("display-calibrations.json") else { return [:] }
        return try JSONDecoder().decode([String: WindowsDisplayCalibration].self, from: data)
    }

    func saveDisplayCalibrations(_ offsets: [String: WindowsDisplayCalibration]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try write(encoder.encode(offsets), to: "display-calibrations.json")
    }

    func saveSettings(_ settings: LumenSettings) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try write(encoder.encode(settings), to: "settings.json")
    }

    func saveStats(_ stats: StatsStore) throws {
        try write(stats.encodeJSON(), to: "stats.json")
    }

    private func read(_ name: String) throws -> Data? {
        do { return try Data(contentsOf: directory.appendingPathComponent(name)) }
        catch CocoaError.fileReadNoSuchFile { return nil }
    }

    private func write(_ data: Data, to name: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: directory.appendingPathComponent(name), options: .atomic)
    }
}

func mergedStats(previous: StatsStore?, session: StatsStore) -> StatsStore {
    guard let previous = previous else { return session }
    var merged = session
    var records: [String: DailyRecord] = [:]
    for record in previous.history + [previous.currentDay] {
        records[record.dayKey] = record
    }
    for record in session.history + [session.currentDay] {
        var total = records[record.dayKey] ?? DailyRecord(dayKey: record.dayKey)
        if let first = record.firstActivityTimestamp {
            total.firstActivityTimestamp = min(first, total.firstActivityTimestamp ?? first)
        }
        total.totalFocusSeconds += record.totalFocusSeconds
        total.completedBreaks += record.completedBreaks
        total.skippedBreaks += record.skippedBreaks
        total.naturalBreaks += record.naturalBreaks
        total.blinkPromptsShown += record.blinkPromptsShown
        records[record.dayKey] = total
    }
    if let today = records.removeValue(forKey: session.currentDay.dayKey) {
        merged.currentDay = today
    }
    merged.history = Array(records.values.sorted { $0.dayKey < $1.dayKey }.suffix(merged.maxHistoryDays))
    return merged
}

func countdown(_ seconds: Double) -> String {
    // Bound the display conversion even if a hand-edited setting is extremely large.
    let seconds = Int(min(359_999, max(0, seconds.rounded(.up))))
    if seconds >= 3600 {
        return String(format: "%d:%02d:%02d", seconds / 3600, (seconds / 60) % 60, seconds % 60)
    }
    return String(format: "%02d:%02d", seconds / 60, seconds % 60)
}

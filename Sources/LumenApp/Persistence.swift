import Foundation
import LumenCore

final class Persistence {
    private let directory: URL
    private let queue = DispatchQueue(label: "LumenRest.persistence", qos: .utility)

    static var defaultSupportDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LumenRest", isDirectory: true)
    }

    var supportDirectory: URL { directory }

    init() {
        directory = Self.defaultSupportDirectory
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            NSLog("LumenRest: cannot create support directory: %@", error.localizedDescription)
        }
    }

    struct ActiveBreakCheckpoint: Codable, Equatable {
        let kind: BreakKind
        let endsAt: Date
        let totalSeconds: Double
    }

    var calibrationsURL: URL { directory.appendingPathComponent("calibrations.json") }
    private var activeBreakURL: URL { directory.appendingPathComponent("active-break.json") }

    func loadSettings() -> LumenSettings {
        load("settings.json") { try JSONDecoder().decode(LumenSettings.self, from: $0) } ?? LumenSettings()
    }

    func loadStats(clock: LumenClock) -> StatsStore {
        var stats = load("stats.json") { try StatsStore.decodeJSON($0) }
            ?? StatsStore(initialDate: clock.currentDate, calendar: clock.calendar)
        stats.maxHistoryDays = max(1, stats.maxHistoryDays)
        stats.rolloverIfNeeded(for: clock.currentDate, calendar: clock.calendar)
        return stats
    }

    func saveSettings(_ settings: LumenSettings) {
        save("settings.json") { try JSONEncoder().encode(settings) }
    }

    func saveStats(_ stats: StatsStore) {
        save("stats.json") { try stats.encodeJSON() }
    }

    func saveActiveBreak(_ checkpoint: ActiveBreakCheckpoint) {
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(checkpoint).write(to: activeBreakURL, options: .atomic)
        } catch {
            NSLog("LumenRest: cannot write active-break.json: %@", error.localizedDescription)
        }
    }

    func loadActiveBreak() -> ActiveBreakCheckpoint? {
        load("active-break.json") { data in
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(ActiveBreakCheckpoint.self, from: data)
        }
    }

    func clearActiveBreak() {
        do {
            try FileManager.default.removeItem(at: activeBreakURL)
        } catch CocoaError.fileNoSuchFile {
            // Nothing to clear.
        } catch {
            NSLog("LumenRest: cannot remove active-break.json: %@", error.localizedDescription)
        }
    }

    func flush() {
        queue.sync {}
    }

    private func load<Value>(_ file: String, decode: (Data) throws -> Value) -> Value? {
        do {
            return try decode(Data(contentsOf: directory.appendingPathComponent(file)))
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        } catch {
            NSLog("LumenRest: cannot read %@: %@", file, error.localizedDescription)
            return nil
        }
    }

    private func save(_ file: String, encode: @escaping () throws -> Data) {
        let url = directory.appendingPathComponent(file)
        queue.async {
            do {
                try encode().write(to: url, options: .atomic)
            } catch {
                NSLog("LumenRest: cannot write %@: %@", file, error.localizedDescription)
            }
        }
    }
}

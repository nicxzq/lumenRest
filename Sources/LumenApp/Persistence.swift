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

    var calibrationsURL: URL { directory.appendingPathComponent("calibrations.json") }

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

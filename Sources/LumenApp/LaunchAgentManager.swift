import Foundation
import Darwin
import LumenCore

final class LaunchAgentManager {
    private enum Failure: LocalizedError {
        case notInstalled
        case registrationFailed(Int32, Int32)
        case removalFailed(Int32, Int32)

        var errorDescription: String? {
            switch self {
            case .notInstalled:
                return L10n.launchAgentNeedsInstall
            case .registrationFailed(let bootstrap, let load):
                return L10n.launchAgentEnableFailed(bootstrap: bootstrap, load: load)
            case .removalFailed(let bootout, let unload):
                return L10n.launchAgentDisableFailed(bootout: bootout, unload: unload)
            }
        }
    }

    private let dryRun: Bool
    private var simulatedEnabled = false
    private var simulatedKeepAlive = false
    private let fileManager = FileManager.default

    init(dryRun: Bool) { self.dryRun = dryRun }

    private var plistURL: URL {
        fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
            .appendingPathComponent("\(LaunchAgentSpec.label).plist")
    }

    var isEnabled: Bool {
        dryRun ? simulatedEnabled : fileManager.fileExists(atPath: plistURL.path)
    }

    var isKeepAliveEnabled: Bool {
        if dryRun {
            return simulatedEnabled && simulatedKeepAlive
        }
        guard let data = try? Data(contentsOf: plistURL),
              let dict = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              let keepAlive = dict["KeepAlive"] as? [String: Any] else {
            return false
        }
        return (keepAlive["SuccessfulExit"] as? Bool) == false
    }

    func setEnabled(_ enabled: Bool, keepAliveOnAbnormalExit: Bool = false) throws {
        if dryRun {
            simulatedEnabled = enabled
            simulatedKeepAlive = enabled && keepAliveOnAbnormalExit
            return
        }

        let domain = "gui/\(getuid())"
        let service = "\(domain)/\(LaunchAgentSpec.label)"
        let url = plistURL
        if enabled {
            let resolution = LaunchAgentSpec.resolveInstalledExecutablePath(
                bundleURL: Bundle.main.bundleURL, homeDirectory: FileManager.default.homeDirectoryForCurrentUser
            )
            guard case .ready(let executableURL) = resolution else { throw Failure.notInstalled }
            let data = try LaunchAgentSpec.renderPlistData(
                executablePath: executableURL.path,
                keepAliveOnAbnormalExit: keepAliveOnAbnormalExit
            )
            let previous = isEnabled ? try Data(contentsOf: url) : nil
            try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            do {
                _ = try launchctl(["bootout", service])
                try register(domain: domain, url: url)
            } catch {
                if let previous = previous {
                    try previous.write(to: url, options: .atomic)
                    try? register(domain: domain, url: url)
                } else {
                    try fileManager.removeItem(at: url)
                }
                throw error
            }
        } else {
            let bootout = try launchctl(["bootout", service])
            if bootout != 0 {
                let unload = try launchctl(["unload", "-w", url.path])
                if unload != 0, try launchctl(["print", service]) == 0 {
                    throw Failure.removalFailed(bootout, unload)
                }
            }
            if isEnabled { try fileManager.removeItem(at: url) }
        }
    }

    private func register(domain: String, url: URL) throws {
        let bootstrap = try launchctl(["bootstrap", domain, url.path])
        guard bootstrap != 0 else { return }
        let load = try launchctl(["load", "-w", url.path])
        guard load == 0 else { throw Failure.registrationFailed(bootstrap, load) }
    }

    private func launchctl(_ arguments: [String]) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }
}

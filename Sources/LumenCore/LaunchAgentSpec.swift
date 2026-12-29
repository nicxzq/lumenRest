import Foundation

public enum LaunchAgentExecutableResolution: Equatable {
    case ready(executableURL: URL)
    case notInstalled(expectedApplicationsURL: URL, currentBundleURL: URL)
}

public enum LaunchAgentSpec {
    public static let label = "com.lumenrest.app"

    public static func resolveInstalledExecutablePath(
        bundleURL: URL,
        homeDirectory: URL,
        fileManager: FileManager = .default
    ) -> LaunchAgentExecutableResolution {
        let systemApplications = URL(fileURLWithPath: "/Applications", isDirectory: true)
        let userApplications = homeDirectory.appendingPathComponent("Applications", isDirectory: true).standardizedFileURL
        let currentBundle = bundleURL.standardizedFileURL
        var candidates = [systemApplications, userApplications].map {
            $0.appendingPathComponent("LumenRest.app", isDirectory: true)
        }
        let currentParent = currentBundle.deletingLastPathComponent().path
        if bundleURL.isFileURL && [systemApplications.path, userApplications.path].contains(currentParent) {
            candidates.append(currentBundle)
        }

        for candidate in candidates {
            let executable = candidate.appendingPathComponent("Contents/MacOS/LumenApp")
            let resolved = executable.resolvingSymlinksInPath()
            let applications = candidate.deletingLastPathComponent().resolvingSymlinksInPath()
            let isTransient = [executable, resolved].contains { url in
                url.path.hasPrefix("/Volumes/")
                    || url.pathComponents.contains(".build")
                    || url.pathComponents.contains("dist")
            }
            // Reject redirects from an Applications bundle to a build or a mounted image.
            var isDirectory: ObjCBool = false
            guard resolved.path.hasPrefix(applications.path + "/"),
                  !isTransient,
                  fileManager.fileExists(atPath: executable.path, isDirectory: &isDirectory),
                  !isDirectory.boolValue,
                  fileManager.isExecutableFile(atPath: executable.path) else { continue }
            return .ready(executableURL: executable)
        }

        return .notInstalled(expectedApplicationsURL: systemApplications, currentBundleURL: bundleURL)
    }

    public static func renderPlistData(
        executablePath: String,
        keepAliveOnAbnormalExit: Bool = false
    ) throws -> Data {
        var plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": [executablePath],
            "RunAtLoad": true,
            "KeepAlive": keepAliveOnAbnormalExit ? ["SuccessfulExit": false] : false,
            "ProcessType": "Interactive",
            "LimitLoadToSessionType": "Aqua"
        ]
        if keepAliveOnAbnormalExit {
            plist["ThrottleInterval"] = 5
        }
        return try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    }
}

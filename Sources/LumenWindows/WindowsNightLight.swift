import WinSDK

final class WindowsNightLight {
    private var nextRead = -Double.infinity
    private var active: Bool?

    func isActive(at monotonicSeconds: Double) -> Bool? {
        if monotonicSeconds >= nextRead {
            nextRead = monotonicSeconds + 2
            active = readCurrentState()
        }
        return active
    }

    private func readCurrentState() -> Bool? {
        let base = "Software\\Microsoft\\Windows\\CurrentVersion\\CloudStore\\Store\\DefaultAccount"
        let state = "windows.data.bluelightreduction.bluelightreductionstate"
        let paths = [
            "\(base)\\Current\\default$\(state)\\\(state)",
            "\(base)\\Cloud\\default$\(state)\\\(state)"
        ]
        let currentUser = HKEY(bitPattern: Int(Int32(bitPattern: 0x80000001)))
        for path in paths {
            var buffer = [UInt8](repeating: 0, count: 512)
            var size = DWORD(buffer.count)
            let result = wide(path) { path in
                wide("Data") { name in
                    buffer.withUnsafeMutableBytes {
                        RegGetValueW(currentUser, path, name, DWORD(RRF_RT_REG_BINARY), nil, $0.baseAddress, &size)
                    }
                }
            }
            if result == ERROR_SUCCESS, let state = NightLightState.isActive(in: Array(buffer.prefix(Int(size)))) {
                return state
            }
        }
        return nil
    }
}

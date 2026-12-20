import Foundation
import LumenCore
import WinSDK

func wide<T>(_ value: String, _ body: (UnsafePointer<WCHAR>) -> T) -> T {
    let units = Array(value.utf16) + [0]
    return units.withUnsafeBufferPointer { body($0.baseAddress!) }
}

struct DisplayBounds {
    let frame: RECT
    let workArea: RECT
    let primary: Bool
    let monitor: HMONITOR
}

func displayBounds(_ monitor: HMONITOR?) -> DisplayBounds? {
    guard let monitor = monitor else { return nil }
    var info = MONITORINFO()
    info.cbSize = DWORD(MemoryLayout<MONITORINFO>.size)
    guard GetMonitorInfoW(monitor, &info) != 0 else { return nil }
    return DisplayBounds(frame: info.rcMonitor, workArea: info.rcWork, primary: info.dwFlags & 1 != 0, monitor: monitor)
}

func displayIdentity(_ monitor: HMONITOR) -> (key: String, label: String)? {
    var info = MONITORINFOEXW()
    info.cbSize = DWORD(MemoryLayout<MONITORINFOEXW>.size)
    let found = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: MONITORINFO.self, capacity: 1) { GetMonitorInfoW(monitor, $0) }
    }
    guard found != 0 else { return nil }
    let adapter = withUnsafeBytes(of: info.szDevice) {
        String(decoding: $0.bindMemory(to: WCHAR.self).prefix { $0 != 0 }, as: UTF16.self)
    }
    var device = DISPLAY_DEVICEW()
    device.cb = DWORD(MemoryLayout<DISPLAY_DEVICEW>.size)
    // EDD_GET_DEVICE_INTERFACE_NAME returns a persistent monitor interface path.
    let identified = wide(adapter) { EnumDisplayDevicesW($0, 0, &device, 1) } != 0
    guard identified else { return nil }
    let key = withUnsafeBytes(of: device.DeviceID) {
        String(decoding: $0.bindMemory(to: WCHAR.self).prefix { $0 != 0 }, as: UTF16.self)
    }
    let label = withUnsafeBytes(of: device.DeviceString) {
        String(decoding: $0.bindMemory(to: WCHAR.self).prefix { $0 != 0 }, as: UTF16.self)
    }
    return key.isEmpty ? nil : (key, label.isEmpty ? adapter : label)
}

func activeDisplays() -> [DisplayBounds] {
    var displays: [DisplayBounds] = []
    withUnsafeMutablePointer(to: &displays) { result in
        _ = EnumDisplayMonitors(nil, nil, { monitor, _, _, context in
            if let display = displayBounds(monitor),
               let result = UnsafeMutablePointer<[DisplayBounds]>(bitPattern: Int(truncatingIfNeeded: context)) {
                result.pointee.append(display)
            }
            return 1
        }, LPARAM(Int(bitPattern: result)))
    }
    return displays
}

final class WindowsSensors {
    private var lastInputSeconds = 0.0
    private var previousInputTick: DWORD?
    private var lastKeystroke = -Double.infinity
    private var escapeDown = false
    private var lastProcess: (id: DWORD, name: String)?

    func registerKeyboard(window: HWND) -> Bool {
        var keyboard = RAWINPUTDEVICE()
        keyboard.usUsagePage = 0x01
        keyboard.usUsage = 0x06
        keyboard.dwFlags = DWORD(RIDEV_INPUTSINK)
        keyboard.hwndTarget = window
        return RegisterRawInputDevices(&keyboard, 1, UInt32(MemoryLayout<RAWINPUTDEVICE>.size)) != 0
    }

    /// Retain timing and the Esc edge only. Scan codes and typed content are never stored.
    func receiveKeyboard(_ parameter: LPARAM, at now: Double) -> Bool {
        var input = RAWINPUT()
        var size = UINT(MemoryLayout<RAWINPUT>.size)
        let headerSize = UINT(MemoryLayout<RAWINPUTHEADER>.size)
        let read = GetRawInputData(HRAWINPUT(bitPattern: Int(truncatingIfNeeded: parameter)), UINT(RID_INPUT), &input, &size, headerSize)
        guard read != UINT.max, input.header.dwType == DWORD(RIM_TYPEKEYBOARD) else { return false }
        let key = input.data.keyboard
        let pressed = key.Flags & USHORT(RI_KEY_BREAK) == 0
        if key.VKey == USHORT(VK_ESCAPE) {
            let newPress = pressed && !escapeDown
            escapeDown = pressed
            return newPress
        }
        if pressed && key.VKey < 255 {
            lastKeystroke = now
        }
        return false
    }

    func clearKeyboard() {
        escapeDown = false
        lastKeystroke = -.infinity
    }

    func idleSeconds() -> Double {
        var input = LASTINPUTINFO()
        input.cbSize = UINT(MemoryLayout<LASTINPUTINFO>.size)
        guard GetLastInputInfo(&input) != 0 else { return .infinity }
        let now = GetTickCount64()
        if previousInputTick != input.dwTime {
            let elapsed = Double(DWORD(truncatingIfNeeded: now) &- input.dwTime) / 1000
            lastInputSeconds = Double(now) / 1000 - elapsed
            previousInputTick = input.dwTime
        }
        return max(0, Double(now) / 1000 - lastInputSeconds)
    }

    func sample(settings: LumenSettings, meeting: Bool, now: Double) -> SensorSnapshot {
        var snapshot = SensorSnapshot(isInMeeting: meeting, secondsSinceLastKeystroke: now - lastKeystroke)
        guard let window = GetForegroundWindow(),
              window != GetShellWindow(), window != GetDesktopWindow(),
              !settings.excludedFullscreenBundleIDs.isEmpty,
              settings.arbiterConfig.fullscreenPolicy != .overlayThrough,
              let display = displayBounds(MonitorFromWindow(window, DWORD(MONITOR_DEFAULTTONULL)))
        else { return snapshot }

        var frame = RECT()
        let style = DWORD(truncatingIfNeeded: GetWindowLongW(window, GWL_STYLE))
        guard !((style & DWORD(WS_CAPTION)) == DWORD(WS_CAPTION) && IsZoomed(window) != 0),
              GetWindowRect(window, &frame) != 0,
              frame.left <= display.frame.left, frame.top <= display.frame.top,
              frame.right >= display.frame.right, frame.bottom >= display.frame.bottom
        else { return snapshot }

        snapshot.isFullscreenApp = true
        if let name = executableName(of: window) {
            snapshot.isFrontmostExcluded = settings.excludedFullscreenBundleIDs.contains {
                $0.caseInsensitiveCompare(name) == .orderedSame
            }
        }
        return snapshot
    }

    func executableName(of window: HWND) -> String? {
        var processID: DWORD = 0
        GetWindowThreadProcessId(window, &processID)
        if let previous = lastProcess, previous.id == processID { return previous.name }
        guard processID != GetCurrentProcessId(),
              let process = OpenProcess(DWORD(PROCESS_QUERY_LIMITED_INFORMATION), 0, processID)
        else { return nil }
        defer { CloseHandle(process) }

        var buffer = [WCHAR](repeating: 0, count: 32_768)
        var count = DWORD(buffer.count)
        let found = buffer.withUnsafeMutableBufferPointer {
            QueryFullProcessImageNameW(process, 0, $0.baseAddress, &count)
        }
        guard found != 0 else { return nil }
        let path = String(decoding: buffer.prefix(Int(count)), as: UTF16.self)
        guard let name = path.split(separator: "\\").last.map(String.init) else { return nil }
        lastProcess = (processID, name)
        return name
    }
}

/// Swift's WinSDK module map does not expose wtsapi32.h.
final class SessionNotifications {
    private typealias Register = @convention(c) (HWND?, DWORD) -> BOOL
    private typealias Unregister = @convention(c) (HWND?) -> BOOL

    private let library: HMODULE
    private let unregister: Unregister
    private let window: HWND

    init?(window: HWND) {
        guard let library = wide("wtsapi32.dll", {
            LoadLibraryExW($0, nil, DWORD(LOAD_LIBRARY_SEARCH_SYSTEM32))
        }) else { return nil }
        guard let register = GetProcAddress(library, "WTSRegisterSessionNotification"),
              let unregister = GetProcAddress(library, "WTSUnRegisterSessionNotification"),
              unsafeBitCast(register, to: Register.self)(window, 0) != 0 // NOTIFY_FOR_THIS_SESSION
        else { FreeLibrary(library); return nil }
        self.library = library
        self.unregister = unsafeBitCast(unregister, to: Unregister.self)
        self.window = window
    }

    deinit {
        _ = unregister(window)
        FreeLibrary(library)
    }
}

import LumenCore
import WinSDK

struct WindowsDisplayCalibration: Codable {
    var kelvinOffset = 0
    var brightnessScale = 1.0
}

/// Own one instance on the Win32 message-loop thread, with per-monitor DPI awareness.
/// The filter lives in app-owned windows. It never writes a gamma ramp, ICC profile,
/// Night Light setting, or the shared full-screen Magnifier transform.
final class WindowsEyeShield {
    enum Status: Equatable {
        case inactive
        case unavailable
        case applied(filteredDisplays: Int, skippedDisplays: Int)
        case dimmingOnly(displays: Int)
    }

    private struct Frame: Equatable {
        let rect: RECT
        let deviceKey: String?

        init(rect: RECT, deviceKey: String? = nil) {
            self.rect = rect
            self.deviceKey = deviceKey
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.deviceKey == rhs.deviceKey && lhs.sameGeometry(as: rhs)
        }

        func sameGeometry(as rhs: Self) -> Bool {
            rect.left == rhs.rect.left && rect.top == rhs.rect.top
                && rect.right == rhs.rect.right && rect.bottom == rhs.rect.bottom
        }
    }

    private struct Panel {
        let host: HWND
        let control: HWND
        let frame: Frame
    }

    private var magnifier: MagnifierAPI?
    private var panels: [Panel] = []
    private var frames: [Frame] = []
    private var lastOutput: EyeShieldOutput?
    private var lastMatrices: [[Float]] = []
    private var knownDisplays: [HMONITOR: String] = [:]
    var calibrations: [String: WindowsDisplayCalibration] = [:]
    private var dimmingWindows: [(Frame, HWND)] = []
    private var dimmingAlpha: BYTE?
    private(set) var status: Status = .inactive

    init() {}

    deinit { restore() }

    func apply(_ output: EyeShieldOutput) {
        guard output.active, output.suppressedReason == nil, output.brightness.isFinite else {
            restore()
            return
        }
        let brightness = EyeShieldModel.clampBrightness(output.brightness)
        lastOutput = output
        var currentFrames: [Frame] = []
        for display in activeDisplays() {
            let key = calibrationKey(for: display.monitor)
            let frame = Frame(rect: display.frame, deviceKey: key)
            if frame.rect.right > frame.rect.left, frame.rect.bottom > frame.rect.top,
               !currentFrames.contains(where: { $0.sameGeometry(as: frame) }) {
                currentFrames.append(frame)
            }
        }
        guard !currentFrames.isEmpty else {
            closePanels()
            status = .unavailable
            return
        }
        let matrices = currentFrames.map { matrix(for: output, deviceKey: $0.deviceKey) }
        guard matrices.contains(where: { $0[0] < 1 || $0[6] < 1 || $0[12] < 1 }) else {
            restore()
            return
        }
        if GetSystemMetrics(SM_REMOTESESSION) != 0 {
            if !panels.isEmpty { closePanels() }
            updateDimming(on: currentFrames, brightness: brightness)
            status = dimmingWindows.isEmpty ? .unavailable : .dimmingOnly(displays: dimmingWindows.count)
            return
        }
        if magnifier == nil { magnifier = MagnifierAPI() }
        guard let api = magnifier else {
            updateDimming(on: currentFrames, brightness: brightness)
            status = dimmingWindows.isEmpty ? .unavailable : .dimmingOnly(displays: dimmingWindows.count)
            return
        }

        let topologyChanged = frames != currentFrames
        if topologyChanged {
            closePanels()
            frames = currentFrames
            let candidates = frames.compactMap(makePanel)
            // Exclude all hosts before showing any of them, including on split desktops.
            var hosts: [HWND?] = candidates.map { $0.host }
            panels = hosts.withUnsafeMutableBufferPointer { handles in
                candidates.filter { prepare($0, excluding: handles, with: api) }
            }
            for panel in candidates where !panels.contains(where: { $0.host == panel.host }) {
                destroy(panel)
            }
        }
        guard topologyChanged || matrices != lastMatrices else { return }
        lastMatrices = matrices

        panels = panels.filter { panel in
            guard let index = frames.firstIndex(of: panel.frame) else { destroy(panel); return false }
            let configured = api.apply(matrices[index], to: panel.control) && (!topologyChanged || show(panel))
            if !configured { destroy(panel) }
            return configured
        }
        let unfiltered = frames.filter { frame in !panels.contains { $0.frame == frame } }
        updateDimming(on: unfiltered, brightness: brightness)
        status = panels.isEmpty ? (dimmingWindows.isEmpty ? .unavailable : .dimmingOnly(displays: dimmingWindows.count))
            : .applied(filteredDisplays: panels.count, skippedDisplays: frames.count - panels.count)
    }

    private func matrix(for output: EyeShieldOutput, deviceKey: String?) -> [Float] {
        let offset = deviceKey.flatMap { calibrations[$0] } ?? WindowsDisplayCalibration()
        let kelvin = Int(min(6500, max(1900, Double(output.kelvin) + Double(offset.kelvinOffset))))
        let brightness = EyeShieldModel.clampBrightness(output.brightness * offset.brightnessScale)
        let rgb = EyeShieldModel.kelvinToRGB(kelvin: kelvin)
        return [
            Float(rgb.r * brightness), 0, 0, 0, 0,
            0, Float(rgb.g * brightness), 0, 0, 0,
            0, 0, Float(rgb.b * brightness), 0, 0,
            0, 0, 0, 1, 0,
            0, 0, 0, 0, 1
        ]
    }

    private func calibrationKey(for monitor: HMONITOR) -> String? {
        guard !calibrations.isEmpty else { return nil }
        if let key = knownDisplays[monitor] { return key.isEmpty ? nil : key }
        let key = displayIdentity(monitor)?.key
        knownDisplays[monitor] = key ?? ""
        return key
    }

    /// Forward display-change and resume notifications here. The next apply also
    /// detects geometry changes, even if the evaluated EyeShield output is unchanged.
    func reapply() {
        guard let output = lastOutput else { return }
        closePanels()
        apply(output)
    }

    func restore() {
        closePanels()
        lastOutput = nil
        magnifier = nil
        knownDisplays.removeAll()
        status = .inactive
    }

    private func makePanel(_ frame: Frame) -> Panel? {
        let rect = frame.rect
        let width = rect.right - rect.left
        let height = rect.bottom - rect.top
        let instance = GetModuleHandleW(nil)
        let styles = DWORD(WS_EX_LAYERED | WS_EX_TRANSPARENT | WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW)
        let host = wide("Static") {
            CreateWindowExW(styles, $0, nil, DWORD(WS_POPUP | WS_CLIPCHILDREN), rect.left, rect.top,
                            width, height, nil, nil, instance, nil)
        }
        guard let host = host else { return nil }
        guard SetLayeredWindowAttributes(host, 0, 255, DWORD(LWA_ALPHA)) != 0,
              let child = wide("Magnifier", {
                  CreateWindowExW(0, $0, nil, DWORD(WS_CHILD | WS_VISIBLE), 0, 0,
                                  width, height, host, nil, instance, nil)
              }) else {
            _ = DestroyWindow(host)
            return nil
        }
        return Panel(host: host, control: child, frame: frame)
    }

    private func prepare(_ panel: Panel, excluding hosts: UnsafeMutableBufferPointer<HWND?>,
                         with api: MagnifierAPI) -> Bool {
        var source = RECT()
        var transform: [Float] = [1, 0, 0, 0, 1, 0, 0, 0, 1]
        let excludeMode: DWORD = 0 // MW_FILTERMODE_EXCLUDE
        return api.setFilter(panel.control, excludeMode, Int32(hosts.count), hosts.baseAddress) != 0
            && api.setTransform(panel.control, &transform) != 0
            && api.setSource(panel.control, panel.frame.rect) != 0
            && api.getSource(panel.control, &source) != 0
            && Frame(rect: source).sameGeometry(as: panel.frame)
    }

    private func show(_ panel: Panel) -> Bool {
        // Refresh the stationary magnifier source as the desktop changes beneath it.
        SetTimer(panel.host, 1, 16, { window, _, _, _ in
            if let window = window, let child = GetWindow(window, UINT(GW_CHILD)) {
                _ = InvalidateRect(child, nil, 0)
            }
        }) != 0
            && SetWindowPos(panel.host, HWND(bitPattern: -1), 0, 0, 0, 0,
                            UINT(SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_SHOWWINDOW)) != 0
    }

    private func closePanels() {
        clearDimming()
        for panel in panels { destroy(panel) }
        panels.removeAll()
        frames.removeAll()
        lastMatrices.removeAll()
    }

    private func clearDimming() {
        for (_, window) in dimmingWindows { DestroyWindow(window) }
        dimmingWindows.removeAll()
        dimmingAlpha = nil
    }

    private func updateDimming(on frames: [Frame], brightness: Double) {
        let alpha = BYTE(((1 - brightness) * 255).rounded())
        if alpha == 0 || frames.isEmpty {
            clearDimming()
            return
        }
        let geometryChanged = dimmingWindows.map({ $0.0 }) != frames
        guard geometryChanged || dimmingAlpha != alpha else { return }
        if geometryChanged {
            clearDimming()
            dimmingWindows = frames.compactMap { frame in
                let rect = frame.rect
                let styles = DWORD(WS_EX_LAYERED | WS_EX_TRANSPARENT | WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW)
                let window = wide("Static") {
                    CreateWindowExW(styles, $0, nil, DWORD(WS_POPUP) | DWORD(SS_BLACKRECT), rect.left, rect.top,
                                    rect.right - rect.left, rect.bottom - rect.top, nil, nil,
                                    GetModuleHandleW(nil), nil)
                }
                return window.map { (frame, $0) }
            }
        }
        dimmingWindows = dimmingWindows.filter { _, window in
            let ready = SetLayeredWindowAttributes(window, 0, alpha, DWORD(LWA_ALPHA)) != 0 &&
                SetWindowPos(window, HWND(bitPattern: -1), 0, 0, 0, 0,
                             UINT(SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_SHOWWINDOW)) != 0
            if !ready { DestroyWindow(window) }
            return ready
        }
        dimmingAlpha = alpha
    }

    private func destroy(_ panel: Panel) {
        _ = ShowWindow(panel.host, SW_HIDE)
        _ = KillTimer(panel.host, 1)
        _ = DestroyWindow(panel.host)
    }
}

private final class MagnifierAPI {
    typealias Lifecycle = @convention(c) () -> BOOL
    typealias Matrix = @convention(c) (HWND?, UnsafeMutablePointer<Float>?) -> BOOL
    typealias SetSource = @convention(c) (HWND?, RECT) -> BOOL
    typealias GetSource = @convention(c) (HWND?, UnsafeMutablePointer<RECT>?) -> BOOL
    typealias SetFilter = @convention(c) (HWND?, DWORD, Int32, UnsafeMutablePointer<HWND?>?) -> BOOL

    private let module: HMODULE
    private let uninitialize: Lifecycle
    private let setColor: Matrix
    private let getColor: Matrix
    let setTransform: Matrix
    let setSource: SetSource
    let getSource: GetSource
    let setFilter: SetFilter

    init?() {
        guard let module = wide("Magnification.dll", {
            LoadLibraryExW($0, nil, DWORD(LOAD_LIBRARY_SEARCH_SYSTEM32))
        }) else { return nil }
        guard let initialize = GetProcAddress(module, "MagInitialize"),
              let uninitialize = GetProcAddress(module, "MagUninitialize"),
              let setColor = GetProcAddress(module, "MagSetColorEffect"),
              let getColor = GetProcAddress(module, "MagGetColorEffect"),
              let setTransform = GetProcAddress(module, "MagSetWindowTransform"),
              let setSource = GetProcAddress(module, "MagSetWindowSource"),
              let getSource = GetProcAddress(module, "MagGetWindowSource"),
              let setFilter = GetProcAddress(module, "MagSetWindowFilterList"),
              unsafeBitCast(initialize, to: Lifecycle.self)() != 0 else {
            _ = FreeLibrary(module)
            return nil
        }
        self.module = module
        self.uninitialize = unsafeBitCast(uninitialize, to: Lifecycle.self)
        self.setColor = unsafeBitCast(setColor, to: Matrix.self)
        self.getColor = unsafeBitCast(getColor, to: Matrix.self)
        self.setTransform = unsafeBitCast(setTransform, to: Matrix.self)
        self.setSource = unsafeBitCast(setSource, to: SetSource.self)
        self.getSource = unsafeBitCast(getSource, to: GetSource.self)
        self.setFilter = unsafeBitCast(setFilter, to: SetFilter.self)
    }

    deinit {
        _ = uninitialize()
        _ = FreeLibrary(module)
    }

    func apply(_ matrix: [Float], to control: HWND) -> Bool {
        // MAGCOLOREFFECT is 25 contiguous FLOATs, and MAGTRANSFORM is 9.
        var requested = matrix
        var observed = [Float](repeating: 0, count: matrix.count)
        return setColor(control, &requested) != 0 && getColor(control, &observed) != 0 && observed == matrix
    }
}

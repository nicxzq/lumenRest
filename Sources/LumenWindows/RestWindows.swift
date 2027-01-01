import Foundation
import LumenCore
import LumenWindowsSystem
import LumenWindowsImages
import WinSDK

enum RestAction: Equatable {
    case start, snoozeMinute, snoozeFive, skip, finish, lock, escape
}

struct RestContent: Equatable {
    enum Layout { case capsule, corner, full, blink }

    let layout: Layout
    let title: String
    let detail: String
    var urgent = false
    var holdSeconds: Double?
    var actions: [(RestAction, String)] = []
    var backdrop: BreakBackgroundStyle = .dynamicSky
    var backdropPath: String?
    var breathExpansion: Double?
    var backgroundMotion = false
    var chineseLabels = false

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.layout == rhs.layout && lhs.title == rhs.title && lhs.detail == rhs.detail
            && lhs.urgent == rhs.urgent && lhs.holdSeconds == rhs.holdSeconds
            && lhs.backdrop == rhs.backdrop && lhs.backdropPath == rhs.backdropPath
            && lhs.breathExpansion == rhs.breathExpansion && lhs.backgroundMotion == rhs.backgroundMotion
            && lhs.chineseLabels == rhs.chineseLabels
            && lhs.actions.elementsEqual(rhs.actions) { $0.0 == $1.0 && $0.1 == $1.1 }
    }
}

final class RestWindows {
    static let holdTimer: UINT_PTR = 1
    static let wallpaperTimer: UINT_PTR = 2

    private struct Panel {
        let window: HWND
        var interactive: Bool
    }

    private struct Press {
        let window: HWND
        let action: RestAction
        let started: Double
        var elapsed = 0.0
    }

    private var panels: [Panel] = []
    private let wallpaper = WindowsWallpaper()
    private var backdropPath: String?
    private var backdropBitmap: HBITMAP?
    private var content: RestContent?
    private var pressed: Press?
    private let instance: HINSTANCE
    var onAction: ((RestAction, Double) -> Void)?

    init(instance: HINSTANCE) { self.instance = instance }

    var trayActions: [(RestAction, String)] {
        content?.actions.filter { $0.0 != .escape } ?? []
    }

    var interactivePanelIsCloaked: Bool {
        guard let panel = panels.first(where: { $0.interactive }) else { return false }
        return lumen_windows_is_window_cloaked(UnsafeMutableRawPointer(panel.window))
    }

    func owns(_ window: HWND) -> Bool {
        panels.contains { $0.window == window }
    }

    func show(_ next: RestContent?, rebuild: Bool = false) {
        if rebuild || next?.layout != content?.layout { close() }
        guard let next = next else { return }
        let needsWindows = panels.isEmpty
        guard next != content || rebuild || needsWindows else { return }
        let backgroundChanged = next.backdrop != content?.backdrop || next.backdropPath != content?.backdropPath
        let motionChanged = next.backgroundMotion != content?.backgroundMotion
        if next.holdSeconds != content?.holdSeconds { cancelPress() }
        content = next
        if needsWindows {
            createPanels(for: next.layout)
            for panel in panels {
                _ = SetWindowPos(panel.window, HWND(bitPattern: -1), 0, 0, 0, 0,
                                 UINT(SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_SHOWWINDOW))
            }
        }
        if motionChanged || needsWindows {
            for panel in panels {
                if next.backgroundMotion { _ = SetTimer(panel.window, Self.wallpaperTimer, 80, nil) }
                else { _ = KillTimer(panel.window, Self.wallpaperTimer) }
            }
        }
        for panel in panels where panel.interactive || next.layout == .blink || backgroundChanged || motionChanged || needsWindows {
            InvalidateRect(panel.window, nil, false)
        }
    }

    func close() {
        cancelPress()
        releaseBackdrop()
        wallpaper.clear()
        let old = panels
        panels.removeAll()
        content = nil
        for panel in old { DestroyWindow(panel.window) }
    }

    private func createPanels(for layout: RestContent.Layout) {
        let displays = activeDisplays()
        guard let primary = displays.first(where: { $0.primary }) ?? displays.first else { return }
        let selected = layout == .full ? displays : [primary]
        let scale = Int32(GetDpiForSystem())
        for (index, display) in selected.enumerated() {
            let interactive = layout != .blink
                && (display.primary || (index == 0 && !selected.contains { $0.primary }))
            let frame = bounds(for: layout, display: display, dpi: scale)
            let window = wide(restWindowClass) { name in
                CreateWindowExW(DWORD(WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE), name, nil,
                                DWORD(WS_POPUP), frame.left, frame.top,
                                frame.right - frame.left, frame.bottom - frame.top,
                                nil, nil, instance, nil)
            }
            if let window = window {
                let actual = bounds(for: layout, display: display, dpi: dpi(for: window))
                _ = SetWindowPos(window, nil, actual.left, actual.top, actual.right - actual.left,
                                 actual.bottom - actual.top, UINT(SWP_NOZORDER | SWP_NOACTIVATE))
                panels.append(Panel(window: window, interactive: interactive))
            }
        }
        if layout != .blink && !panels.isEmpty && !panels.contains(where: { $0.interactive }) {
            panels[0].interactive = true
        }
    }

    private func bounds(for layout: RestContent.Layout, display: DisplayBounds, dpi: Int32) -> RECT {
        if layout == .full { return display.frame }
        let work = display.workArea
        let margin = 16 * dpi / 96
        let nominalWidth: Int32 = layout == .capsule ? 640 : 320
        let width = min(nominalWidth * dpi / 96, max(1, work.right - work.left - 2 * margin))
        let nominalHeight: Int32
        switch layout {
        case .capsule: nominalHeight = width * 96 / dpi < 500 ? 152 : 110
        case .corner: nominalHeight = 170
        default: nominalHeight = 52
        }
        let height = min(nominalHeight * dpi / 96, max(1, work.bottom - work.top - 2 * margin))
        let left = layout == .capsule
            ? work.left + (work.right - work.left - width) / 2
            : work.right - width - margin
        let top = layout == .capsule ? work.bottom - height - margin : work.top + margin
        return RECT(left: left, top: top, right: left + width, bottom: top + height)
    }

    private func buttons(in frame: RECT, scale: Int32, count: Int) -> [RECT] {
        guard count > 0 else { return [] }
        let gap = 8 * scale / 96
        let buttonHeight = 34 * scale / 96
        let columns = frame.right < 500 * scale / 96 ? min(count, 2) : count
        let rowCount = (count + columns - 1) / columns
        let width = min(148 * scale / 96,
                        max(1, (frame.right - gap * Int32(columns + 1)) / Int32(columns)))
        return (0..<count).map { index in
            let row = index / columns
            let inRow = min(columns, count - row * columns)
            let rowWidth = width * Int32(inRow) + gap * Int32(inRow - 1)
            let left = (frame.right - rowWidth) / 2 + Int32(index % columns) * (width + gap)
            let bottom = frame.bottom - 12 * scale / 96 - Int32(rowCount - row - 1) * (buttonHeight + gap)
            return RECT(left: left, top: bottom - buttonHeight, right: left + width, bottom: bottom)
        }
    }

    private func hit(_ window: HWND, at point: POINT) -> RestAction? {
        guard let content = content, panels.contains(where: { $0.window == window && $0.interactive }) else {
            return nil
        }
        var frame = RECT()
        GetClientRect(window, &frame)
        let areas = buttons(in: frame, scale: dpi(for: window), count: content.actions.count)
        return zip(areas, content.actions).first { area, _ in
            point.x >= area.left && point.x < area.right && point.y >= area.top && point.y < area.bottom
        }?.1.0
    }

    func beginPress(_ window: HWND, point: POINT, now: Double) {
        guard let action = hit(window, at: point) else { return }
        cancelPress()
        SetCapture(window)
        guard GetCapture() == window else { return }
        pressed = Press(window: window, action: action, started: now)
        if action == .escape {
            var tracking = TRACKMOUSEEVENT(cbSize: DWORD(MemoryLayout<TRACKMOUSEEVENT>.size),
                                           dwFlags: DWORD(TME_LEAVE), hwndTrack: window, dwHoverTime: 0)
            _ = TrackMouseEvent(&tracking)
            _ = SetTimer(window, Self.holdTimer, 33, nil)
            invalidateEscapeButton(window)
        }
    }

    func movePress(_ window: HWND, point: POINT) {
        guard pressed?.window == window, pressed?.action == .escape,
              hit(window, at: point) != .escape else { return }
        cancelPress()
    }

    func leavePress(_ window: HWND) {
        if pressed?.action == .escape { cancelPress(in: window) }
    }

    func endPress(_ window: HWND, point: POINT, now: Double) {
        guard let press = pressed, press.window == window, GetCapture() == window else {
            cancelPress(in: window)
            return
        }
        let action = hit(window, at: point)
        cancelPress()
        guard action == press.action else { return }
        if action != .escape { onAction?(press.action, 0) }
        else if let hold = content?.holdSeconds, now - press.started >= hold {
            onAction?(.escape, now - press.started)
        }
    }

    func checkPress(now: Double) {
        guard let press = pressed, press.action == .escape, let hold = content?.holdSeconds else { return }
        var cursor = POINT()
        let button = GetSystemMetrics(SM_SWAPBUTTON) == 0 ? VK_LBUTTON : VK_RBUTTON
        guard GetCapture() == press.window, GetAsyncKeyState(button) < 0, GetCursorPos(&cursor),
              ScreenToClient(press.window, &cursor),
              hit(press.window, at: cursor) == .escape
        else {
            cancelPress()
            return
        }
        let elapsed = now - press.started
        if elapsed >= hold {
            cancelPress()
            onAction?(.escape, elapsed)
        } else {
            pressed?.elapsed = elapsed
            invalidateEscapeButton(press.window)
        }
    }

    func cancelPress(in window: HWND? = nil) {
        guard let press = pressed, window == nil || window == press.window else { return }
        pressed = nil
        if press.action == .escape {
            _ = KillTimer(press.window, Self.holdTimer)
            invalidateEscapeButton(press.window)
        }
        if GetCapture() == press.window { ReleaseCapture() }
    }

    private func invalidateEscapeButton(_ window: HWND) {
        guard let content = content, let index = content.actions.firstIndex(where: { $0.0 == .escape }) else { return }
        var frame = RECT()
        GetClientRect(window, &frame)
        var area = buttons(in: frame, scale: dpi(for: window), count: content.actions.count)[index]
        InvalidateRect(window, &area, false)
    }

    func animateBackdrop(_ window: HWND) {
        guard content?.backgroundMotion == true, owns(window) else { return }
        InvalidateRect(window, nil, false)
    }

    func paint(_ window: HWND, now: Double) {
        var paint = PAINTSTRUCT()
        guard let context = BeginPaint(window, &paint) else { return }
        defer { EndPaint(window, &paint) }
        guard let panel = panels.first(where: { $0.window == window }), let content = content else { return }
        let dirty = paint.rcPaint
        let width = dirty.right - dirty.left
        let height = dirty.bottom - dirty.top
        guard width > 0, height > 0 else { return }
        // Compose the dirty rectangle offscreen so background motion never flashes over the controls.
        if let buffer = CreateCompatibleDC(context) {
            defer { DeleteDC(buffer) }
            if let bitmap = CreateCompatibleBitmap(context, width, height) {
                defer { DeleteObject(bitmap) }
                if let prior = SelectObject(buffer, bitmap) {
                    defer { SelectObject(buffer, prior) }
                    _ = SetViewportOrgEx(buffer, -dirty.left, -dirty.top, nil)
                    paintContent(content, panel: panel, in: buffer, now: now)
                    if BitBlt(context, dirty.left, dirty.top, width, height, buffer,
                              dirty.left, dirty.top, DWORD(SRCCOPY)) { return }
                }
            }
        }
        paintContent(content, panel: panel, in: context, now: now)
    }

    private func paintContent(_ content: RestContent, panel: Panel, in context: HDC, now: Double) {
        let window = panel.window
        var frame = RECT()
        GetClientRect(window, &frame)
        let dpi = dpi(for: window)
        let height = frame.bottom
        if content.layout != .full {
            paintCompactBackdrop(in: context, frame: frame)
        } else if !paintCustomBackdrop(content, in: context, frame: frame) {
            let style: BreakBackgroundStyle = content.backdrop == .customImage ? .dynamicSky : content.backdrop
            let zoom = content.backgroundMotion ? 1 + 0.014 * (1 - cos(now * Double.pi / 5)) : 1
            if !wallpaper.paint(style, in: context, frame: frame, zoom: zoom) {
                fillRect(context, frame, rgb(22, 29, 51))
            }
        }
        guard panel.interactive || content.layout == .blink else { return }
        SetBkMode(context, TRANSPARENT)
        let compact = content.layout != .full
        let flipClock = !compact && content.backdrop == .minimalFlipClock
        let titleSize: Int32 = compact ? 18 : (flipClock ? 58 : 45)
        let detailSize: Int32 = compact ? 15 : 24
        let top = compact ? 6 * dpi / 96 : height / 3
        let titleHeight = (titleSize + 8) * dpi / 96
        let detailHeight = (detailSize + 8) * dpi / 96
        if let expansion = content.breathExpansion {
            paintBreathRing(expansion, in: context, width: frame.right, availableHeight: top, dpi: dpi)
        }
        draw(flipClock ? content.detail : content.title, in: context,
             rect: RECT(left: 8, top: top, right: frame.right - 8, bottom: top + titleHeight),
             pointSize: titleSize * dpi / 96, color: content.urgent ? rgb(255, 211, 157) : rgb(255, 255, 255))
        draw(flipClock ? content.title : content.detail, in: context,
             rect: RECT(left: 8, top: top + titleHeight, right: frame.right - 8, bottom: top + titleHeight + detailHeight),
             pointSize: detailSize * dpi / 96, color: rgb(226, 235, 246))
        for (area, item) in zip(buttons(in: frame, scale: dpi, count: content.actions.count), content.actions) {
            fillRect(context, area, rgb(56, 72, 96))
            var label = item.1
            if item.0 == .escape, let hold = content.holdSeconds, let press = pressed,
               press.window == window, press.action == .escape {
                var progress = area
                progress.right = area.left + Int32(Double(area.right - area.left) * min(1, max(0, press.elapsed / hold)))
                fillRect(context, progress, rgb(32, 122, 113))
                let seconds = Int(min(359_999, max(0, (hold - press.elapsed).rounded(.up))))
                label = content.chineseLabels ? "还需 \(seconds) 秒" : "\(seconds)s remaining"
            }
            draw(label, in: context, rect: area, pointSize: 14 * dpi / 96, color: rgb(255, 255, 255))
        }
    }

    private func paintCompactBackdrop(in context: HDC, frame: RECT) {
        let hour = Calendar.current.component(.hour, from: Date())
        let (red, green, blue) = hour < 7 || hour >= 19 ? (22, 29, 51) : (32, 53, 74)
        for band in 0..<32 {
            let offset = 23 * band / 31
            let area = RECT(left: 0, top: frame.bottom * Int32(band) / 32,
                            right: frame.right, bottom: frame.bottom * Int32(band + 1) / 32)
            fillRect(context, area, rgb(red + offset, green + offset, blue + offset))
        }
    }

    private func paintBreathRing(_ expansion: Double, in context: HDC, width: Int32,
                                 availableHeight: Int32, dpi: Int32) {
        let centerX = width / 2
        let centerY = availableHeight / 2
        let maxRadius = min(centerX, centerY - 8 * dpi / 96, 60 * dpi / 96)
        guard maxRadius > 0,
              let brush = GetStockObject(Int32(NULL_BRUSH)),
              let pen = CreatePen(PS_SOLID, max(1, 2 * dpi / 96), rgb(131, 221, 207)) else { return }
        defer { DeleteObject(pen) }
        let oldPen = SelectObject(context, pen)
        let oldBrush = SelectObject(context, brush)
        let radius = max(1, Int32(Double(maxRadius) * (0.58 + 0.42 * expansion)))
        _ = Ellipse(context, centerX - radius, centerY - radius, centerX + radius, centerY + radius)
        if let oldBrush = oldBrush { SelectObject(context, oldBrush) }
        if let oldPen = oldPen { SelectObject(context, oldPen) }
    }

    private func paintCustomBackdrop(_ content: RestContent, in context: HDC, frame: RECT) -> Bool {
        guard content.backdrop == .customImage, let path = content.backdropPath else { return false }
        if backdropPath != path {
            releaseBackdrop()
            backdropPath = path
            backdropBitmap = wide(path) { filename in
                guard let bitmap = lumen_windows_load_backdrop(filename) else { return nil }
                return HBITMAP(bitPattern: Int(bitPattern: bitmap))
            }
        }
        guard let bitmap = backdropBitmap, let source = CreateCompatibleDC(context) else { return false }
        defer { DeleteDC(source) }
        var image = BITMAP()
        guard GetObjectW(bitmap, Int32(MemoryLayout<BITMAP>.size), &image) != 0,
              image.bmWidth > 0, image.bmHeight > 0, frame.right > 0, frame.bottom > 0,
              let previous = SelectObject(source, bitmap) else { return false }
        defer { SelectObject(source, previous) }
        let scale = max(Double(frame.right) / Double(image.bmWidth), Double(frame.bottom) / Double(image.bmHeight))
        let cropWidth = max(1, Int32(Double(frame.right) / scale))
        let cropHeight = max(1, Int32(Double(frame.bottom) / scale))
        _ = SetStretchBltMode(context, HALFTONE)
        return StretchBlt(context, 0, 0, frame.right, frame.bottom, source,
                          (image.bmWidth - cropWidth) / 2, (image.bmHeight - cropHeight) / 2,
                          cropWidth, cropHeight, DWORD(SRCCOPY))
    }

    private func releaseBackdrop() {
        if let bitmap = backdropBitmap { DeleteObject(bitmap) }
        backdropBitmap = nil
        backdropPath = nil
    }

    private func dpi(for window: HWND) -> Int32 { max(96, Int32(GetDpiForWindow(window))) }

    private func draw(_ text: String, in context: HDC, rect: RECT, pointSize: Int32, color: COLORREF) {
        var bounds = rect
        let font = wide("Segoe UI") {
            CreateFontW(-pointSize, 0, 0, 0, FW_NORMAL, 0, 0, 0, DWORD(DEFAULT_CHARSET),
                        0, 0, DWORD(CLEARTYPE_QUALITY), 0, $0)
        }
        let prior = font.flatMap { SelectObject(context, $0) }
        SetTextColor(context, color)
        _ = wide(text) {
            DrawTextW(context, $0, -1, &bounds, UINT(DT_CENTER | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS | DT_NOPREFIX))
        }
        if let prior = prior { SelectObject(context, prior) }
        if let font = font { DeleteObject(font) }
    }
}

func mousePoint(_ parameter: LPARAM) -> POINT {
    POINT(x: Int32(Int16(truncatingIfNeeded: parameter)),
          y: Int32(Int16(truncatingIfNeeded: parameter >> 16)))
}

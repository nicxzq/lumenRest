import Foundation
import LumenCore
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

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.layout == rhs.layout && lhs.title == rhs.title && lhs.detail == rhs.detail
            && lhs.urgent == rhs.urgent && lhs.holdSeconds == rhs.holdSeconds
            && lhs.backdrop == rhs.backdrop && lhs.backdropPath == rhs.backdropPath
            && lhs.breathExpansion == rhs.breathExpansion
            && lhs.actions.elementsEqual(rhs.actions) { $0.0 == $1.0 && $0.1 == $1.1 }
    }
}

private func rgb(_ red: Int, _ green: Int, _ blue: Int) -> COLORREF {
    COLORREF(red | (green << 8) | (blue << 16))
}

final class RestWindows {
    private struct Panel {
        let window: HWND
        var interactive: Bool
    }

    private var panels: [Panel] = []
    private var backdropPath: String?
    private var backdropBitmap: HBITMAP?
    private var content: RestContent?
    private var pressed: (window: HWND, action: RestAction, started: Double)?
    private let instance: HINSTANCE
    var onAction: ((RestAction, Double) -> Void)?

    init(instance: HINSTANCE) { self.instance = instance }

    var trayActions: [(RestAction, String)] {
        content?.actions.filter { $0.0 != .escape } ?? []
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
        content = next
        if needsWindows {
            createPanels(for: next.layout)
            for panel in panels {
                _ = SetWindowPos(panel.window, HWND(bitPattern: -1), 0, 0, 0, 0,
                                 UINT(SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_SHOWWINDOW))
            }
        }
        for panel in panels where panel.interactive || next.layout == .blink || backgroundChanged || needsWindows {
            InvalidateRect(panel.window, nil, 0)
        }
    }

    func close() {
        cancelPress()
        releaseBackdrop()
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
        pressed = (window, action, now)
        SetCapture(window)
    }

    func endPress(_ window: HWND, point: POINT) {
        guard let press = pressed, press.window == window else { return }
        let action = hit(window, at: point)
        cancelPress()
        if action == press.action && action != .escape { onAction?(press.action, 0) }
    }

    func checkPress(now: Double) {
        guard let press = pressed, press.action == .escape, let hold = content?.holdSeconds else { return }
        var cursor = POINT()
        guard GetAsyncKeyState(VK_LBUTTON) < 0, GetCursorPos(&cursor) != 0,
              ScreenToClient(press.window, &cursor) != 0,
              hit(press.window, at: cursor) == .escape
        else { cancelPress(); return }
        let elapsed = now - press.started
        if elapsed >= hold {
            cancelPress()
            onAction?(.escape, elapsed)
        }
    }

    func cancelPress() {
        guard let press = pressed else { return }
        pressed = nil
        if GetCapture() == press.window { ReleaseCapture() }
    }

    func paint(_ window: HWND) {
        var paint = PAINTSTRUCT()
        guard let context = BeginPaint(window, &paint) else { return }
        defer { EndPaint(window, &paint) }
        guard let panel = panels.first(where: { $0.window == window }), let content = content else { return }
        var frame = RECT()
        GetClientRect(window, &frame)
        let dpi = dpi(for: window)
        let height = frame.bottom
        if !paintCustomBackdrop(content, in: context, frame: frame) {
            paintBackdrop(content.backdrop, in: context, frame: frame)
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
            fill(context, area, rgb(71, 91, 118))
            draw(item.1, in: context, rect: area, pointSize: 14 * dpi / 96, color: rgb(255, 255, 255))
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
                          cropWidth, cropHeight, DWORD(SRCCOPY)) != 0
    }

    private func releaseBackdrop() {
        if let bitmap = backdropBitmap { DeleteObject(bitmap) }
        backdropBitmap = nil
        backdropPath = nil
    }

    private func paintBackdrop(_ style: BreakBackgroundStyle, in context: HDC, frame: RECT) {
        let width = frame.right
        let height = frame.bottom
        guard width > 0, height > 0 else { return }
        let hour = Calendar.current.component(.hour, from: Date())
        let night = hour < 7 || hour >= 19
        let palettes: ((Int, Int, Int), (Int, Int, Int))
        switch style {
        case .auroraWave: palettes = ((16, 25, 49), (29, 100, 101))
        case .starlightfield: palettes = ((10, 14, 32), (28, 39, 70))
        case .minimalFlipClock: palettes = ((16, 18, 21), (24, 27, 33))
        case .dynamicSky, .customImage:
            palettes = night ? ((22, 29, 51), (45, 52, 74)) : ((32, 53, 74), (55, 76, 97))
        }
        let (start, end) = palettes
        for band in 0..<32 {
            let index = Int32(band)
            let strip = RECT(left: 0, top: height * index / 32, right: width, bottom: height * (index + 1) / 32)
            let progress = style == .auroraWave ? 31 - abs(31 - band * 2) : band
            let color = rgb(start.0 + (end.0 - start.0) * progress / 31,
                            start.1 + (end.1 - start.1) * progress / 31,
                            start.2 + (end.2 - start.2) * progress / 31)
            fill(context, strip, color)
        }
        if style == .starlightfield {
            for star: Int32 in 0..<64 {
                let x = width * ((star * 137 + 21) % 997) / 997
                let y = height * ((star * 293 + 51) % 997) / 997
                let size: Int32 = star % 7 == 0 ? 2 : 1
                fill(context, RECT(left: x, top: y, right: x + size, bottom: y + size), rgb(164, 183, 218))
            }
        }
    }

    private func dpi(for window: HWND) -> Int32 { max(96, Int32(GetDpiForWindow(window))) }

    private func fill(_ context: HDC, _ area: RECT, _ color: COLORREF) {
        guard let brush = CreateSolidBrush(color) else { return }
        var rect = area
        FillRect(context, &rect, brush)
        DeleteObject(brush)
    }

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

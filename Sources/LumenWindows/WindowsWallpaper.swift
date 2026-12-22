import Foundation
import LumenCore
import WinSDK

func rgb(_ red: Int, _ green: Int, _ blue: Int) -> COLORREF {
    COLORREF(red | (green << 8) | (blue << 16))
}

func fillRect(_ context: HDC, _ area: RECT, _ color: COLORREF) {
    guard let brush = CreateSolidBrush(color) else { return }
    var rect = area
    FillRect(context, &rect, brush)
    DeleteObject(brush)
}

extension BreakBackgroundStyle {
    var supportsWindowsBackgroundMotion: Bool {
        self == .dynamicSky || self == .auroraWave || self == .starlightfield
    }
}

/// A small cached GDI scene shared by the settings preview and the rest overlay.
final class WindowsWallpaper {
    private static let width: Int32 = 640
    private static let height: Int32 = 360
    private var bitmap: HBITMAP?
    private var style: BreakBackgroundStyle?
    private var night = false

    deinit { clear() }

    func clear() {
        if let bitmap = bitmap { DeleteObject(bitmap) }
        bitmap = nil
    }

    @discardableResult
    func paint(_ style: BreakBackgroundStyle, in context: HDC, frame: RECT, zoom: Double = 1,
               date: Date = Date()) -> Bool {
        let width = frame.right - frame.left
        let height = frame.bottom - frame.top
        guard width > 0, height > 0, let source = CreateCompatibleDC(context) else { return false }
        defer { DeleteDC(source) }
        let hour = Calendar.current.component(.hour, from: date)
        let night = style == .dynamicSky && (hour < 7 || hour >= 19)
        if self.style != style || self.night != night { clear() }
        if bitmap == nil {
            bitmap = CreateCompatibleBitmap(context, Self.width, Self.height)
            guard let bitmap = bitmap, let prior = SelectObject(source, bitmap) else { clear(); return false }
            drawScene(style, night: night, in: source)
            SelectObject(source, prior)
            self.style = style
            self.night = night
        }
        guard let bitmap = bitmap, let prior = SelectObject(source, bitmap) else { return false }
        defer { SelectObject(source, prior) }
        let scale = max(Double(width) / Double(Self.width), Double(height) / Double(Self.height)) * zoom
        let cropWidth = max(1, Int32(Double(width) / scale))
        let cropHeight = max(1, Int32(Double(height) / scale))
        _ = SetStretchBltMode(context, HALFTONE)
        return StretchBlt(context, frame.left, frame.top, width, height, source,
                          (Self.width - cropWidth) / 2, (Self.height - cropHeight) / 2,
                          cropWidth, cropHeight, DWORD(SRCCOPY))
    }

    private typealias Color = (Int, Int, Int)

    private func mix(_ start: Color, _ end: Color, _ fraction: Double) -> COLORREF {
        func channel(_ a: Int, _ b: Int) -> Int { a + Int(Double(b - a) * fraction) }
        return rgb(channel(start.0, end.0), channel(start.1, end.1), channel(start.2, end.2))
    }

    private func drawScene(_ style: BreakBackgroundStyle, night: Bool, in context: HDC) {
        let palette: (Color, Color, Color)
        switch style {
        case .dynamicSky, .customImage:
            palette = night ? ((11, 19, 40), (30, 47, 76), (68, 83, 101))
                            : ((21, 50, 83), (54, 93, 122), (126, 129, 129))
        case .auroraWave: palette = ((9, 16, 34), (17, 33, 55), (32, 63, 78))
        case .starlightfield: palette = ((8, 13, 30), (26, 34, 65), (15, 25, 47))
        case .minimalFlipClock: palette = ((16, 18, 21), (20, 23, 27), (24, 27, 33))
        }
        for y in stride(from: Int32(0), to: Self.height, by: 2) {
            let t = Double(y) / Double(Self.height) * 2
            let color = t < 1 ? mix(palette.0, palette.1, t) : mix(palette.1, palette.2, t - 1)
            fillRect(context, RECT(left: 0, top: y, right: Self.width, bottom: y + 2), color)
        }
        switch style {
        case .dynamicSky, .customImage:
            if night { stars(in: context, count: 48) }
            ridge(in: context, base: 284, phase: 0.4, color: rgb(38, 60, 78))
            ridge(in: context, base: 315, phase: 2.6, color: rgb(24, 43, 60))
            ridge(in: context, base: 340, phase: 5.2, color: rgb(16, 31, 47))
        case .auroraWave:
            stars(in: context, count: 53)
            for band in 0..<30 {
                let top = wave(offset: band * 2)
                let bottom = wave(offset: band * 2 + 2)
                let glow = sin(.pi * Double(band) / 30)
                polygon(top + Array(bottom.reversed()), in: context,
                        color: mix((22, 51, 70), (59, 134, 119), glow))
            }
            ridge(in: context, base: 329, phase: 3.2, color: rgb(13, 25, 42))
        case .starlightfield:
            stars(in: context, count: 175)
        case .minimalFlipClock:
            break
        }
    }

    private func stars(in context: HDC, count: Int) {
        for index in 0..<count {
            let x = Int32((index * 137 + 21) % 997) * Self.width / 997
            let y = Int32((index * index * 73 + index * 293 + 51) % 991) * Self.height / 991
            let size: Int32 = index % 13 == 0 ? 3 : (index % 4 == 0 ? 2 : 1)
            let color = index % 13 == 0 ? rgb(195, 205, 222) : rgb(108, 130, 164)
            fillRect(context, RECT(left: x, top: y, right: x + size, bottom: y + size), color)
        }
    }

    private func wave(offset: Int) -> [POINT] {
        (0...64).map { index in
            let t = Double(index) / 64
            let y = 136 - 92 * t + 23 * sin(t * 8) + 17 * sin(t * 16)
            return POINT(x: Int32(index * 10), y: Int32(y + Double(offset) * (0.55 + 0.45 * t)))
        }
    }

    private func ridge(in context: HDC, base: Double, phase: Double, color: COLORREF) {
        var points = (0...64).map { index -> POINT in
            let t = Double(index) / 64
            let y = base + 21 * sin(t * 7 + phase) + 8 * sin(t * 19 + phase)
            return POINT(x: Int32(index * 10), y: min(Self.height, Int32(y)))
        }
        points.append(POINT(x: Self.width, y: Self.height))
        points.append(POINT(x: 0, y: Self.height))
        polygon(points, in: context, color: color)
    }

    private func polygon(_ points: [POINT], in context: HDC, color: COLORREF) {
        guard let pen = GetStockObject(Int32(NULL_PEN)), let brush = CreateSolidBrush(color) else { return }
        let oldPen = SelectObject(context, pen)
        let oldBrush = SelectObject(context, brush)
        _ = points.withUnsafeBufferPointer { Polygon(context, $0.baseAddress, Int32($0.count)) }
        if let oldBrush = oldBrush { SelectObject(context, oldBrush) }
        if let oldPen = oldPen { SelectObject(context, oldPen) }
        DeleteObject(brush)
    }
}

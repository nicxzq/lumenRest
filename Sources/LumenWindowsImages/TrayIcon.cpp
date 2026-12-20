#include "LumenWindowsImages.h"

#include <windows.h>
#include <algorithm>
#include <cmath>

extern "C" void *lumen_windows_create_tray_icon(double progress) {
    constexpr int side = 32;
    constexpr double tau = 6.283185307179586;
    BITMAPINFO info{};
    info.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
    info.bmiHeader.biWidth = side;
    info.bmiHeader.biHeight = -side;
    info.bmiHeader.biPlanes = 1;
    info.bmiHeader.biBitCount = 32;
    info.bmiHeader.biCompression = BI_RGB;
    void *storage = nullptr;
    HBITMAP color = CreateDIBSection(nullptr, &info, DIB_RGB_COLORS, &storage, nullptr, 0);
    if (!color) return nullptr;
    uint8_t maskBits[side * side / 8]{};
    HBITMAP mask = CreateBitmap(side, side, 1, 1, maskBits);
    if (!mask) {
        DeleteObject(color);
        return nullptr;
    }
    auto *pixels = static_cast<uint32_t *>(storage);
    for (int y = 0; y < side; ++y) {
        for (int x = 0; x < side; ++x) {
            const double dx = x + 0.5 - side / 2.0;
            const double dy = y + 0.5 - side / 2.0;
            const double distance = std::hypot(dx, dy);
            const double edge = std::clamp(14.0 - distance, 0.0, 1.0);
            const auto alpha = static_cast<uint32_t>(std::round(edge * 255));
            uint32_t red = 22, green = 42, blue = 63;
            if (distance >= 9.5) {
                double angle = std::atan2(dx, -dy);
                if (angle < 0) angle += tau;
                const bool lit = progress < 0 || angle <= progress * tau;
                red = lit ? 105 : 62;
                green = lit ? 221 : 96;
                blue = lit ? 200 : 123;
            } else if (progress < 0 && distance < 4) {
                red = 224; green = 244; blue = 237;
            }
            pixels[y * side + x] = (alpha << 24) | ((red * alpha / 255) << 16)
                | ((green * alpha / 255) << 8) | (blue * alpha / 255);
        }
    }
    ICONINFO iconInfo{};
    iconInfo.fIcon = TRUE;
    iconInfo.hbmColor = color;
    iconInfo.hbmMask = mask;
    HICON icon = CreateIconIndirect(&iconInfo);
    DeleteObject(mask);
    DeleteObject(color);
    return icon;
}

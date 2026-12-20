#include "LumenWindowsAudio.h"

#include <windows.h>

namespace {
bool hasCurrentUse(HKEY apps, ULONGLONG bootTime, ULONGLONG now) {
    for (DWORD index = 0; ; ++index) {
        wchar_t app[256]{};
        DWORD length = ARRAYSIZE(app);
        const LSTATUS result = RegEnumKeyExW(apps, index, app, &length, nullptr, nullptr, nullptr, nullptr);
        if (result == ERROR_MORE_DATA) continue;
        if (result != ERROR_SUCCESS) return false;

        ULONGLONG started = 0, stopped = 0;
        DWORD bytes = sizeof(started);
        if (RegGetValueW(apps, app, L"LastUsedTimeStart", RRF_RT_REG_QWORD, nullptr, &started, &bytes) != ERROR_SUCCESS ||
            bytes != sizeof(started) || started == 0 || started < bootTime || started > now) continue;

        bytes = sizeof(stopped);
        if (RegGetValueW(apps, app, L"LastUsedTimeStop", RRF_RT_REG_QWORD, nullptr, &stopped, &bytes) == ERROR_SUCCESS &&
            bytes == sizeof(stopped) && stopped == 0) return true;
    }
}
} // namespace

extern "C" bool lumen_windows_camera_is_active(void) {
    // ConsentStore is a best-effort Windows implementation detail. Read only
    // the active flag inferred from paired timestamps; retain no app identity.
    constexpr wchar_t cameraKey[] =
        L"Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\webcam";
    HKEY apps = nullptr;
    if (RegOpenKeyExW(HKEY_CURRENT_USER, cameraKey, 0, KEY_READ, &apps) != ERROR_SUCCESS) return false;

    FILETIME wallTime{};
    GetSystemTimeAsFileTime(&wallTime);
    const ULONGLONG now = (ULONGLONG{wallTime.dwHighDateTime} << 32) | wallTime.dwLowDateTime;
    const ULONGLONG elapsed = GetTickCount64() * 10'000;
    const ULONGLONG bootTime = elapsed <= now ? now - elapsed : 0;
    bool active = hasCurrentUse(apps, bootTime, now);
    if (!active) {
        HKEY desktop = nullptr;
        if (RegOpenKeyExW(apps, L"NonPackaged", 0, KEY_READ, &desktop) == ERROR_SUCCESS) {
            active = hasCurrentUse(desktop, bootTime, now);
            RegCloseKey(desktop);
        }
    }
    RegCloseKey(apps);
    return active;
}

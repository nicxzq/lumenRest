#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <winhttp.h>
#include <initializer_list>
#include "LumenWindowsLocation.h"

namespace {
struct InternetHandle {
    HINTERNET value;
    ~InternetHandle() { if (value) WinHttpCloseHandle(value); }
};

bool directConnectionConfigured() {
    for (const auto *key : {L"HTTP_PROXY", L"HTTPS_PROXY", L"ALL_PROXY"}) {
        if (GetEnvironmentVariableW(key, nullptr, 0) != 0) return false;
    }
    WINHTTP_CURRENT_USER_IE_PROXY_CONFIG user{};
    if (!WinHttpGetIEProxyConfigForCurrentUser(&user)) return false;
    const bool userProxy = user.fAutoDetect || user.lpszAutoConfigUrl || user.lpszProxy;
    GlobalFree(user.lpszAutoConfigUrl);
    GlobalFree(user.lpszProxy);
    GlobalFree(user.lpszProxyBypass);
    if (userProxy) return false;

    WINHTTP_PROXY_INFO machine{};
    if (!WinHttpGetDefaultProxyConfiguration(&machine)) return false;
    const bool direct = machine.dwAccessType == WINHTTP_ACCESS_TYPE_NO_PROXY && !machine.lpszProxy;
    GlobalFree(machine.lpszProxy);
    GlobalFree(machine.lpszProxyBypass);
    return direct;
}
}

int32_t lumen_windows_ip_location(uint8_t *bytes, uint32_t capacity) {
    if (!directConnectionConfigured()) return -1;
    InternetHandle session{WinHttpOpen(L"LumenRest/1.0", WINHTTP_ACCESS_TYPE_NO_PROXY,
                                       WINHTTP_NO_PROXY_NAME, WINHTTP_NO_PROXY_BYPASS, 0)};
    if (!session.value || !WinHttpSetTimeouts(session.value, 4000, 4000, 4000, 4000)) return 0;
    InternetHandle connection{WinHttpConnect(session.value, L"get.geojs.io", INTERNET_DEFAULT_HTTPS_PORT, 0)};
    if (!connection.value) return 0;
    InternetHandle request{WinHttpOpenRequest(connection.value, L"GET", L"/v1/ip/geo.json", nullptr,
                                              WINHTTP_NO_REFERER, WINHTTP_DEFAULT_ACCEPT_TYPES, WINHTTP_FLAG_SECURE)};
    DWORD disabled = WINHTTP_DISABLE_REDIRECTS | WINHTTP_DISABLE_COOKIES | WINHTTP_DISABLE_AUTHENTICATION;
    if (!request.value || !WinHttpSetOption(request.value, WINHTTP_OPTION_DISABLE_FEATURE, &disabled, sizeof(disabled))
        || !WinHttpSendRequest(request.value, WINHTTP_NO_ADDITIONAL_HEADERS, 0, WINHTTP_NO_REQUEST_DATA, 0, 0, 0)
        || !WinHttpReceiveResponse(request.value, nullptr)) return 0;

    DWORD status = 0, size = sizeof(status);
    if (!WinHttpQueryHeaders(request.value, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
                             WINHTTP_HEADER_NAME_BY_INDEX, &status, &size, WINHTTP_NO_HEADER_INDEX)
        || status != 200) return 0;

    uint32_t used = 0;
    const ULONGLONG started = GetTickCount64();
    while (used < capacity && GetTickCount64() - started < 8000) {
        DWORD received = 0;
        if (!WinHttpReadData(request.value, bytes + used, capacity - used, &received)) return 0;
        if (received == 0) return static_cast<int32_t>(used);
        used += received;
    }
    return 0;
}

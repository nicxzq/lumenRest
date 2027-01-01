#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <dwmapi.h>
#include <cstddef>
#include <cstring>
#include "LumenWindowsSystem.h"

namespace {
constexpr int pinEdit = 101;
thread_local HWND activeDialog = nullptr;

struct PinPrompt {
    const uint16_t *title;
    const uint16_t *prompt;
    uint16_t *output;
    HINSTANCE instance;
    bool chinese;
    bool smoke;
};

HWND control(HWND dialog, HINSTANCE instance, LPCWSTR type, LPCWSTR text, DWORD style, DWORD extended,
             int id, RECT bounds) {
    MapDialogRect(dialog, &bounds);
    return CreateWindowExW(extended, type, text, WS_CHILD | WS_VISIBLE | style,
                           bounds.left, bounds.top, bounds.right - bounds.left, bounds.bottom - bounds.top,
                           dialog, reinterpret_cast<HMENU>(static_cast<INT_PTR>(id)), instance, nullptr);
}

INT_PTR CALLBACK pinDialog(HWND dialog, UINT message, WPARAM command, LPARAM data) {
    switch (message) {
    case WM_INITDIALOG: {
        auto *prompt = reinterpret_cast<PinPrompt *>(data);
        SetWindowLongPtrW(dialog, DWLP_USER, data);
        SetWindowTextW(dialog, reinterpret_cast<LPCWSTR>(prompt->title));
        const auto instance = prompt->instance;
        HWND label = control(dialog, instance, L"STATIC", reinterpret_cast<LPCWSTR>(prompt->prompt),
                             SS_NOPREFIX, 0, -1, {10, 9, 210, 31});
        HWND edit = control(dialog, instance, L"EDIT", L"", WS_TABSTOP | ES_PASSWORD | ES_NUMBER | ES_AUTOHSCROLL,
                            WS_EX_CLIENTEDGE, pinEdit, {10, 34, 210, 49});
        const bool chinese = prompt->chinese;
        HWND ok = control(dialog, instance, L"BUTTON", chinese ? L"确定" : L"OK",
                          WS_TABSTOP | BS_DEFPUSHBUTTON, 0, IDOK, {100, 58, 151, 73});
        HWND cancel = control(dialog, instance, L"BUTTON", chinese ? L"取消" : L"Cancel",
                              WS_TABSTOP | BS_PUSHBUTTON, 0, IDCANCEL, {159, 58, 210, 73});
        if (!label || !edit || !ok || !cancel) {
            EndDialog(dialog, IDCANCEL);
            return TRUE;
        }
        SendMessageW(edit, EM_SETLIMITTEXT, 9, 0);
        SendMessageW(dialog, DM_SETDEFID, IDOK, 0);
        activeDialog = dialog;
        if (prompt->smoke) {
            SetWindowTextW(edit, L"1357");
            SendMessageW(dialog, WM_COMMAND, IDOK, 0);
            return TRUE;
        }
        SetFocus(edit);
        return FALSE;
    }
    case WM_COMMAND:
        if (LOWORD(command) == IDOK) {
            auto *prompt = reinterpret_cast<PinPrompt *>(GetWindowLongPtrW(dialog, DWLP_USER));
            wchar_t pin[9]{};
            if (GetWindowTextLengthW(GetDlgItem(dialog, pinEdit)) <= 8) {
                GetDlgItemTextW(dialog, pinEdit, pin, 9);
            }
            std::memcpy(prompt->output, pin, sizeof(pin));
            SecureZeroMemory(pin, sizeof(pin));
            EndDialog(dialog, IDOK);
            return TRUE;
        }
        if (LOWORD(command) != IDCANCEL) return FALSE;
        [[fallthrough]];
    case WM_CLOSE:
        EndDialog(dialog, IDCANCEL);
        return TRUE;
    case WM_DESTROY:
        if (activeDialog == dialog) activeDialog = nullptr;
        return FALSE;
    default:
        return FALSE;
    }
}

// Standard dialog template followed by empty menu, class, and title.
struct alignas(DWORD) PinTemplate {
    DLGTEMPLATE dialog;
    WORD menu, windowClass, title;
};
static_assert(offsetof(PinTemplate, menu) == 18, "unexpected dialog template layout");
bool showPinPrompt(void *owner, PinPrompt &content) {
    const PinTemplate layout{{WS_POPUP | WS_CAPTION | WS_SYSMENU | DS_MODALFRAME | DS_CENTER,
                              WS_EX_TOPMOST, 0, 0, 0, 220, 82}, 0, 0, 0};
    return DialogBoxIndirectParamW(content.instance, &layout.dialog, static_cast<HWND>(owner),
                                   pinDialog, reinterpret_cast<LPARAM>(&content)) == IDOK;
}
}

bool lumen_windows_prompt_pin(void *owner, const uint16_t *title, const uint16_t *prompt, uint16_t *output,
                              bool chinese) {
    PinPrompt content{title, prompt, output, GetModuleHandleW(nullptr), chinese, false};
    return showPinPrompt(owner, content);
}

bool lumen_windows_pin_smoke(void *owner) {
    uint16_t output[9]{};
    const uint16_t title[] = { 'P', 'I', 'N', 0 };
    PinPrompt content{title, title, output, GetModuleHandleW(nullptr), false, true};
    return showPinPrompt(owner, content) && output[0] == '1' && output[1] == '3'
        && output[2] == '5' && output[3] == '7' && output[4] == 0;
}

void lumen_windows_cancel_pin(void) {
    if (activeDialog) EndDialog(activeDialog, IDCANCEL);
}

bool lumen_windows_is_window_cloaked(void *window) {
    DWORD cloaked = 0;
    return SUCCEEDED(DwmGetWindowAttribute(static_cast<HWND>(window), DWMWA_CLOAKED,
                                          &cloaked, sizeof(cloaked))) && cloaked != 0;
}

bool lumen_windows_set_crash_restart(bool enabled) {
    return SUCCEEDED(enabled ? RegisterApplicationRestart(L"--crash-restarted",
                                                          RESTART_NO_PATCH | RESTART_NO_REBOOT | RESTART_NO_HANG)
                             : UnregisterApplicationRestart());
}

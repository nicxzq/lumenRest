import WinSDK

private var application: WindowsApp?

func registerWindowClass(_ name: String, instance: HINSTANCE, procedure: WNDPROC) -> Bool {
    wide(name) { name in
        var windowClass = WNDCLASSEXW()
        windowClass.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
        windowClass.lpfnWndProc = procedure
        windowClass.hInstance = instance
        windowClass.lpszClassName = name
        // IDC_ARROW is a MAKEINTRESOURCE pointer macro.
        windowClass.hCursor = LoadCursorW(nil, UnsafePointer<WCHAR>(bitPattern: 32512))
        return RegisterClassExW(&windowClass) != 0
    }
}

let trayProcedure: WNDPROC = { window, message, wParam, lParam in
    guard let app = application else { return DefWindowProcW(window, message, wParam, lParam) }
    if message == app.taskbarCreated && message != 0 {
        app.restoreTray()
        return 0
    }
    switch message {
    case trayMessage:
        app.trayEvent(wParam, lParam)
    case reopenMessage:
        app.reopen()
    case UInt32(WM_TIMER):
        app.tick()
    case UInt32(WM_INPUT):
        app.keyboard(lParam)
        return DefWindowProcW(window, message, wParam, lParam)
    case UInt32(WM_HOTKEY):
        if wParam == WPARAM(resetHotkey) { app.reset(suspendColor: true) }
    case UInt32(WM_DISPLAYCHANGE), UInt32(WM_SETTINGCHANGE):
        app.displayChanged()
    case UInt32(WM_POWERBROADCAST):
        switch wParam {
        case WPARAM(PBT_APMSUSPEND): app.lifecycle(sleeping: true)
        case WPARAM(PBT_APMRESUMEAUTOMATIC), WPARAM(PBT_APMRESUMESUSPEND):
            app.lifecycle(sleeping: false)
        default: break
        }
        return 1
    case UInt32(WM_WTSSESSION_CHANGE):
        // Session event constants from wtsapi32.h (see SessionNotifications).
        switch wParam {
        case 0x1, 0x3: app.lifecycle(disconnected: false) // console / remote connect
        case 0x2, 0x4: app.lifecycle(disconnected: true) // console / remote disconnect
        case 0x7: app.lifecycle(locked: true)
        case 0x8: app.lifecycle(locked: false)
        default: break
        }
    case UInt32(WM_QUERYENDSESSION):
        return 1
    case UInt32(WM_ENDSESSION):
        if wParam != 0 {
            app.stop()
            PostQuitMessage(0)
        }
    case UInt32(WM_CLOSE):
        PostQuitMessage(0)
    default:
        return DefWindowProcW(window, message, wParam, lParam)
    }
    return 0
}

let restProcedure: WNDPROC = { window, message, wParam, lParam in
    guard let app = application, let window = window else {
        return DefWindowProcW(window, message, wParam, lParam)
    }
    switch message {
    case UInt32(WM_MOUSEACTIVATE):
        return LRESULT(MA_NOACTIVATE)
    case UInt32(WM_DPICHANGED):
        if app.rest.owns(window) { app.displayChanged() }
    case UInt32(WM_PAINT):
        app.rest.paint(window, now: app.clock.monotonicSeconds)
    case UInt32(WM_LBUTTONDOWN):
        app.rest.beginPress(window, point: mousePoint(lParam), now: app.clock.monotonicSeconds)
    case UInt32(WM_LBUTTONUP):
        app.rest.endPress(window, point: mousePoint(lParam), now: app.clock.monotonicSeconds)
    case UInt32(WM_MOUSEMOVE):
        app.rest.movePress(window, point: mousePoint(lParam))
    case UInt32(WM_MOUSELEAVE):
        app.rest.leavePress(window)
    case UInt32(WM_CAPTURECHANGED), UInt32(WM_CANCELMODE):
        app.rest.cancelPress(in: window)
    case UInt32(WM_TIMER):
        if wParam == RestWindows.holdTimer { app.rest.checkPress(now: app.clock.monotonicSeconds) }
        else if wParam == RestWindows.wallpaperTimer { app.rest.animateBackdrop(window) }
    case UInt32(WM_CLOSE):
        // The coordinator owns the lifetime of rest windows.
        break
    default:
        return DefWindowProcW(window, message, wParam, lParam)
    }
    return 0
}

private func startupFailure() {
    _ = wide("LumenRest could not start.") { message in
        wide("LumenRest") { title in MessageBoxW(nil, message, title, UINT(MB_OK | MB_ICONERROR)) }
    }
}

private func run() {
    let launchSmoke = CommandLine.arguments.contains("--launch-smoke")
    // DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2 is a pointer macro in winuser.h.
    _ = SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT(bitPattern: -4))
    guard let instance = GetModuleHandleW(nil),
          let mutex = wide(launchSmoke ? "Local\\LumenRest.Windows.Smoke" : "Local\\LumenRest.Windows.Tray",
                           { CreateMutexW(nil, false, $0) })
    else {
        if launchSmoke { ExitProcess(1) }
        startupFailure()
        return
    }
    let alreadyRunning = GetLastError() == DWORD(ERROR_ALREADY_EXISTS)
    defer { CloseHandle(mutex) }
    guard !alreadyRunning else {
        if launchSmoke { ExitProcess(1) }
        for _ in 0..<20 {
            if let window = wide(trayWindowClass, { FindWindowW($0, nil) }) {
                var processID: DWORD = 0
                GetWindowThreadProcessId(window, &processID)
                if processID != 0 { _ = AllowSetForegroundWindow(processID) }
                _ = PostMessageW(window, reopenMessage, 0, 0)
                break
            }
            Sleep(25)
        }
        return
    }

    let app = WindowsApp(instance: instance, launchSmoke: launchSmoke)
    application = app
    defer {
        app.stop()
        application = nil
    }
    let started = app.start()
    if launchSmoke {
        app.stop()
        ExitProcess(started ? 0 : 1)
    }
    guard started else { startupFailure(); return }

    var message = MSG()
    while GetMessageW(&message, nil, 0, 0) {
        if app.processPreferencesMessage(&message) { continue }
        TranslateMessage(&message)
        DispatchMessageW(&message)
    }
}

run()

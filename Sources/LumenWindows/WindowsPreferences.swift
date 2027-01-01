import Foundation
import LumenCore
import WinSDK

private let preferencesClass = "LumenRest.Preferences"
private let preferencesStyle = DWORD(WS_CAPTION | WS_SYSMENU | WS_CLIPCHILDREN)
private let preferencesExtendedStyle = DWORD(WS_EX_CONTROLPARENT | WS_EX_DLGMODALFRAME)
// The dialog manager sends DM_GETDEFID and DM_SETDEFID to the settings window.
private let getDefaultButton = UINT(WM_USER)
private let setDefaultButton = UINT(WM_USER) + 1

private let preferencesProcedure: WNDPROC = { window, message, wParam, lParam in
    if let window = window,
       let pointer = UnsafeRawPointer(bitPattern: Int(GetWindowLongPtrW(window, GWLP_USERDATA))) {
        let preferences = Unmanaged<WindowsPreferences>.fromOpaque(pointer).takeUnretainedValue()
        if let result = preferences.receive(window, message, wParam, lParam) { return result }
    }
    return DefWindowProcW(window, message, wParam, lParam)
}

/// Retain one instance in the app and call its methods on the Win32 message thread.
final class WindowsPreferences {
    private enum Page: Int, CaseIterable {
        case rhythm, reminders, breakPolicy, eyeShield, wakeUp, timed, exclusions, general, solar, protection
    }

    private enum Command: Int32 {
        case solarInput = 104, solarIP = 105, pin = 106, confirmPin = 107, parentLock = 108, crashRestart = 109
        case save = 1, cancel = 2, sidebar = 100, back = 101, wallpaperPreview = 102, wallpaperMotion = 103
    }

    private struct FieldError: Error {
        let message: String
    }

    private struct Field {
        let control: HWND
        let requiredChoice: Int?
        let read: (inout LumenSettings) throws -> Void
    }

    private let instance: HINSTANCE
    private let setupPages: [Page] = [.rhythm, .eyeShield, .general]
    private var setupStep: Int?
    private var registered = false
    private var window: HWND?
    private var font: HFONT?
    private var dpi: Int32 = 96
    private var contentWidth: Int32 = 0
    private var row: Int32 = 0
    private var rowHeight: Int32 = 0
    private var currentPage: Page = .rhythm
    private var sidebar: HWND?
    private var solarSourceLabel: HWND?
    private var solarSource = ""
    private var setupHeading: HWND?
    private let wallpaper = WindowsWallpaper()
    private var backdropChoice: HWND?
    private var backdropPreview: HWND?
    private var backdropStyles: [BreakBackgroundStyle] = []
    private var firstChoice: HWND?
    private var controls: [HWND] = []
    private var fields: [Field] = []
    private var creatingControlsFailed = false
    private var draft = LumenSettings()
    private var manualColor = (kelvin: 6500, brightness: 1.0)
    private var language: ResolvedLanguage = .en
    private var onSave: ((LumenSettings) throws -> Void)?

    init(instance: HINSTANCE) {
        self.instance = instance
    }

    deinit {
        if let window = window {
            SetWindowLongPtrW(window, GWLP_USERDATA, 0)
            DestroyWindow(window)
        }
        if let font = font { DeleteObject(font) }
    }

    var isOpen: Bool { window != nil }

    /// A second call raises the current window and preserves unsaved edits.
    /// The callback commits settings and applies app-owned side effects, or throws to keep editing.
    @discardableResult
    func show(settings: LumenSettings, owner: HWND? = nil, guidedSetup: Bool = false,
              visible: Bool = true,
              onSave: @escaping (LumenSettings) throws -> Void) -> Bool {
        if let window = window {
            SetForegroundWindow(window)
            return true
        }
        if !registered {
            registered = registerWindowClass(preferencesClass, instance: instance, procedure: preferencesProcedure)
        }
        guard registered else { return false }

        var cursor = POINT()
        _ = GetCursorPos(&cursor)
        let work = displayBounds(MonitorFromPoint(cursor, DWORD(MONITOR_DEFAULTTONEAREST)))?.workArea
        draft = settings
        language = settings.language.resolved()
        setupStep = guidedSetup ? 0 : nil
        currentPage = .rhythm
        var config = settings.eyeShieldConfig
        config.isEnabled = true
        config.darkRoomCouplingEnabled = false
        let reading = EyeShieldModel(config: config).evaluate(at: Date(), calendar: .current)
        manualColor = (reading.kelvin, reading.brightness)
        self.onSave = onSave

        window = wide(preferencesClass) { name in
            wide(guidedSetup ? tr("Set up LumenRest", "开始设置 LumenRest") :
                tr("LumenRest Settings", "LumenRest 设置")) { title in
                CreateWindowExW(preferencesExtendedStyle, name, title, preferencesStyle,
                                work?.left ?? cursor.x, work?.top ?? cursor.y, 1, 1,
                                owner, nil, instance, nil)
            }
        }
        guard let window = window else {
            self.onSave = nil
            return false
        }
        SetWindowLongPtrW(window, GWLP_USERDATA, LONG_PTR(Int(bitPattern: Unmanaged.passUnretained(self).toOpaque())))
        dpi = max(96, Int32(GetDpiForWindow(window)))
        frameWindow(window, work: work, origin: nil)
        updateFont()
        guard buildPage() else { close(); return false }
        guard visible else { return true }
        ShowWindow(window, SW_SHOWNORMAL)
        SetForegroundWindow(window)
        if guidedSetup, let first = GetNextDlgTabItem(window, nil, false) {
            SetFocus(first)
        } else if let sidebar = sidebar {
            SetFocus(sidebar)
        }
        return true
    }

    func runSmoke(owner: HWND) -> Bool {
        defer { close() }
        var defaults = LumenSettings()
        defaults.customBreakImageFilename = "wallpaper-00000000-0000-0000-0000-000000000001"
        var saved: LumenSettings?
        guard show(settings: defaults, owner: owner, guidedSetup: true, visible: false,
                   onSave: { saved = $0 }), let guided = window else { return false }
        for action in [Command.save, .back, .save, .save, .save] {
            _ = SendMessageW(guided, UINT(WM_COMMAND), WPARAM(action.rawValue), 0)
        }
        guard saved?.hasCompletedOnboarding == true, !isOpen,
              show(settings: defaults, owner: owner, visible: false, onSave: { saved = $0 }),
              let detailed = window, let sidebar = sidebar else { return false }
        saved = nil
        guard SendMessageW(sidebar, UINT(LB_GETCOUNT), 0, 0) == LRESULT(Page.allCases.count) else { return false }
        func navigate(_ page: Page) -> Bool {
            _ = SendMessageW(sidebar, UINT(LB_SETCURSEL), WPARAM(page.rawValue), 0)
            let command = WPARAM(Command.sidebar.rawValue) | (WPARAM(LBN_SELCHANGE) << 16)
            _ = SendMessageW(detailed, UINT(WM_COMMAND), command, LPARAM(Int(bitPattern: sidebar)))
            return self.sidebar == sidebar && currentPage == page
        }
        for page in Page.allCases.dropFirst() {
            guard navigate(page) else { return false }
        }
        guard navigate(.solar), let location = GetDlgItem(detailed, Command.solarInput.rawValue),
              let ip = GetDlgItem(detailed, Command.solarIP.rawValue) else { return false }
        _ = wide("Hong Kong") { SetWindowTextW(location, $0) }
        _ = SendMessageW(ip, UINT(BM_SETCHECK), WPARAM(BST_CHECKED), 0)
        guard navigate(.protection),
              let pin = GetDlgItem(detailed, Command.pin.rawValue),
              let confirm = GetDlgItem(detailed, Command.confirmPin.rawValue),
              let parentLock = GetDlgItem(detailed, Command.parentLock.rawValue),
              let restart = GetDlgItem(detailed, Command.crashRestart.rawValue) else { return false }
        _ = wide("1357") { SetWindowTextW(pin, $0) && SetWindowTextW(confirm, $0) }
        _ = SendMessageW(parentLock, UINT(BM_SETCHECK), WPARAM(BST_CHECKED), 0)
        _ = SendMessageW(restart, UINT(BM_SETCHECK), WPARAM(BST_CHECKED), 0)
        guard navigate(.general), let choice = backdropChoice, let preview = backdropPreview,
              let motion = GetDlgItem(detailed, Command.wallpaperMotion.rawValue),
              let context = GetDC(preview) else { return false }
        let paints = smokeWallpapers(choice: choice, preview: preview, context: context)
        _ = ReleaseDC(preview, context)
        guard paints else { return false }
        _ = SendMessageW(choice, UINT(CB_SETCURSEL), WPARAM(1), 0)
        _ = SendMessageW(motion, UINT(BM_SETCHECK), WPARAM(BST_UNCHECKED), 0)
        guard navigate(.rhythm), navigate(.general), let restored = backdropChoice,
              selection(restored) == 1, saved == nil else { return false }
        _ = SendMessageW(detailed, UINT(WM_COMMAND), WPARAM(Command.save.rawValue), 0)
        guard !isOpen, saved?.breakBackgroundStyle == .auroraWave, saved?.windowsBreakBackgroundMotionEnabled == false,
              saved?.customBreakImageFilename == defaults.customBreakImageFilename,
              saved?.solarCoordinates == SolarSchedule.lookupBuiltInCity("Hong Kong", language: defaults.language.resolved()),
              saved?.windowsSolarIPFallbackEnabled == true, saved?.windowsCrashRestartEnabled == true,
              saved?.parentLock.isEnabled == true, saved?.parentLock.verifyPin("1357") == true else { return false }
        saved = nil
        guard show(settings: defaults, owner: owner, visible: false, onSave: { saved = $0 }),
              let canceled = window else { return false }
        _ = SendMessageW(canceled, UINT(WM_COMMAND), WPARAM(Command.cancel.rawValue), 0)
        return saved == nil && !isOpen
    }

    private func smokeWallpapers(choice: HWND, preview: HWND, context: HDC) -> Bool {
        var frame = RECT()
        GetClientRect(preview, &frame)
        guard let buffer = CreateCompatibleDC(context) else { return false }
        defer { DeleteDC(buffer) }
        guard let bitmap = CreateCompatibleBitmap(context, frame.right, frame.bottom) else { return false }
        defer { DeleteObject(bitmap) }
        guard let prior = SelectObject(buffer, bitmap) else { return false }
        defer { SelectObject(buffer, prior) }
        for index in 0..<3 {
            _ = SendMessageW(choice, UINT(CB_SETCURSEL), WPARAM(index), 0)
            guard paintWallpaperPreview(in: buffer, frame: frame) else { return false }
        }
        return true
    }

    func close() {
        if let window = window { DestroyWindow(window) }
    }

    /// Call before TranslateMessage/DispatchMessage in the app's message loop.
    /// Win32 supplies Tab/Shift-Tab, default-button Enter and Escape handling.
    func processMessage(_ message: inout MSG) -> Bool {
        guard let window = window, let target = message.hwnd,
              target == window || IsChild(window, target) else { return false }
        return IsDialogMessageW(window, &message)
    }

    fileprivate func receive(_ window: HWND, _ message: UINT, _ wParam: WPARAM, _ lParam: LPARAM) -> LRESULT? {
        switch message {
        case UINT(WM_ERASEBKGND):
            var rect = RECT()
            GetClientRect(window, &rect)
            FillRect(HDC(bitPattern: Int(truncatingIfNeeded: wParam)), &rect, GetSysColorBrush(Int32(COLOR_BTNFACE)))
            return 1
        case UINT(WM_CLOSE):
            close()
        case UINT(WM_NCDESTROY):
            SetWindowLongPtrW(window, GWLP_USERDATA, 0)
            self.window = nil
            controls.removeAll()
            placements.removeAll()
            fields.removeAll()
            sidebar = nil
            solarSourceLabel = nil
            solarSource = ""
            setupHeading = nil
            backdropChoice = nil
            backdropPreview = nil
            backdropStyles.removeAll()
            wallpaper.clear()
            firstChoice = nil
            onSave = nil
            if let font = font { DeleteObject(font) }
            font = nil
            return nil
        case UINT(WM_DPICHANGED):
            guard let suggested = UnsafePointer<RECT>(bitPattern: Int(lParam))?.pointee else { return nil }
            dpi = max(96, Int32(wParam & 0xFFFF))
            var rect = suggested
            let work = displayBounds(MonitorFromRect(&rect, DWORD(MONITOR_DEFAULTTONEAREST)))?.workArea
            frameWindow(window, work: work, origin: POINT(x: rect.left, y: rect.top))
            relayout()
            updateFont()
        case getDefaultButton:
            return LRESULT((UInt32(DC_HASDEFID) << 16) | UInt32(Command.save.rawValue))
        case setDefaultButton:
            return 1
        case UINT(WM_DRAWITEM):
            guard let item = UnsafePointer<DRAWITEMSTRUCT>(bitPattern: Int(lParam))?.pointee,
                  item.CtlID == UINT(Command.wallpaperPreview.rawValue), let context = item.hDC else { return nil }
            if !paintWallpaperPreview(in: context, frame: item.rcItem) {
                var frame = item.rcItem
                FillRect(context, &frame, GetSysColorBrush(Int32(COLOR_BTNFACE)))
            }
            return 1
        case UINT(WM_COMMAND):
            let id = Int32(wParam & 0xFFFF)
            let notification = Int32((wParam >> 16) & 0xFFFF)
            if id == Command.cancel.rawValue { close() }
            else if id == Command.save.rawValue { save() }
            else if id == Command.back.rawValue, let step = setupStep, step > 0 { moveSetup(to: step - 1) }
            else if id == Command.sidebar.rawValue, notification == Int32(LBN_SELCHANGE) {
                selectPage()
            } else if notification == Int32(CBN_SELCHANGE) {
                refreshEnabledFields()
                if let preview = backdropPreview { InvalidateRect(preview, nil, true) }
            }
        default:
            return nil
        }
        return 0
    }

    private func tr(_ en: String, _ zh: String) -> String { language == .zhHans ? zh : en }

    private func scaled(_ units: Int32) -> Int32 { MulDiv(units, dpi, 96) }

    private func frameWindow(_ window: HWND, work: RECT?, origin: POINT?) {
        var rect = RECT(left: 0, top: 0, right: scaled(setupStep == nil ? 752 : 552), bottom: scaled(382))
        AdjustWindowRectExForDpi(&rect, preferencesStyle, false, preferencesExtendedStyle, UINT(dpi))
        var width = rect.right - rect.left
        var height = rect.bottom - rect.top
        var x = origin?.x ?? 0
        var y = origin?.y ?? 0
        if let work = work {
            width = min(width, work.right - work.left)
            height = min(height, work.bottom - work.top)
            x = min(max(origin?.x ?? (work.left + (work.right - work.left - width) / 2), work.left), work.right - width)
            y = min(max(origin?.y ?? (work.top + (work.bottom - work.top - height) / 2), work.top), work.bottom - height)
        }
        SetWindowPos(window, nil, x, y, width, height, UINT(SWP_NOZORDER | SWP_NOACTIVATE))
    }

    private struct Placement {
        let control: HWND
        let x: Int32
        let y: Int32
        let width: Int32
        let height: Int32
    }

    private var placements: [Placement] = []

    private func relayout() {
        guard let window = window else { return }
        var client = RECT()
        GetClientRect(window, &client)
        contentWidth = MulDiv(client.right, 96, dpi)
        let height = MulDiv(client.bottom, 96, dpi)
        let sidebarWidth = sidebar == nil ? 0 : min(194, max(108, contentWidth / 4))
        let contentTop: Int32 = setupStep == nil ? 16 : 48
        rowHeight = min(35, max(26, (height - contentTop - 43) / 8))
        for item in placements {
            if item.control == sidebar {
                MoveWindow(item.control, scaled(12), scaled(12), scaled(sidebarWidth - 20),
                           scaled(max(1, height - 24)), true)
                continue
            }
            let y: Int32
            if item.control == setupHeading { y = 12 }
            else if item.y < 0 { y = height + item.y }
            else { y = contentTop + item.y * rowHeight }
            let x = item.x < 0 ? contentWidth + item.x : sidebarWidth + item.x
            let width = item.width <= 0 ? contentWidth - x + item.width : min(item.width, contentWidth - x - 12)
            let itemHeight = item.control == backdropPreview ? min(item.height, 2 * rowHeight - 3) : item.height
            MoveWindow(item.control, scaled(x), scaled(y), scaled(max(1, width)), scaled(itemHeight), true)
        }
        InvalidateRect(window, nil, true)
    }

    private func updateFont() {
        let newFont = wide("Segoe UI") {
            CreateFontW(-scaled(13), 0, 0, 0, FW_NORMAL, 0, 0, 0, DWORD(DEFAULT_CHARSET),
                        0, 0, DWORD(CLEARTYPE_QUALITY), 0, $0)
        }
        let old = font
        font = newFont
        for control in controls {
            SendMessageW(control, UINT(WM_SETFONT), WPARAM(UInt(bitPattern: newFont)), 1)
        }
        if let old = old { DeleteObject(old) }
    }

    private func create(_ type: String, _ title: String, _ style: DWORD,
                        x: Int32, y: Int32, width: Int32, height: Int32,
                        id: Int32? = nil, extended: DWORD = 0) -> HWND? {
        guard let window = window else { return nil }
        let control = wide(type) { name in
            wide(title) { title in
                CreateWindowExW(extended, name, title, DWORD(WS_CHILD | WS_VISIBLE) | style,
                                0, 0, 1, 1, window, HMENU(bitPattern: Int(id ?? (200 + Int32(controls.count)))),
                                instance, nil)
            }
        }
        guard let control = control else { creatingControlsFailed = true; return nil }
        controls.append(control)
        placements.append(Placement(control: control, x: x, y: y, width: width, height: height))
        SendMessageW(control, UINT(WM_SETFONT), WPARAM(UInt(bitPattern: font)), 1)
        return control
    }

    private func buildPage() -> Bool {
        solarSourceLabel = nil
        let old = controls.filter { $0 != sidebar }
        controls.removeAll { $0 != sidebar }
        placements.removeAll { $0.control != sidebar }
        fields.removeAll()
        firstChoice = nil
        setupHeading = nil
        backdropChoice = nil
        backdropPreview = nil
        backdropStyles.removeAll()
        for control in old { DestroyWindow(control) }
        row = 0
        creatingControlsFailed = false

        if let step = setupStep {
            let titles = [tr("Choose a focus rhythm", "选择专注节律"),
                          tr("Set the eye shield", "设置护眼滤镜"),
                          tr("Review general preferences", "确认常规偏好")]
            setupHeading = create("STATIC", "\(step + 1)/\(setupPages.count)  \(titles[step])", DWORD(SS_NOPREFIX),
                                  x: 16, y: 0, width: -16, height: 24)
        } else if sidebar == nil {
            guard let control = create("LISTBOX", "", DWORD(WS_TABSTOP | WS_VSCROLL | LBS_NOTIFY | LBS_NOINTEGRALHEIGHT),
                                       x: 0, y: 0, width: 0, height: 0, id: Command.sidebar.rawValue,
                                       extended: DWORD(WS_EX_CLIENTEDGE)) else { return false }
            sidebar = control
            let names = [tr("Focus rhythm", "专注节律"), tr("Blink and idle", "眨眼与离席"),
                         tr("Break policy", "休息策略"), tr("Eye shield", "护眼滤镜"),
                         tr("Wake-up schedule", "起床时间计划"), tr("Timed and solar", "定时与日出日落"),
                         tr("App exclusions", "应用白名单"), tr("Display and general", "显示与常规"),
                         tr("Solar location", "日出日落位置"), tr("Parent PIN and recovery", "家长 PIN 与恢复")]
            for name in names {
                let result = wide(name) { SendMessageW(control, UINT(LB_ADDSTRING), 0, LPARAM(Int(bitPattern: $0))) }
                if result < 0 { return false }
            }
            _ = SendMessageW(control, UINT(LB_SETCURSEL), WPARAM(currentPage.rawValue), 0)
        }
        switch currentPage {
        case .rhythm: rhythmPage()
        case .reminders: remindersPage()
        case .breakPolicy: breakPolicyPage()
        case .eyeShield: eyeShieldPage()
        case .wakeUp: wakeUpPage()
        case .timed: timedPage()
        case .exclusions: exclusionsPage()
        case .general: generalPage()
        case .solar: solarPage()
        case .protection: protectionPage()
        }
        if let step = setupStep, step > 0 {
            _ = create("BUTTON", tr("Back", "上一步"), DWORD(WS_TABSTOP | BS_PUSHBUTTON),
                       x: 16, y: -42, width: 86, height: 28, id: Command.back.rawValue)
        }
        let primaryLabel = setupStep.map { $0 + 1 < setupPages.count ? tr("Next", "下一步") :
            tr("Finish", "完成") } ?? tr("Save", "保存")
        _ = create("BUTTON", primaryLabel, DWORD(WS_TABSTOP | BS_DEFPUSHBUTTON),
                   x: -198, y: -42, width: 86, height: 28, id: Command.save.rawValue)
        _ = create("BUTTON", tr("Cancel", "取消"), DWORD(WS_TABSTOP | BS_PUSHBUTTON),
                   x: -102, y: -42, width: 86, height: 28, id: Command.cancel.rawValue)
        relayout()
        refreshEnabledFields()
        return !creatingControlsFailed
    }

    private func combo(_ items: [String], selected: Int, x: Int32, y: Int32) -> HWND? {
        guard let control = create("COMBOBOX", "", DWORD(WS_TABSTOP | WS_VSCROLL | CBS_DROPDOWNLIST),
                                   x: x, y: y, width: -16, height: 240) else { return nil }
        for item in items {
            let result = wide(item) {
                SendMessageW(control, UINT(CB_ADDSTRING), 0, LPARAM(Int(bitPattern: $0)))
            }
            if result < 0 { creatingControlsFailed = true }
        }
        SendMessageW(control, UINT(CB_SETCURSEL), WPARAM(selected), 0)
        return control
    }

    private func selection(_ control: HWND) -> Int {
        Int(SendMessageW(control, UINT(CB_GETCURSEL), 0, 0))
    }

    private func refreshEnabledFields() {
        guard let choice = firstChoice else { return }
        let selected = selection(choice)
        for field in fields {
            if let required = field.requiredChoice {
                EnableWindow(field.control, selected == required)
            }
        }
    }

    private func collect() -> LumenSettings? {
        var next = draft
        for field in fields where IsWindowEnabled(field.control) {
            do { try field.read(&next) }
            catch {
                showError((error as? FieldError)?.message ?? error.localizedDescription)
                SetFocus(field.control)
                return nil
            }
        }
        return next
    }

    private func selectPage() {
        guard let sidebar = sidebar,
              let page = Page(rawValue: Int(SendMessageW(sidebar, UINT(LB_GETCURSEL), 0, 0))),
              page != currentPage else { return }
        guard let next = collect() else {
            SendMessageW(sidebar, UINT(LB_SETCURSEL), WPARAM(currentPage.rawValue), 0)
            return
        }
        draft = next
        currentPage = page
        if !buildPage() {
            showError(tr("Could not open the settings page.", "无法打开设置页面。"))
            close()
        }
    }

    private func save() {
        if let step = setupStep, step + 1 < setupPages.count {
            moveSetup(to: step + 1)
            return
        }
        guard var next = collect(), let onSave = onSave else { return }
        if setupStep != nil { next.hasCompletedOnboarding = true }
        do {
            try onSave(next)
            close()
        } catch {
            showError(error.localizedDescription)
        }
    }

    private func moveSetup(to step: Int) {
        guard let next = collect() else { return }
        draft = next
        setupStep = step
        currentPage = setupPages[step]
        if !buildPage() {
            showError(tr("Could not open the setup step.", "无法打开引导步骤。"))
            close()
        } else if let window = window, let first = GetNextDlgTabItem(window, nil, false) {
            SetFocus(first)
        }
    }

    private func showError(_ message: String) {
        _ = wide(message) { text in
            wide(tr("LumenRest Settings", "LumenRest 设置")) {
                MessageBoxW(window, text, $0, UINT(MB_OK | MB_ICONWARNING))
            }
        }
    }

    private func label(_ title: String, x: Int32 = 16, y: Int32, width: Int32 = 232, height: Int32 = 24) {
        _ = create("STATIC", title, DWORD(SS_NOPREFIX), x: x, y: y, width: width, height: height)
    }

    private func note(_ title: String) {
        label(title, y: row, width: -16, height: 32)
        row += 1
    }

    private func toggle(_ title: String, _ key: WritableKeyPath<LumenSettings, Bool>, id: Command? = nil) {
        defer { row += 1 }
        guard let control = create("BUTTON", title, DWORD(WS_TABSTOP | BS_AUTOCHECKBOX),
                                   x: 16, y: row, width: -16, height: 25, id: id?.rawValue) else { return }
        SendMessageW(control, UINT(BM_SETCHECK), WPARAM(draft[keyPath: key] ? BST_CHECKED : BST_UNCHECKED), 0)
        fields.append(Field(control: control, requiredChoice: nil) { next in
            next[keyPath: key] = SendMessageW(control, UINT(BM_GETCHECK), 0, 0) == LRESULT(BST_CHECKED)
        })
    }

    @discardableResult
    private func choice(_ title: String, _ items: [String], selected: Int,
                        apply: @escaping (inout LumenSettings, Int) -> Void) -> HWND? {
        defer { row += 1 }
        label(title, y: row)
        guard let control = combo(items, selected: selected, x: 250, y: row) else { return nil }
        if firstChoice == nil { firstChoice = control }
        fields.append(Field(control: control, requiredChoice: nil) { [unowned self] next in
            let index = self.selection(control)
            if items.indices.contains(index), index != selected { apply(&next, index) }
        })
        return control
    }

    private func edit(_ title: String, initial: String, rows: Int32 = 1, requiredChoice: Int? = nil,
                      id: Command? = nil,
                      apply: @escaping (inout LumenSettings, String) throws -> Void) {
        let multiline = rows > 1
        defer { row += rows }
        let labelWidth: Int32 = multiline ? -16 : 232
        label(title, y: row, width: labelWidth)
        let style = multiline ? DWORD(ES_MULTILINE | ES_AUTOVSCROLL | WS_VSCROLL) : DWORD(ES_AUTOHSCROLL)
        guard let control = create("EDIT", initial, DWORD(WS_TABSTOP) | style,
                                   x: multiline ? 16 : 250, y: multiline ? row + 1 : row,
                                   width: multiline ? -16 : 136, height: multiline ? 48 : 24, id: id?.rawValue,
                                   extended: DWORD(WS_EX_CLIENTEDGE)) else { return }
        fields.append(Field(control: control, requiredChoice: requiredChoice) { next in
            let count = GetWindowTextLengthW(control)
            var buffer = [WCHAR](repeating: 0, count: Int(count) + 1)
            let length = buffer.withUnsafeMutableBufferPointer {
                GetWindowTextW(control, $0.baseAddress, Int32($0.count))
            }
            let value = String(decoding: buffer.prefix(Int(length)), as: UTF16.self)
            if value != initial { try apply(&next, value) }
        })
    }

    private func numberText(_ value: Double) -> String {
        String(format: "%.12g", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    private func number(_ title: String, _ value: Double, _ bounds: ClosedRange<Double>, integral: Bool = false,
                        requiredChoice: Int? = nil,
                        apply: @escaping (inout LumenSettings, Double) -> Void) {
        let range = "\(numberText(bounds.lowerBound))–\(numberText(bounds.upperBound))"
        let constraint = integral ? tr("a whole number", "整数") : tr("a number", "数字")
        let message = tr("\(title) must be \(constraint) in the range \(range).", "\(title)须为 \(range) 范围内的\(constraint)。")
        edit(title, initial: numberText(value), requiredChoice: requiredChoice) { next, input in
            let value = input.trimmingCharacters(in: .whitespaces)
                .replacingOccurrences(of: ",", with: ".")
            guard let parsed = Double(value), bounds.contains(parsed),
                  !integral || parsed.rounded() == parsed else {
                throw FieldError(message: message)
            }
            apply(&next, parsed)
        }
    }

    private func number(_ title: String, _ key: WritableKeyPath<LumenSettings, Double>,
                        _ bounds: ClosedRange<Double>, scale: Double = 1) {
        number(title, draft[keyPath: key] / scale, bounds) { $0[keyPath: key] = $1 * scale }
    }

    private func integer(_ title: String, _ key: WritableKeyPath<LumenSettings, Int>,
                         _ bounds: ClosedRange<Double>) {
        number(title, Double(draft[keyPath: key]), bounds, integral: true) { $0[keyPath: key] = Int($1) }
    }

    private func time(_ title: String, _ key: WritableKeyPath<LumenSettings, Int>) {
        let minute = draft[keyPath: key]
        let initial = String(format: "%02d:%02d", minute / 60, minute % 60)
        let message = tr("\(title) must be a time from 00:00 to 23:59.", "\(title)须为 00:00 至 23:59 之间的时间。")
        edit(title, initial: initial) { next, value in
            let parts = value.trimmingCharacters(in: .whitespaces).split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2, (1...2).contains(parts[0].count), parts[1].count == 2,
                  parts.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }),
                  let hour = Int(parts[0]), let minute = Int(parts[1]),
                  (0..<24).contains(hour), (0..<60).contains(minute) else {
                throw FieldError(message: message)
            }
            next[keyPath: key] = hour * 60 + minute
        }
    }

    private func rhythmPage() {
        let presets: [RhythmPreset] = [.twentyTwentyTwenty, .pomodoro, .deepWork]
        let preset = draft.preset
        choice(tr("Preset", "节律预设"), ["20-20-20", tr("Pomodoro", "番茄专注"),
               tr("Deep work", "深度工作"), tr("Custom", "自定义")],
               selected: presets.firstIndex(of: preset) ?? 3) { next, index in
            let prior = next.preset
            next.preset = index < presets.count ? presets[index] : .custom(
                focusSeconds: prior.focusSeconds, shortBreakSeconds: prior.shortBreakSeconds,
                longBreakSeconds: prior.longBreakSeconds, roundsBeforeLongBreak: prior.roundsBeforeLongBreak
            )
        }
        customDuration(tr("Focus (seconds)", "专注时长（秒）"), preset.focusSeconds, 1...86_400, key: \.focus)
        customDuration(tr("Short break (seconds)", "短休息（秒）"), preset.shortBreakSeconds, 1...86_400, key: \.short)
        customDuration(tr("Long break (seconds, 0 disables)", "长休息（秒，0 为关闭）"),
                       preset.longBreakSeconds ?? 0, 0...86_400, key: \.long)
        customDuration(tr("Rounds before long break (0 disables)", "长休息间隔轮数（0 为关闭）"),
                       Double(preset.roundsBeforeLongBreak ?? 0), 0...1000, integral: true, key: \.rounds)
        number(tr("Pre-break countdown (seconds)", "休息前倒计时（秒）"), \.preBreakDurationSeconds, 1...3600)
    }

    private struct CustomRhythm {
        var focus: Double
        var short: Double
        var long: Double
        var rounds: Double
    }

    private func customDuration(_ title: String, _ value: Double, _ bounds: ClosedRange<Double>, integral: Bool = false,
                                key: WritableKeyPath<CustomRhythm, Double>) {
        number(title, value, bounds, integral: integral, requiredChoice: 3) { next, value in
            guard case .custom(let focus, let short, let long, let rounds) = next.preset else { return }
            var rhythm = CustomRhythm(focus: focus, short: short, long: long ?? 0, rounds: Double(rounds ?? 0))
            rhythm[keyPath: key] = value
            next.preset = .custom(focusSeconds: rhythm.focus, shortBreakSeconds: rhythm.short,
                                  longBreakSeconds: rhythm.long == 0 ? nil : rhythm.long,
                                  roundsBeforeLongBreak: rhythm.rounds == 0 ? nil : Int(rhythm.rounds))
        }
    }

    private func remindersPage() {
        toggle(tr("Enable blink reminders", "启用眨眼提示"), \.blinkConfig.enabled)
        number(tr("Blink interval (seconds)", "眨眼提示间隔（秒）"), \.blinkConfig.intervalSeconds, 1...86_400)
        number(tr("Blink duration (seconds)", "眨眼提示时长（秒）"), \.blinkConfig.durationSeconds, 0.5...60)
        number(tr("Short idle threshold (seconds)", "短离席阈值（秒）"), draft.idleConfig.shortIdleThresholdSeconds, 1...86_400) {
            $0.idleConfig.shortIdleThresholdSeconds = $1
            $0.idleConfig.longIdleThresholdSeconds = max($1, $0.idleConfig.longIdleThresholdSeconds)
        }
        number(tr("Long idle threshold (seconds)", "长离席阈值（秒）"), draft.idleConfig.longIdleThresholdSeconds, 1...86_400) {
            $0.idleConfig.longIdleThresholdSeconds = max($1, $0.idleConfig.shortIdleThresholdSeconds)
        }
        note(tr("The long idle threshold is at least the short threshold.",
                "长离席阈值至少等于短离席阈值。"))
    }

    private func breakPolicyPage() {
        let mode = draft.arbiterConfig.enforcementMode
        choice(tr("Enforcement", "休息限制"), [tr("Skippable", "可跳过"), tr("Enforced", "强制休息")],
               selected: mode == .skippable ? 0 : 1) {
            $0.arbiterConfig.enforcementMode = $1 == 0 ? .skippable : .defaultEnforced
        }
        let hold: Double
        if case .enforced(let seconds) = mode { hold = seconds } else { hold = 5 }
        number(tr("Hold to exit (seconds)", "长按退出（秒）"), hold, 1...60, requiredChoice: 1) {
            $0.arbiterConfig.enforcementMode = .enforced(escapeHoldSeconds: $1)
        }
        let policies: [FullscreenPolicy] = [.overlayThrough, .cornerHUDForExcluded, .deferForExcluded]
        choice(tr("Fullscreen policy", "全屏应用策略"),
               [tr("Show full overlay", "显示全屏遮罩"), tr("Corner reminder for exclusions", "白名单应用显示角落提示"),
                tr("Defer for exclusions", "白名单应用延后休息")],
               selected: policies.firstIndex(of: draft.arbiterConfig.fullscreenPolicy) ?? 0) {
            $0.arbiterConfig.fullscreenPolicy = policies[$1]
        }
        number(tr("Typing grace (seconds)", "打字宽限（秒）"), draft.arbiterConfig.typingGraceWindowSeconds, 0...3600) {
            $0.arbiterConfig.typingGraceWindowSeconds = $1
            $0.arbiterConfig.maxTypingGraceSeconds = max($1, $0.arbiterConfig.maxTypingGraceSeconds)
        }
        number(tr("Maximum typing grace (seconds)", "最长打字宽限（秒）"), draft.arbiterConfig.maxTypingGraceSeconds, 0...3600) {
            $0.arbiterConfig.maxTypingGraceSeconds = max($1, $0.arbiterConfig.typingGraceWindowSeconds)
        }
        number(tr("Meeting cooldown (seconds)", "会议后缓冲（秒）"), \.arbiterConfig.meetingCooldownSeconds, 0...3600)
        number(tr("Deferral limit (seconds)", "延后上限（秒）"), \.arbiterConfig.maxTotalDeferredSeconds, 0...86_400)
    }

    private var kelvinBounds: ClosedRange<Double> {
        Double(EyeShieldConstants.minKelvin)...Double(EyeShieldConstants.maxKelvin)
    }

    private var brightnessBounds: ClosedRange<Double> {
        (100 * EyeShieldConstants.minBrightness)...(100 * EyeShieldConstants.maxBrightness)
    }

    private func eyeShieldPage() {
        let selected: Int
        let manual: (kelvin: Int, brightness: Double)
        switch draft.eyeShieldConfig.mode {
        case .wakeUpAnchor:
            selected = 0
            manual = manualColor
        case .scheduled:
            selected = draft.useSolarSchedule == true ? 3 : 1
            manual = manualColor
        case .manual(let kelvin, let brightness):
            selected = 2
            manual = (kelvin, brightness)
        }
        toggle(tr("Enable eye shield", "启用护眼滤镜"), \.eyeShieldConfig.isEnabled)
        choice(tr("Mode", "护眼模式"), [tr("Wake-up anchor", "起床时间锚定"), tr("Fixed hours", "固定时间"),
               tr("Manual", "手动固定"), tr("Sunrise and sunset", "日出日落")], selected: selected) {
            $0.applyEyeShieldScheduleKind($1, fallbackManual: manual)
        }
        number(tr("Manual temperature (K)", "手动色温（K）"), Double(manual.kelvin), kelvinBounds,
               integral: true, requiredChoice: 2) {
            if case .manual(_, let brightness) = $0.eyeShieldConfig.mode {
                $0.eyeShieldConfig.mode = .manual(kelvin: Int($1), brightness: brightness)
            }
        }
        number(tr("Manual brightness (%)", "手动亮度（%）"), manual.brightness * 100, brightnessBounds, requiredChoice: 2) {
            if case .manual(let kelvin, _) = $0.eyeShieldConfig.mode {
                $0.eyeShieldConfig.mode = .manual(kelvin: kelvin, brightness: $1 / 100)
            }
        }
        toggle(tr("Dim automatically at warmer temperatures", "启用暗室双低联动"), \.eyeShieldConfig.darkRoomCouplingEnabled)
        integer(tr("Dark-room threshold (K)", "暗室联动阈值（K）"),
                \.eyeShieldConfig.darkRoomCouplingThresholdKelvin, kelvinBounds)
        number(tr("Maximum dark-room dimming (%)", "暗室最大降亮（%）"),
               \.eyeShieldConfig.darkRoomMaxBrightnessReduction, 0...100, scale: 0.01)
        note(tr("Sunrise and sunset uses Windows location when available and fixed hours otherwise.",
                "日出日落模式在位置可用时使用 Windows 定位，否则使用固定时间。"))
    }

    private func wakeUpPage() {
        time(tr("Wake-up time (HH:MM)", "起床时间（时:分）"), \.wakeUpAnchorSchedule.wakeUpMinute)
        number(tr("Hours awake", "清醒时长（小时）"), \.wakeUpAnchorSchedule.awakeHours, 1...24)
        number(tr("Bedtime transition (hours)", "睡前过渡（小时）"), \.wakeUpAnchorSchedule.transitionHours, 0...24)
        scheduleColors(\.wakeUpAnchorSchedule.dayKelvin, \.wakeUpAnchorSchedule.dayBrightness,
                       \.wakeUpAnchorSchedule.nightKelvin, \.wakeUpAnchorSchedule.nightBrightness)
    }

    private func protectionPage() {
        toggle(tr("Require a parent PIN", "要求家长 PIN"), \.parentLock.isEnabled, id: .parentLock)
        func password(_ title: String, id: Command) -> HWND? {
            label(title, y: row)
            defer { row += 1 }
            guard let control = create("EDIT", "", DWORD(WS_TABSTOP | ES_PASSWORD | ES_AUTOHSCROLL),
                                       x: 250, y: row, width: 136, height: 24, id: id.rawValue,
                                       extended: DWORD(WS_EX_CLIENTEDGE)) else { return nil }
            // Allow one extra character so overlong paste is rejected instead of silently truncated to a valid PIN.
            _ = SendMessageW(control, UINT(EM_SETLIMITTEXT), WPARAM(9), 0)
            return control
        }
        guard let pin = password(tr("New PIN (4–8 digits)", "新 PIN（4–8 位数字）"), id: .pin),
              let confirmation = password(tr("Confirm new PIN", "确认新 PIN"), id: .confirmPin) else { return }
        let invalid = tr("Enter the same 4–8 digit PIN in both fields.", "请在两个输入框中填写相同的 4–8 位数字 PIN。")
        let missing = tr("Set a PIN before enabling protection.", "请先设置 PIN，再开启保护。")
        fields.append(Field(control: pin, requiredChoice: nil) { next in
            func read(_ control: HWND) -> String {
                var buffer = [WCHAR](repeating: 0, count: 10)
                let length = buffer.withUnsafeMutableBufferPointer { GetWindowTextW(control, $0.baseAddress, 10) }
                return String(decoding: buffer.prefix(Int(length)), as: UTF16.self)
            }
            let value = read(pin)
            let repeated = read(confirmation)
            if !value.isEmpty || !repeated.isEmpty {
                guard value == repeated, next.parentLock.setPin(value) else { throw FieldError(message: invalid) }
                next.parentLock.authMethod = .pinOnly
                next.parentLock.lockBreakEscape = true
            }
            if next.parentLock.isEnabled {
                guard next.parentLock.hasPinConfigured else { throw FieldError(message: missing) }
                next.parentLock.authMethod = .pinOnly
            }
        })
        note(tr("Leave both fields blank to keep the existing PIN.",
                "两个输入框留空可保留现有 PIN。"))
        note(tr("Emergency exit and Windows shortcuts stay available.",
                "应急退出和 Windows 系统快捷键始终可用。"))
        toggle(tr("Offer to restart after a crash", "崩溃后由 Windows 提供重启选项"),
               \.windowsCrashRestartEnabled, id: .crashRestart)
        note(tr("Windows Error Reporting may prompt to restart LumenRest.",
                "Windows 错误报告可能会提示重新启动 LumenRest。"))
    }

    func updateSolarSource(_ text: String) {
        guard text != solarSource else { return }
        solarSource = text
        if let label = solarSourceLabel { _ = wide(text) { SetWindowTextW(label, $0) } }
    }

    private func solarPage() {
        solarSourceLabel = create("STATIC", solarSource, DWORD(SS_NOPREFIX),
                                  x: 16, y: row, width: -16, height: 24)
        row += 1
        let coords = draft.solarCoordinates
        let initial = coords.map { $0.label ?? "\($0.latitude), \($0.longitude)" } ?? ""
        let resolvedLanguage = language
        let invalid = tr("Enter a supported city or valid latitude, longitude.", "请输入内置城市名或有效的纬度、经度。")
        edit(tr("City or latitude, longitude", "城市或纬度、经度"), initial: initial, id: .solarInput) { next, text in
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                next.solarCoordinates = nil
            } else if let pair = SolarSchedule.parseCoordinates(text) {
                next.solarCoordinates = SolarCoordinates(latitude: pair.latitude, longitude: pair.longitude)
            } else if let city = SolarSchedule.lookupBuiltInCity(text, language: resolvedLanguage) {
                next.solarCoordinates = city
            } else {
                throw FieldError(message: invalid)
            }
        }
        note(tr("City lookup is offline. Clear the field to use Windows location.",
                "城市查询离线完成。清空输入可使用 Windows 定位。"))
        toggle(tr("Allow approximate IP location as a fallback", "允许使用 IP 粗略定位作为后备"), \.windowsSolarIPFallbackEnabled, id: .solarIP)
        note(tr("When Windows location is unavailable, GeoJS receives your public IP.",
                "Windows 定位不可用时，GeoJS 会收到你的公网 IP。"))
        note(tr("Proxy or automatic proxy detection enabled? Fixed times are used instead.",
                "如果启用了代理或自动代理检测，将使用固定时间。"))
    }

    private func timedPage() {
        time(tr("Night starts (HH:MM)", "夜间开始（时:分）"), \.timedSchedule.nightStartMinute)
        time(tr("Night ends (HH:MM)", "夜间结束（时:分）"), \.timedSchedule.nightEndMinute)
        integer(tr("Transition (minutes)", "过渡时长（分钟）"), \.timedSchedule.transitionMinutes, 0...720)
        scheduleColors(\.timedSchedule.dayKelvin, \.timedSchedule.dayBrightness,
                       \.timedSchedule.nightKelvin, \.timedSchedule.nightBrightness)
        note(tr("Solar mode shares these colors and uses these hours when location is unavailable.",
                "日出日落模式共享此页色温和亮度，位置不可用时采用这里的时间。"))
    }

    private func scheduleColors(_ dayKelvin: WritableKeyPath<LumenSettings, Int>,
                                _ dayBrightness: WritableKeyPath<LumenSettings, Double>,
                                _ nightKelvin: WritableKeyPath<LumenSettings, Int>,
                                _ nightBrightness: WritableKeyPath<LumenSettings, Double>) {
        integer(tr("Day temperature (K)", "日间色温（K）"), dayKelvin, kelvinBounds)
        number(tr("Day brightness (%)", "日间亮度（%）"), dayBrightness, brightnessBounds, scale: 0.01)
        integer(tr("Night temperature (K)", "夜间色温（K）"), nightKelvin, kelvinBounds)
        number(tr("Night brightness (%)", "夜间亮度（%）"), nightBrightness, brightnessBounds, scale: 0.01)
    }

    private func exclusionsPage() {
        note(tr("Enter one executable name per line, such as vlc.exe.",
                "每行填写一个可执行文件名，例如 vlc.exe。"))
        whitelist(tr("Fullscreen break exclusions", "全屏休息白名单"), \.excludedFullscreenBundleIDs)
        whitelist(tr("Eye shield exclusions", "护眼滤镜白名单"), \.excludedColorBundleIDs)
    }

    private func whitelist(_ title: String, _ key: WritableKeyPath<LumenSettings, Set<String>>) {
        let previous = draft[keyPath: key]
        let invalid = CharacterSet(charactersIn: "\\/:*?\"<>|").union(.controlCharacters)
        let message = tr("\(title) accepts executable names ending in .exe. Enter names without paths.",
                         "\(title)只接受以 .exe 结尾的文件名，请省略路径。")
        edit(title, initial: previous.sorted().joined(separator: "\r\n"), rows: 3) { next, input in
            var names: Set<String> = []
            var seen: Set<String> = []
            for line in input.components(separatedBy: .newlines) {
                let name = line.trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty else { continue }
                let folded = name.lowercased()
                guard previous.contains(name) || (name.count > 4 && folded.hasSuffix(".exe")
                    && name.rangeOfCharacter(from: invalid) == nil) else {
                    throw FieldError(message: message)
                }
                if seen.insert(folded).inserted { names.insert(name) }
            }
            next[keyPath: key] = names
        }
    }

    private func generalPage() {
        let languages = AppLanguage.allCases
        choice(tr("Language", "界面语言"), [tr("System", "跟随系统"), "简体中文", "English"],
               selected: languages.firstIndex(of: draft.language) ?? 0) { $0.language = languages[$1] }
        let trayModes = StatusBarDisplayMode.allCases
        choice(tr("Tray display", "托盘显示"), [tr("Ring and countdown", "进度环和倒计时"),
               tr("Ring only", "仅进度环"), tr("Icon only", "仅图标")],
               selected: trayModes.firstIndex(of: draft.statusBarMode) ?? 0) { $0.statusBarMode = trayModes[$1] }
        toggle(tr("Enable the global reset shortcut", "启用全局复位快捷键"), \.globalResetHotkeyEnabled)
        toggle(tr("Start at Windows sign-in", "登录 Windows 时启动"), \.launchAtLogin)
        var backgrounds: [BreakBackgroundStyle] = [.dynamicSky, .auroraWave, .starlightfield, .minimalFlipClock]
        var backgroundNames = [tr("Dynamic sky", "动态天空"), tr("Aurora wave", "极光"),
                               tr("Starfield", "星空"), tr("Flip clock", "翻页时钟")]
        if draft.customBreakImageFilename != nil || draft.breakBackgroundStyle == .customImage {
            backgrounds.append(.customImage)
            backgroundNames.append(tr("Custom image", "自定义图片"))
        }
        backdropStyles = backgrounds
        backdropChoice = choice(tr("Break backdrop", "休息背景"), backgroundNames,
                                selected: backgrounds.firstIndex(of: draft.breakBackgroundStyle) ?? 0) {
            $0.breakBackgroundStyle = backgrounds[$1]
        }
        toggle(tr("Animate built-in wallpapers", "内置壁纸使用呼吸动画"), \.windowsBreakBackgroundMotionEnabled,
               id: .wallpaperMotion)
        backdropPreview = create("STATIC", tr("Backdrop preview", "壁纸预览"), DWORD(SS_OWNERDRAW),
                                 x: 250, y: row, width: 120, height: 66, id: Command.wallpaperPreview.rawValue)
    }

    @discardableResult
    private func paintWallpaperPreview(in context: HDC, frame: RECT) -> Bool {
        guard let choice = backdropChoice else { return false }
        let index = selection(choice)
        guard backdropStyles.indices.contains(index), backdropStyles[index] != .customImage else { return false }
        return wallpaper.paint(backdropStyles[index], in: context, frame: frame)
    }
}

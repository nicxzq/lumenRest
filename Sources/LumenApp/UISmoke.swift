import AppKit
import Darwin
import ImageIO
import IOKit
import UniformTypeIdentifiers
import LumenCore

final class UISmoke {
    private unowned let app: AppCoordinator
    private var samples: [Double] = []
    private var failures: [String] = []
    private var fixture: URL?
    private var footprintPeak = 0.0

    private var screenLocked: Bool {
        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        guard root != 0 else { return false }
        defer { IOObjectRelease(root) }
        let users = IORegistryEntryCreateCFProperty(root, "IOConsoleUsers" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? [[String: Any]]
        return users?.contains {
            ($0["kCGSSessionOnConsoleKey"] as? Bool) == true && ($0["CGSSessionScreenIsLocked"] as? Bool) == true
        } ?? false
    }

    init(app: AppCoordinator) { self.app = app }

    func start() {
        let screens = NSScreen.screens.count
        print("[ui-smoke] dry display, screens=\(screens), screenLocked=\(screenLocked)")
        guard screens > 0 else { fail("No WindowServer screens"); finish(); return }
        later(0.5) { self.openConsole() }
    }

    private func openConsole() {
        measure("resident")
        let originalLanguage = app.smokeLanguage
        app.smokeSelectLanguage(.en)
        app.smokeSetOnboarding(completed: false)
        app.smokePopover()
        checkOnboarding(language: .en) {
            self.app.smokeSelectLanguage(.zhHans)
            self.app.smokeSetOnboarding(completed: false)
            self.app.smokeConsole?.smokeLimitHeight(420)
            self.checkOnboarding(language: .zhHans) {
                self.app.smokeSelectLanguage(originalLanguage)
                self.app.smokeRestoreTiming()
                weak var releasedConsole = self.app.smokeConsole
                self.app.smokePopover()
                self.later(0.35) {
                    self.expect(releasedConsole == nil, "Popover controller remained after close")
                    self.measure("popover released")
                    self.expect((self.samples.last ?? .infinity) < 30, "Released popover exceeded 30 MB")
                    self.app.smokeOpenPreferences()
                    self.later(0.35) { self.checkPreferences() }
                }
            }
        }
    }

    private func checkOnboarding(language: AppLanguage, then completion: @escaping () -> Void) {
        later(0.35) {
            self.expect(self.app.smokeStatus.popover, "Popover did not open")
            guard let console = self.app.smokeConsole else { self.finish(); return }
            self.checkGuideLayout(step: 0, language: language)
            console.smokeSelectPreset(at: 3)
            self.expect(console.smokeCustomExpanded, "Custom duration form did not expand")
            self.checkGuideLayout(step: 0, language: language)

            if language == .en { console.smokeSelectPreset(at: 0) }
            else { console.smokeApplyCustomPreset() }
            self.later(0.35) {
                self.checkGuideLayout(step: 1, language: language)
                if language == .zhHans {
                    self.expect(console.smokeScrollOffset > 8, "Eye Shield did not scroll into the short viewport")
                }
                console.smokeSelectScene()
                self.later(0.35) {
                    self.checkGuideLayout(step: 2, language: language)
                    self.measure("onboarding \(language.rawValue)")
                    self.expect((self.samples.last ?? .infinity) < 30, "Active onboarding exceeded 30 MB")
                    self.app.smokeSkipOnboarding()
                    self.later(0.25) {
                        self.checkGuideLayout(step: nil, language: language)
                        self.expect(self.app.smokeOnboarding.completed,
                                    "Skipping onboarding did not persist completion")
                        print("[ui-smoke] onboarding \(language.rawValue) checked")
                        completion()
                    }
                }
            }
        }
    }

    private func checkGuideLayout(step: Int?, language: AppLanguage) {
        let state = app.smokeOnboarding
        let stage = "\(language.rawValue) onboarding \(step.map(String.init) ?? "hidden")"
        expect(state.visible == (step != nil) && (step == nil || state.step == step),
               "Unexpected state for \(stage)")
        expect(app.smokeLanguage == language, "Wrong language for \(stage)")
        for issue in app.smokeConsole?.smokeLayoutIssues() ?? ["missing console"] {
            fail("\(stage): \(issue)")
        }
    }

    private func checkPreferences() {
        expect(!app.smokeStatus.popover, "Popover remained open behind Preferences")
        expect(app.preferencesCount == 1, "Preferences window count did not reach 1")
        guard let preferences = app.smokePreferences else { finish(); return }
        weak var releasedController = preferences
        weak var releasedWindow = preferences.window
        let wasKey = preferences.window?.isKeyWindow == true
        if !screenLocked {
            expect(wasKey, "Preferences did not acquire keyboard focus")
        }
        app.smokeAdvance(1)
        let remaining = app.smokeFocusSeconds
        let counts = app.sensorWhitelistCounts
        for index in L10n.preferencesSections.indices {
            preferences.selectTab(at: index)
            expect(preferences.selectedTabIndex == index, "Preferences tab \(index) did not select")
            if index == 0 {
                preferences.submitIdleAndPreBreak(t1Minutes: 4, preBreakSeconds: 6)
                checkAdjustment(preferences, title: L10n.preBreakSeconds, type: NSStepper.self,
                                draft: "19", raw: 7, expected: "7")
            }
            if index == 1 { checkColorPreferences(preferences) }
            if index == 2 {
                preferences.submitBundleID("com.lumenrest.ui-smoke.fullscreen")
                preferences.submitBundleID("com.lumenrest.ui-smoke.color", color: true)
            }
            if index == 4 { checkAboutPreferences(preferences) }
            for issue in preferences.smokeLayoutIssues() { fail("Preferences tab \(index): \(issue)") }
        }
        expect(app.sensorWhitelistCounts.fullscreen == counts.fullscreen + 1 &&
               app.sensorWhitelistCounts.color == counts.color + 1, "Preferences did not hot-update sensor whitelists")
        expect(app.engineSettings.idle.shortIdleThresholdSeconds == 240 &&
               app.engineSettings.preBreak == 7, "Preferences did not hot-update engine timing")
        expect(app.smokeFocusSeconds == remaining && remaining < 6, "Editing Preferences reset the focus timer")
        preferences.selectTab(at: 3)
        let originalLanguage = app.smokeLanguage
        preferences.smokeSelectLanguage(.en)
        expect(preferences.window?.title == "LumenRest Settings", "Preferences title did not switch to English")
        for issue in preferences.smokeLayoutIssues() { fail("English General preferences: \(issue)") }
        let tooltip = app.smokeStatusToolTip
        expect(tooltip == app.smokeExpectedStatusToolTip && tooltip?.contains("Focusing") == true,
               "Status bar tooltip did not switch to English")
        if wasKey || !screenLocked {
            expect(preferences.window?.isKeyWindow == true, "Language change lost Preferences keyboard focus")
        }
        expect(preferences.window === releasedWindow && preferences.selectedTabIndex == 3,
               "Language change rebuilt Preferences or changed the selected page")
        preferences.smokeSelectLanguage(.zhHans)
        expect(preferences.window?.title == "LumenRest 偏好设置", "Preferences title did not switch to Chinese")
        for issue in preferences.smokeLayoutIssues() { fail("Chinese General preferences: \(issue)") }
        print("[ui-smoke] live English/Chinese checked")
        preferences.submitLaunchAtLogin(true)
        expect(preferences.launchAtLogin, "Dry-run login startup did not enable")
        preferences.submitResetDefaults()
        expect(preferences.launchAtLogin, "Resetting defaults cleared launchAtLogin")
        expect(app.smokeLanguage == .zhHans && app.smokeOnboarding.completed,
               "Resetting defaults cleared the chosen language or onboarding completion")
        preferences.smokeSelectLanguage(originalLanguage)
        expect(app.sensorWhitelistCounts == counts, "Resetting defaults did not clear custom whitelists")
        expect(app.engineSettings.idle.shortIdleThresholdSeconds == 180 &&
               app.engineSettings.preBreak == 10, "Resetting defaults did not restore engine timing")
        preferences.submitLaunchAtLogin(false)
        expect(!preferences.launchAtLogin, "Dry-run login startup did not disable")
        app.smokeRestoreTiming()
        preferences.selectTab(at: 1)
        selectSchedule(3, in: preferences)
        app.solarLocation.smokeAuthorization(.authorizedAlways)
        app.solarLocation.smokeCoordinate(latitude: 22.32, longitude: 114.17)
        measure("preferences solar ready")
        preferences.close()
        expect(app.preferencesCount == 0, "Preferences window count did not return to 0")
        later(0.35) {
            self.expect(releasedController == nil && releasedWindow == nil, "Preferences window or controller remained retained")
            self.expect(self.app.solarLocation.enabled, "Closing Preferences stopped the active solar schedule")
            self.measure("preferences released with solar enabled")
            self.expect((self.samples.last ?? .infinity) < 30, "Released Preferences exceeded 30 MB")
            self.app.smokeAdvance(2)
            self.later(0.35) { self.checkBlink() }
        }
    }

    private func checkAdjustment<Adjustment: NSControl>(
        _ preferences: PreferencesWindowController, title: String, type: Adjustment.Type,
        draft: String, raw: Double, expected: String
    ) {
        guard let field = preferences.smokeTabSubviews.compactMap({ $0 as? NSTextField })
            .first(where: { $0.accessibilityLabel() == title }),
              let adjustment = preferences.smokeAdjustment(for: field) as? Adjustment,
              let window = preferences.window else {
            fail("Missing numeric field or adjustment for \(title)")
            return
        }
        window.contentView?.layoutSubtreeIfNeeded()
        field.scrollToVisible(field.bounds)
        expect(window.makeFirstResponder(field), "\(title) did not accept focus")
        let editor = field.currentEditor()
        expect(editor != nil, "\(title) did not start editing")
        editor?.string = draft
        adjustment.doubleValue = raw
        expect(adjustment.sendAction(adjustment.action, to: adjustment.target), "\(title) did not send its adjustment action")
        expect(field.currentEditor() == nil, "\(title) kept its stale editor after the adjustment")
        window.makeFirstResponder(nil)
        expect(field.stringValue == expected && adjustment.doubleValue == Double(expected),
               "\(title) did not show the committed adjustment \(expected) after losing focus")
    }

    private func checkColorPreferences(_ preferences: PreferencesWindowController) {
        let views = preferences.smokeTabSubviews
        guard let label = preferences.smokeSolarLabel,
              let switchControl = views.compactMap({ $0 as? NSSwitch }).first(where: { $0.accessibilityLabel() == L10n.enableEyeShield }) else {
            fail("Missing Eye Shield switch or solar status label")
            return
        }

        selectSchedule(2, in: preferences)
        checkAdjustment(preferences, title: L10n.manualBrightness, type: NSSlider.self,
                        draft: "89", raw: 72.348912, expected: "72")
        if case let .manual(_, brightness) = app.smokeSettings.eyeShieldConfig.mode {
            expect(brightness == 0.72, "Manual brightness did not persist at whole-percent precision")
        } else { fail("Brightness slider did not keep manual mode") }
        checkAdjustment(preferences, title: L10n.darkRoomMaxReduction, type: NSSlider.self,
                        draft: "58", raw: 31.778691, expected: "32")
        expect(app.smokeSettings.eyeShieldConfig.darkRoomMaxBrightnessReduction == 0.32,
               "Dark room reduction did not persist at whole-percent precision")
        checkAdjustment(preferences, title: L10n.displayBrightnessScale, type: NSSlider.self,
                        draft: "1.48", raw: 1.234891, expected: "1.23")
        expect(app.smokeDisplayScale == 1.23, "Display scale did not persist at hundredth precision")

        selectSchedule(3, in: preferences)
        preferences.smokeScrollView?.contentView.scroll(to: .zero)
        expect(app.smokeSettings.useSolarSchedule == true && app.solarLocation.enabled,
               "Selecting Sunrise & Sunset did not enable solar scheduling")
        expect(!label.isHiddenOrHasHiddenAncestor && label.stringValue == L10n.solarAuthorizing,
               "Solar schedule did not show its waiting message")
        checkVisibleLayout(label, in: preferences, description: "Solar status")
        measure("preferences solar enabled")
        for issue in preferences.smokeLayoutIssues() { fail("Solar preferences: \(issue)") }
        let fallback = app.smokeSettings.timedSchedule.mode
        app.solarLocation.smokeAuthorization(.denied)
        expect(label.stringValue == L10n.solarDenied && app.smokeEffectiveMode == fallback,
               "Location denial did not immediately show the denied message and restore the fixed schedule")
        checkVisibleLayout(label, in: preferences, description: "Solar permission notice")
        preferences.submitSolarLocation("长沙")
        let expectedCity = L10n.current == .zhHans ? "长沙" : "Changsha"
        expect(label.stringValue.contains(expectedCity) && app.smokeEffectiveMode != fallback,
               "Manual city input did not recover solar schedule from CoreLocation denial")
        for issue in preferences.smokeLayoutIssues() { fail("Solar city layout: \(issue)") }
        preferences.submitSolarLocation("28.1975, 112.849")
        expect(app.smokeSettings.solarCoordinates?.latitude == 28.1975 &&
               app.smokeSettings.solarCoordinates?.longitude == 112.849 &&
               app.smokeSettings.solarCoordinates?.label == nil &&
               app.smokeEffectiveMode != fallback,
               "Manual coordinate pair did not persist and activate solar schedule")
        preferences.submitSolarLocation("")
        expect(app.smokeSettings.solarCoordinates == nil &&
               label.stringValue == L10n.solarDenied &&
               app.smokeEffectiveMode == fallback,
               "Clearing manual solar location did not restore fallback behavior")
        app.solarLocation.smokeAuthorization(.authorizedAlways)
        expect(label.stringValue == L10n.solarAuthorizing, "Authorization recovery did not return to waiting for location")
        app.solarLocation.smokeCoordinate(latitude: 90, longitude: 0)
        expect(label.stringValue == L10n.solarUnavailable && app.smokeEffectiveMode == fallback,
               "Polar coordinates did not show the unavailable message and use the fixed schedule")

        let utc = TimeZone(secondsFromGMT: 0)!
        let hongKong = TimeZone(secondsFromGMT: 8 * 3600)!
        app.smokeChangeTimeZone(utc)
        app.solarLocation.smokeCoordinate(latitude: 22.32, longitude: 114.17)
        let utcLabel = label.stringValue
        let utcMode = app.smokeEffectiveMode
        expect(utcMode != fallback && utcLabel != L10n.solarUnavailable, "Location recovery did not refresh the model and notice")
        app.smokeChangeTimeZone(hongKong)
        expect(label.stringValue != utcLabel && app.smokeEffectiveMode != utcMode,
               "Time-zone notification did not refresh both the solar label and effective color schedule")
        app.smokeChangeTimeZone(.current)
        app.solarLocation.smokeAuthorization(.restricted)
        expect(label.stringValue == L10n.solarDenied && app.smokeEffectiveMode == fallback,
               "Revoking authorization did not clear the previously ready solar schedule")

        switchControl.state = .off
        _ = switchControl.sendAction(switchControl.action, to: switchControl.target)
        expect(label.stringValue == L10n.solarDisabled && !app.solarLocation.enabled,
               "Disabling Eye Shield did not stop location updates")
        switchControl.state = .on
        _ = switchControl.sendAction(switchControl.action, to: switchControl.target)
        for nonSolarMode in [app.smokeSettings.wakeUpAnchorSchedule.mode, .manual(kelvin: 5300, brightness: 0.85)] {
            var stale = app.smokeSettings
            stale.eyeShieldConfig.mode = nonSolarMode
            app.applySettings(stale)
            expect(!app.solarLocation.enabled && label.isHidden && app.smokeEffectiveMode == nonSolarMode,
                   "Stale solar flag tracked location or showed a solar notice in a non-scheduled mode")
        }
        selectSchedule(1, in: preferences)
        checkTimePicker(preferences, views: views)
        print("[ui-smoke] Preferences numeric editors, solar states, and time picker checked")
    }

    private func selectSchedule(_ index: Int, in preferences: PreferencesWindowController) {
        guard let mode = preferences.smokeTabSubviews.compactMap({ $0 as? NSPopUpButton })
            .first(where: { $0.accessibilityLabel() == L10n.currentMode }) else {
            fail("Missing schedule menu")
            return
        }
        mode.selectItem(at: index)
        expect(mode.sendAction(mode.action, to: mode.target) && mode.indexOfSelectedItem == index,
               "Schedule mode \(index) did not select")
    }

    private func checkTimePicker(_ preferences: PreferencesWindowController, views: [NSView]) {
        guard let picker = views.compactMap({ $0 as? NSDatePicker }).first(where: { $0.accessibilityLabel() == L10n.wakeTime }),
              let scroll = picker.enclosingScrollView, let window = preferences.window,
              let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -80, wheel2: 0, wheel3: 0),
              let event = NSEvent(cgEvent: wheel) else {
            fail("Missing time picker, enclosing scroll view or scroll event")
            return
        }
        preferences.window?.contentView?.layoutSubtreeIfNeeded()
        picker.scrollToVisible(picker.bounds)
        let origin = scroll.contentView.bounds.origin
        let date = picker.dateValue
        let storedMinute = app.smokeSettings.wakeUpAnchorSchedule.wakeUpMinute
        picker.scrollWheel(with: event)
        expect(scroll.contentView.bounds.origin != origin, "Wheel over the time picker did not scroll the outer page")
        expect(picker.dateValue == date && app.smokeSettings.wakeUpAnchorSchedule.wakeUpMinute == storedMinute,
               "Wheel over the time picker changed the configured time")

        expect(picker.datePickerStyle == .textFieldAndStepper, "Time picker has no native stepper")
        let up = String(UnicodeScalar(NSUpArrowFunctionKey)!)
        if let arrow = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .numericPad,
                                        timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                        characters: up, charactersIgnoringModifiers: up, isARepeat: false, keyCode: 126) {
            expect(window.makeFirstResponder(picker), "Time picker did not accept keyboard focus")
            window.sendEvent(arrow)
            expect(app.smokeSettings.wakeUpAnchorSchedule.wakeUpMinute != storedMinute,
                   "The native time picker did not commit an arrow-key adjustment")
            window.makeFirstResponder(nil)
        } else { fail("Could not construct an arrow-key event") }

        picker.dateValue = Date(timeIntervalSince1970: -1)
        expect(picker.sendAction(picker.action, to: picker.target), "Time picker could not submit a new value")
        expect(app.smokeSettings.wakeUpAnchorSchedule.wakeUpMinute == 1439,
               "Submitting a time just before midnight did not persist 23:59")
        picker.dateValue = picker.dateValue.addingTimeInterval(60)
        _ = picker.sendAction(picker.action, to: picker.target)
        expect(app.smokeSettings.wakeUpAnchorSchedule.wakeUpMinute == 0,
               "Submitting a time past 23:59 did not persist midnight")
    }

    private func checkAboutPreferences(_ preferences: PreferencesWindowController) {
        let views = preferences.smokeTabSubviews
        let labels = views.compactMap { ($0 as? NSTextField)?.stringValue }
        let buttons = views.compactMap { $0 as? NSButton }
        expect(labels.contains("LumenRest") && labels.contains("xzq123@gmail.com"), "About is missing its app name or feedback address")
        for title in ["carlxu.cn", L10n.tr("打开邮件", "Open Mail")] {
            guard let button = buttons.first(where: { $0.title == title }), button.isEnabled else {
                fail("About is missing its \(title) button")
                continue
            }
            checkVisibleLayout(button, in: preferences, description: "About \(title)")
        }
        print("[ui-smoke] Preferences About and feedback checked")
    }

    private func checkVisibleLayout(_ view: NSView, in preferences: PreferencesWindowController, description: String) {
        preferences.window?.contentView?.layoutSubtreeIfNeeded()
        guard let scroll = view.enclosingScrollView else { fail("\(description) is outside the scroll view"); return }
        let frame = view.convert(view.bounds, to: scroll.contentView)
        expect(!view.isHiddenOrHasHiddenAncestor && !frame.isEmpty && scroll.contentView.bounds.contains(frame),
               "\(description) does not fit in the visible viewport")
    }

    private func checkBlink() {
        expect(app.smokeStatus.blink, "Blink prompt did not open")
        measure("blink")
        app.smokeAdvance(2)
        later(0.35) {
            self.expect(self.app.smokeStatus.blinkWindows == 0, "Blink window remained after fade")
            self.measure("blink released")
            self.app.smokeAdvance(2)
            self.later(0.35) { self.checkPreview() }
        }
    }

    private func checkPreview() {
        expect(app.smokeStatus.capsule, "Pre-break capsule did not open")
        measure("pre-break")
        do {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("lumenrest-4k-\(UUID().uuidString).png")
            fixture = url
            let generator = Process()
            guard let executable = Bundle.main.executableURL else { throw CocoaError(.executableNotLoadable) }
            generator.executableURL = executable
            generator.arguments = ["--ui-smoke-generate-wallpaper", url.path]
            try generator.run()
            generator.waitUntilExit()
            guard generator.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
            try app.smokeImportWallpaper(url: url)
            measure("4K wallpaper imported")
        } catch {
            fail("4K wallpaper fixture/import failed: \(error)")
        }
        app.smokeAdvance(10)
        later(0.6) { self.checkFullOverlay() }
    }

    private func checkFullOverlay() {
        let state = app.smokeStatus
        expect(!state.capsule, "Pre-break capsule remained during rest")
        expect(state.visibleOverlays == NSScreen.screens.count, "Full overlay missing on one or more screens")
        if !screenLocked {
            expect(state.key, "Primary overlay did not acquire nonactivating keyboard focus")
        }
        expect(app.smokeDisplayedBackground == .customImage, "Imported wallpaper did not render")
        for issue in app.smokeOverlayLayoutIssues { fail("Full overlay: \(issue)") }
        measure("full overlay")
        checkBackgrounds(index: 0, panels: app.smokeOverlayPanelIDs, wasKey: state.key)
    }

    private func checkBackgrounds(index: Int, panels: Set<ObjectIdentifier>, wasKey: Bool) {
        let styles = BreakBackgroundStyle.allCases
        guard styles.indices.contains(index) else { finishFullOverlay(); return }
        let style = styles[index]
        app.smokeSetBackground(style)
        later(0.3) {
            let state = self.app.smokeStatus
            let screens = NSScreen.screens.count
            self.expect(state.visibleOverlays == screens && state.overlays == screens,
                        "Window count changed for \(style.rawValue)")
            self.expect(self.app.smokeOverlayPanelIDs == panels, "Overlay panels were recreated for \(style.rawValue)")
            self.expect(self.app.smokeDisplayedBackground == style, "Backdrop did not render: \(style.rawValue)")
            if wasKey { self.expect(state.key, "Background switch lost Esc focus for \(style.rawValue)") }
            self.measure(style == .customImage ? "full overlay custom wallpaper" : "full overlay \(style.rawValue)")
            self.checkBackgrounds(index: index + 1, panels: panels, wasKey: wasKey)
        }
    }

    private func finishFullOverlay() {
        app.smokeFinish()
        later(0.6) {
            self.expect(self.app.smokeStatus.completed == 1, "Early finish did not record a completed rest")
            self.expect(self.app.smokeStatus.overlays == 0, "Full overlay windows remained after fade")
            self.measure("full overlay released")
            self.expect((self.samples.last ?? .infinity) < 30, "Footprint after wallpaper release exceeded 30 MB")
            self.app.smokeSetBackground(.dynamicSky)
            self.app.smokeSetEnforced()
            self.app.smokeAdvance(6)
            self.app.smokeAdvance(10)
            self.later(0.5) { self.checkLongOverlay() }
        }
    }

    private func checkLongOverlay() {
        expect(app.smokeStatus.visibleOverlays == NSScreen.screens.count, "Enforced long overlay did not open")
        expect(app.smokeOverlaySystemLocked, "Enforced overlay did not enable system presentation lock flag")
        for issue in app.smokeOverlayLayoutIssues { fail("Enforced long overlay: \(issue)") }
        measure("enforced long overlay")
        app.smokeReset()
        expect(app.smokeStatus.overlays == 0, "Emergency reset left overlay windows")
        expect(!app.smokeOverlaySystemLocked, "Emergency reset left system presentation lock flag set")
        app.smokeSetCornerHUD()
        let fullscreen = SensorSnapshot(isFullscreenApp: true, isFrontmostExcluded: true)
        app.smokeAdvance(0, snapshot: fullscreen)
        app.smokeAdvance(6, snapshot: fullscreen)
        app.smokeAdvance(10, snapshot: fullscreen)
        later(0.4) {
            self.expect(self.app.smokeStatus.visibleOverlays == 1 && !self.app.smokeStatus.key,
                        "Corner HUD did not open as a single non-key window")
            self.measure("corner HUD")
            self.app.smokeAdvance(300)
            self.later(1) {
                self.expect(self.app.smokeStatus.overlays == 0, "Corner HUD remained after fade")
                self.checkParentLockFlow()
            }
        }
    }

    private func checkParentLockFlow() {
        var lock = ParentLockConfig(isEnabled: true, authMethod: .pinOrSystemAuth, lockBreakEscape: true, keepAliveOnForceQuit: true)
        expect(lock.setPin("2468"), "ParentLockConfig accepted test PIN")
        app.smokeApplyParentLock(lock, launchAtLogin: true)
        expect(app.smokeKeepAliveEnabled, "KeepAlive did not enable when parent lock and launchAtLogin enabled")

        let baselineBlocked = app.smokeBlockedExitAttempts
        app.smokeSetParentAuthResult(false)
        expect(!app.smokeAttemptTermination(), "Parent lock did not block unauthenticated termination")
        expect(app.smokeBlockedExitAttempts == baselineBlocked + 1, "Blocked termination did not increment counter")

        app.smokeAttemptPause()
        expect(app.smokeBlockedExitAttempts == baselineBlocked + 2, "Blocked pause did not increment counter")

        // Enter an enforced break and verify escape requires parent auth
        app.smokeAdvance(6)
        app.smokeAdvance(10)
        later(0.3) {
            self.expect(self.app.smokeStatus.visibleOverlays == NSScreen.screens.count, "Parent-locked break overlay did not open")
            for issue in self.app.smokeOverlayLayoutIssues { self.fail("Parent-locked overlay: \(issue)") }
            self.app.smokeAttemptEscapeBreak()
            self.expect(self.app.smokeStatus.visibleOverlays == NSScreen.screens.count,
                        "Rejected parent auth closed break overlay")
            self.expect(self.app.smokeBlockedExitAttempts == baselineBlocked + 3,
                        "Blocked break escape did not increment counter")

            self.app.smokeSetParentAuthResult(true)
            self.app.smokeAttemptEscapeBreak()
            self.later(0.5) {
                self.expect(self.app.smokeStatus.overlays == 0 && !self.app.smokeOverlaySystemLocked,
                            "Approved parent auth did not close break overlay and clear system lock")
                self.app.smokeSetParentAuthResult(nil)
                self.app.smokeApplyParentLock(ParentLockConfig(), launchAtLogin: false)
                self.measure("all windows released")
                self.finish()
            }
        }
    }

    static func makeWallpaper(at url: URL) throws {
        // Use a 1-bit indexed sRGB PNG for repeatable 4K import coverage.
        try autoreleasepool {
            let width = 3840
            let height = 2160
            let bytesPerRow = width / 8
            var bytes = Data(count: bytesPerRow * height)
            bytes.withUnsafeMutableBytes { buffer in
                guard let pointer = buffer.baseAddress else { return }
                for band in 0..<12 {
                    memset(pointer.advanced(by: band * 180 * bytesPerRow), band % 2 == 0 ? 0x00 : 0xFF, 180 * bytesPerRow)
                }
            }
            let palette: [UInt8] = [24, 48, 96, 212, 162, 84]
            guard let provider = CGDataProvider(data: bytes as CFData),
                  let rgb = CGColorSpace(name: CGColorSpace.sRGB),
                  let indexed = palette.withUnsafeBufferPointer({ colors in
                      colors.baseAddress.flatMap { CGColorSpace(indexedBaseSpace: rgb, last: 1, colorTable: $0) }
                  }),
                  let image = CGImage(width: width, height: height, bitsPerComponent: 1, bitsPerPixel: 1,
                                      bytesPerRow: bytesPerRow, space: indexed, bitmapInfo: [],
                                      provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
                  let output = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
            else { throw CocoaError(.fileWriteUnknown) }
            CGImageDestinationAddImage(output, image, nil)
            guard CGImageDestinationFinalize(output) else { throw CocoaError(.fileWriteUnknown) }
        }
    }

    private func later(_ seconds: Double, _ block: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: block)
    }

    private func measure(_ stage: String) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { fail("task_info failed with \(result) at \(stage)"); return }
        let memory = Double(info.phys_footprint) / 1_048_576
        samples.append(memory)
        footprintPeak = max(footprintPeak, Double(info.ledger_phys_footprint_peak) / 1_048_576)
        print(String(format: "[ui-smoke] %@ phys_footprint: %.2f MB (hw: %.2f MB)",
                     stage, memory, footprintPeak))
    }

    private func expect(_ condition: Bool, _ message: String) {
        if !condition { fail(message) }
    }

    private func fail(_ message: String) {
        failures.append(message)
        print("[ui-smoke] FAIL: \(message)")
    }

    private func finish() {
        if let fixture = fixture { try? FileManager.default.removeItem(at: fixture) }
        app.cleanupSmokeWallpaper()
        if let resident = samples.first, let peak = samples.max() {
            expect(resident < 30, "Resident footprint exceeded 30 MB budget")
            expect(peak < 45, "Peak footprint exceeded 45 MB budget")
            expect(footprintPeak < 45, "Process high-water footprint exceeded 45 MB budget")
            if let released = samples.last {
                expect(released < 30, "Footprint after window release exceeded 30 MB budget")
            }
            print(String(format: "[ui-smoke] sampled peak: %.2f MB, process high-water: %.2f MB", peak, max(peak, footprintPeak)))
        }
        print(failures.isEmpty ? "[ui-smoke] PASS" : "[ui-smoke] FAILED (\(failures.count))")
        fflush(stdout)
        if failures.isEmpty { NSApp.terminate(nil) }
        else { exit(EXIT_FAILURE) }
    }
}

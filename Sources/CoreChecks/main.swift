import Foundation
import LumenCore
#if os(Windows)
import ucrt
#else
import Darwin
import LumenDisplay
#endif
#if canImport(LumenInstanceLock)
import LumenInstanceLock
#endif

var totalChecks = 0
var failedChecks = 0

func check(_ condition: @autoclosure () -> Bool, _ message: String, file: String = #fileID, line: Int = #line) {
    totalChecks += 1
    if !condition() {
        failedChecks += 1
        print("[FAIL] \(file):\(line) — \(message)")
    }
}

func checkApprox(_ actual: Double, _ expected: Double, tol: Double = 0.01, _ message: String, file: String = #fileID, line: Int = #line) {
    check(abs(actual - expected) <= tol, "\(message) (actual=\(actual), expected=\(expected), tol=\(tol))", file: file, line: line)
}

func makeDate(year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int = 0, calendar: Calendar) -> Date {
    var comps = DateComponents()
    comps.year = year
    comps.month = month
    comps.day = day
    comps.hour = hour
    comps.minute = minute
    comps.second = second
    return calendar.date(from: comps)!
}

func makeCalendar() -> Calendar {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
    return cal
}

// MARK: - 1. EyeShieldModel Tests

func testEyeShieldModel() {
    let cal = makeCalendar()
    let noon = makeDate(year: 2026, month: 12, day: 17, hour: 12, minute: 0, calendar: cal)

    // 1a. Manual mode clamping (1900K-6500K, >=0.35 brightness)
    var model = EyeShieldModel(config: EyeShieldConfig(
        isEnabled: true,
        mode: .manual(kelvin: 1200, brightness: 0.10),
        darkRoomCouplingEnabled: false
    ))
    let lowOut = model.evaluate(at: noon, calendar: cal)
    check(lowOut.kelvin == 1900, "Kelvin should clamp to min 1900K")
    checkApprox(lowOut.brightness, 0.35, "Brightness should clamp to min 0.35")
    check(lowOut.active == true && lowOut.suppressedReason == nil, "Manual mode should be active")

    model.config.mode = .manual(kelvin: 9000, brightness: 1.50)
    let highOut = model.evaluate(at: noon, calendar: cal)
    check(highOut.kelvin == 6500, "Kelvin should clamp to max 6500K")
    checkApprox(highOut.brightness, 1.0, "Brightness should clamp to max 1.0")

    // 1b. Disabled & suppressed states
    model.config.isEnabled = false
    let disabledOut = model.evaluate(at: noon, calendar: cal)
    check(!disabledOut.active && disabledOut.kelvin == 6500 && disabledOut.brightness == 1.0, "Disabled returns neutral")

    model.config.isEnabled = true
    let suppressedOut = model.evaluate(at: noon, calendar: cal, suppressedReason: "com.adobe.Photoshop")
    check(!suppressedOut.active && suppressedOut.suppressedReason == "com.adobe.Photoshop", "Suppressed returns neutral with reason")

    // 1c. Scheduled mode (21:00 -> 07:00 overnight wrap, 60m transition)
    let schedModel = EyeShieldModel(config: EyeShieldConfig(
        isEnabled: true,
        mode: .scheduled(
            dayKelvin: 6500,
            dayBrightness: 1.0,
            nightKelvin: 2700,
            nightBrightness: 0.80,
            nightStartMinute: 21 * 60,
            nightEndMinute: 7 * 60,
            transitionMinutes: 60
        ),
        darkRoomCouplingEnabled: false
    ))
    let sDay = schedModel.evaluate(at: makeDate(year: 2026, month: 12, day: 17, hour: 15, minute: 0, calendar: cal), calendar: cal)
    let sMidIn = schedModel.evaluate(at: makeDate(year: 2026, month: 12, day: 17, hour: 21, minute: 30, calendar: cal), calendar: cal)
    let sNight = schedModel.evaluate(at: makeDate(year: 2026, month: 12, day: 18, hour: 2, minute: 0, calendar: cal), calendar: cal)
    let sMidOut = schedModel.evaluate(at: makeDate(year: 2026, month: 12, day: 18, hour: 6, minute: 30, calendar: cal), calendar: cal)
    let sMorning = schedModel.evaluate(at: makeDate(year: 2026, month: 12, day: 18, hour: 7, minute: 30, calendar: cal), calendar: cal)

    check(sDay.kelvin == 6500, "Scheduled daytime should be 6500K")
    check(sMidIn.kelvin == 4600, "Scheduled ramp-in midpoint should be 4600K (got \(sMidIn.kelvin))")
    check(sNight.kelvin == 2700, "Scheduled overnight 02:00 should be 2700K")
    check(sMidOut.kelvin == 4600, "Scheduled ramp-out midpoint should be 4600K (got \(sMidOut.kelvin))")
    check(sMorning.kelvin == 6500, "Scheduled 07:30 should return to 6500K")

    // 1d. Wake-up anchor mode (wake 07:00, awake 16h -> bedtime 23:00, 2h pre-bedtime transition 21:00-23:00)
    let anchorModel = EyeShieldModel(config: EyeShieldConfig(
        isEnabled: true,
        mode: .wakeUpAnchor(
            wakeUpMinute: 7 * 60,
            awakeHours: 16.0,
            transitionHours: 2.0,
            dayKelvin: 6500,
            dayBrightness: 1.0,
            nightKelvin: 2700,
            nightBrightness: 0.85
        ),
        darkRoomCouplingEnabled: true,
        darkRoomCouplingThresholdKelvin: 4500,
        darkRoomMaxBrightnessReduction: 0.45
    ))
    let aDay = anchorModel.evaluate(at: makeDate(year: 2026, month: 12, day: 17, hour: 14, minute: 0, calendar: cal), calendar: cal)
    let aRampStart = anchorModel.evaluate(at: makeDate(year: 2026, month: 12, day: 17, hour: 21, minute: 0, calendar: cal), calendar: cal)
    let aRampMid = anchorModel.evaluate(at: makeDate(year: 2026, month: 12, day: 17, hour: 22, minute: 0, calendar: cal), calendar: cal)
    let aBedtime = anchorModel.evaluate(at: makeDate(year: 2026, month: 12, day: 17, hour: 23, minute: 0, calendar: cal), calendar: cal)
    let aSleep = anchorModel.evaluate(at: makeDate(year: 2026, month: 12, day: 18, hour: 3, minute: 0, calendar: cal), calendar: cal)
    let aWake = anchorModel.evaluate(at: makeDate(year: 2026, month: 12, day: 18, hour: 7, minute: 0, calendar: cal), calendar: cal)

    check(aDay.kelvin == 6500 && aDay.brightness == 1.0, "WakeUpAnchor daytime is 6500K / 1.0")
    check(aRampStart.kelvin == 6500, "WakeUpAnchor at 21:00 starts ramp at 6500K")
    check(aRampMid.kelvin == 4600, "WakeUpAnchor at 22:00 midpoint is 4600K")
    check(aBedtime.kelvin == 2700, "WakeUpAnchor at 23:00 reaches 2700K")
    check(aBedtime.brightness < 0.85 && aBedtime.brightness >= 0.35, "Dark-room dual-low coupling lowers brightness below 0.85 while >= 0.35 (got \(aBedtime.brightness))")
    check(aSleep.kelvin == 2700, "WakeUpAnchor at 03:00 stays 2700K")
    check(aWake.kelvin == 6500, "WakeUpAnchor at 07:00 resets to 6500K")

    // 1e. Dark-room coupling never drops below 0.35 floor even at 1900K
    let extremeDark = EyeShieldModel(config: EyeShieldConfig(
        isEnabled: true,
        mode: .manual(kelvin: 1900, brightness: 0.90),
        darkRoomCouplingEnabled: true,
        darkRoomCouplingThresholdKelvin: 4500,
        darkRoomMaxBrightnessReduction: 0.80
    ))
    let extremeOut = extremeDark.evaluate(at: noon, calendar: cal)
    check(extremeOut.brightness >= 0.35, "Dark-room coupling must respect >= 0.35 floor (got \(extremeOut.brightness))")

    // 1f. Kelvin to RGB sanity
    let rgb6500 = EyeShieldModel.kelvinToRGB(kelvin: 6500)
    checkApprox(rgb6500.r, 1.0, "6500K R")
    checkApprox(rgb6500.g, 1.0, "6500K G")
    checkApprox(rgb6500.b, 1.0, "6500K B")
    let rgb2700 = EyeShieldModel.kelvinToRGB(kelvin: 2700)
    check(rgb2700.r == 1.0 && rgb2700.g < rgb2700.r && rgb2700.b < rgb2700.g, "2700K should be warm (r > g > b)")
}

// MARK: - 2. FocusEngine Rhythms, PreBreak, OnBreak & Blink Tests

func testFocusEngineRhythmsAndBlink() {
    let cal = makeCalendar()
    let clock = ManualClock(currentDate: makeDate(year: 2026, month: 12, day: 17, hour: 9, minute: 0, calendar: cal), calendar: cal)
    let engine = FocusEngine(clock: clock, preset: .twentyTwentyTwenty)

    check(engine.phase == .idleWaitingFirstActivity, "Initial phase should wait for first activity")

    // First activity activates focusing
    engine.tick(idleSeconds: 0)
    check(engine.phase == .focusing, "First activity transitions to focusing")
    check(engine.stats.currentDay.firstActivityTimestamp != nil, "First activity timestamp recorded")

    // Advance 8m (480s) -> blink prompt triggers for 2s
    clock.advance(by: 480)
    engine.tick(idleSeconds: 0)
    check(engine.isBlinkPromptActive == true, "Blink micro-prompt should activate at 8m")
    check(engine.stats.currentDay.blinkPromptsShown == 1, "Blink prompt count should be 1")

    clock.advance(by: 2)
    engine.tick(idleSeconds: 0)
    check(engine.isBlinkPromptActive == false, "Blink micro-prompt should deactivate after 2s")

    // Advance remaining 718s to reach 1200s (20m) -> preBreak(10s)
    clock.advance(by: 718)
    engine.tick(idleSeconds: 0)
    if case .preBreak(let kind, let rem, let pres) = engine.phase {
        check(kind == .short && rem == 10.0 && pres == .fullOverlay, "Should enter 10s short preBreak")
    } else {
        check(false, "Expected preBreak after 20m focus, got \(engine.phase)")
    }

    // Complete 10s preBreak -> enters 20s onBreak
    clock.advance(by: 10)
    engine.tick(idleSeconds: 0)
    if case .onBreak(let kind, let rem, let total, _, _) = engine.phase {
        check(kind == .short && rem == 20.0 && total == 20.0, "Should enter 20s short onBreak")
    } else {
        check(false, "Expected onBreak after preBreak, got \(engine.phase)")
    }

    // Complete 20s onBreak -> back to focusing, completedBreaks == 1
    clock.advance(by: 20)
    engine.tick(idleSeconds: 20)
    check(engine.phase == .focusing, "Should return to focusing after break")
    check(engine.stats.currentDay.completedBreaks == 1, "Completed breaks should be 1")
    checkApprox(engine.focusElapsedSeconds, 0.0, "Focus elapsed resets after break")

    // Pomodoro 4-round cycle -> 4th round triggers 15m (900s) long break
    engine.setPreset(.pomodoro)
    for round in 1...4 {
        clock.advance(by: 1500)
        engine.tick(idleSeconds: 0)
        clock.advance(by: 10)
        engine.tick(idleSeconds: 0)
        if case .onBreak(let kind, let rem, _, _, _) = engine.phase {
            if round < 4 {
                check(kind == .short && rem == 300, "Pomodoro round \(round) should be 5m short break")
            } else {
                check(kind == .long && rem == 900, "Pomodoro round 4 should be 15m long break")
            }
            clock.advance(by: rem)
            engine.tick(idleSeconds: rem)
        } else {
            check(false, "Pomodoro round \(round) expected onBreak, got \(engine.phase)")
        }
    }
    check(engine.completedRoundsInCycle == 0, "Cycle resets after long break")

    // Deep work & Custom presets check
    check(RhythmPreset.deepWork.focusSeconds == 3000 && RhythmPreset.deepWork.shortBreakSeconds == 600, "DeepWork is 50m/10m")
    let custom = RhythmPreset.custom(focusSeconds: 45, shortBreakSeconds: 15, longBreakSeconds: 30, roundsBeforeLongBreak: 2)
    check(custom.focusSeconds == 45 && custom.duration(for: .short) == 15 && custom.duration(for: .long) == 30, "Custom preset durations")
}

// MARK: - 3. Dual-Threshold Idle, T2 >= BreakDuration, Lock/Sleep & onBreak Anti-Deadlock

func testDualThresholdIdleAndOnBreakSafety() {
    let cal = makeCalendar()
    let clock = ManualClock(currentDate: makeDate(year: 2026, month: 12, day: 17, hour: 10, minute: 0, calendar: cal), calendar: cal)
    let engine = FocusEngine(clock: clock, preset: .twentyTwentyTwenty)

    engine.tick(idleSeconds: 0) // enter focusing
    clock.advance(by: 300)
    engine.tick(idleSeconds: 0) // 300s focused
    checkApprox(engine.focusElapsedSeconds, 300, "300s focused before away")

    // Hit T1 (180s) -> awayPaused, timer frozen
    clock.advance(by: 180)
    engine.tick(idleSeconds: 180)
    if case .awayPaused = engine.phase {
        check(true, "Entered awayPaused at T1")
    } else {
        check(false, "Expected awayPaused at T1, got \(engine.phase)")
    }
    checkApprox(engine.focusElapsedSeconds, 300, "focusElapsed frozen on T1 entry")

    // Stay away 120s more (total idle 300s < T2 600s) -> still frozen
    clock.advance(by: 120)
    engine.tick(idleSeconds: 300)
    checkApprox(engine.focusElapsedSeconds, 300, "focusElapsed remains frozen during awayPaused")
    checkApprox(engine.stats.currentDay.totalFocusSeconds, 300, "totalFocusSeconds does not advance while away")

    // User returns -> immediately resumes focusing from exact 300s
    clock.advance(by: 1)
    engine.tick(idleSeconds: 0)
    check(engine.phase == .focusing, "Resumes focusing immediately on activity")
    checkApprox(engine.focusElapsedSeconds, 300, "Resumes from exact frozen 300s")

    // Advance 60s -> 360s focused
    clock.advance(by: 60)
    engine.tick(idleSeconds: 0)
    checkApprox(engine.focusElapsedSeconds, 360, "Advances to 360s after resume")

    // Hit T2 (600s) -> natural break, round reset, daily stats preserved
    clock.advance(by: 600)
    engine.tick(idleSeconds: 600)
    check(engine.phase == .idleWaitingFirstActivity, "T2 transitions to idleWaitingFirstActivity")
    checkApprox(engine.focusElapsedSeconds, 0, "T2 resets current round focusElapsed")
    check(engine.stats.currentDay.naturalBreaks == 1, "T2 increments naturalBreaks")
    checkApprox(engine.stats.currentDay.totalFocusSeconds, 360, "T2 preserves daily totalFocusSeconds")

    // System lock/sleep -> natural break, round reset, daily stats preserved
    engine.tick(idleSeconds: 0) // resume focusing
    clock.advance(by: 100)
    engine.tick(idleSeconds: 0)
    engine.handleSystemLockOrSleep()
    check(engine.stats.currentDay.naturalBreaks == 2, "Lock/sleep increments naturalBreaks")
    checkApprox(engine.focusElapsedSeconds, 0, "Lock/sleep resets round focusElapsed")
    checkApprox(engine.stats.currentDay.totalFocusSeconds, 460, "Lock/sleep preserves daily totalFocusSeconds")

    // T2 >= preset break duration invariant (Pomodoro long break = 900s > default T2 600s)
    engine.setPreset(.pomodoro)
    checkApprox(engine.effectiveLongIdleThresholdSeconds, 900, "Effective T2 must be >= Pomodoro 15m long break")
    engine.tick(idleSeconds: 0)
    clock.advance(by: 120)
    engine.tick(idleSeconds: 0)
    clock.advance(by: 700)
    engine.tick(idleSeconds: 700)
    if case .awayPaused = engine.phase {
        check(true, "700s idle under Pomodoro stays awayPaused because effective T2 is 900s")
    } else {
        check(false, "Expected awayPaused at 700s under Pomodoro, got \(engine.phase)")
    }
    clock.advance(by: 200)
    engine.tick(idleSeconds: 900)
    check(engine.stats.currentDay.naturalBreaks == 3, "900s idle triggers natural break under Pomodoro")

    // CRITICAL BOUNDARY: onBreak suspends idle detection (anti-deadlock)
    engine.tick(idleSeconds: 0)
    engine.startBreakNow(kind: .long) // 900s break
    let naturalBefore = engine.stats.currentDay.naturalBreaks
    let completedBefore = engine.stats.currentDay.completedBreaks

    // Simulate user not touching mouse/keyboard for entire 900s break (idle climbs to 1200s > T1 & T2)
    clock.advance(by: 450)
    engine.tick(idleSeconds: 1200)
    if case .onBreak(let kind, let rem, _, _, _) = engine.phase {
        check(kind == .long && rem == 450, "onBreak must NOT be interrupted by idleSeconds > T2")
    } else {
        check(false, "onBreak was wrongly interrupted by idle: \(engine.phase)")
    }
    clock.advance(by: 450)
    engine.tick(idleSeconds: 1650)
    check(engine.phase == .focusing, "onBreak completes normally")
    check(engine.stats.currentDay.completedBreaks == completedBefore + 1, "completedBreaks incremented after hands-off break")
    check(engine.stats.currentDay.naturalBreaks == naturalBefore, "naturalBreaks NOT incremented during onBreak")
}

// MARK: - 4. BreakArbiter Pure & Integrated Tests

func testBreakArbiter() {
    let cfg = ArbiterConfig()

    // 4a. Meeting active suspends even if deferral cap reached
    let dMeeting = BreakArbiter.evaluate(
        snapshot: SensorSnapshot(isInMeeting: true),
        state: ArbiterState(totalDeferredSeconds: 9999),
        config: cfg
    )
    check(dMeeting == .suspendForMeeting, "Active meeting must always suspend break")

    // 4b. Post-meeting 60s cooldown
    let dCooldown = BreakArbiter.evaluate(
        snapshot: SensorSnapshot(isInMeeting: false, secondsSinceMeetingEnded: 25),
        state: ArbiterState(),
        config: cfg
    )
    check(dCooldown == .cooldownAfterMeeting(remainingSeconds: 35), "Meeting cooldown should report 35s remaining")

    let dAfterCooldown = BreakArbiter.evaluate(
        snapshot: SensorSnapshot(isInMeeting: false, secondsSinceMeetingEnded: 60),
        state: ArbiterState(),
        config: cfg
    )
    check(dAfterCooldown == .allowBreak(presentation: .fullOverlay, controls: .skippable), "After 60s cooldown break is allowed")

    // 4c. Typing flow grace (last 5s of preBreak, up to 30s)
    let dTyping = BreakArbiter.evaluate(
        snapshot: SensorSnapshot(secondsSinceLastKeystroke: 1.0),
        state: ArbiterState(typingGraceUsedSeconds: 10, isInPreBreak: true, secondsUntilBreak: 3),
        config: cfg
    )
    check(dTyping == .extendForTyping(graceRemainingSeconds: 20), "Typing in last 5s extends with 20s remaining")

    let dTypingExhausted = BreakArbiter.evaluate(
        snapshot: SensorSnapshot(secondsSinceLastKeystroke: 1.0),
        state: ArbiterState(typingGraceUsedSeconds: 30, isInPreBreak: true, secondsUntilBreak: 3),
        config: cfg
    )
    check(dTypingExhausted == .allowBreak(presentation: .fullOverlay, controls: .skippable), "After 30s typing grace exhausted, break proceeds")

    // 4d. Fullscreen & whitelist app policies
    var hudCfg = cfg
    hudCfg.fullscreenPolicy = .cornerHUDForExcluded
    let dHUD = BreakArbiter.evaluate(
        snapshot: SensorSnapshot(isFullscreenApp: true, isFrontmostExcluded: true),
        state: ArbiterState(),
        config: hudCfg
    )
    check(dHUD == .allowBreak(presentation: .cornerHUD, controls: .skippable), "Excluded fullscreen app uses cornerHUD when configured")

    var deferCfg = cfg
    deferCfg.fullscreenPolicy = .deferForExcluded
    let dDefer = BreakArbiter.evaluate(
        snapshot: SensorSnapshot(isFullscreenApp: true, isFrontmostExcluded: true),
        state: ArbiterState(totalDeferredSeconds: 300),
        config: deferCfg
    )
    check(dDefer == .deferForFullscreenWhitelist, "Excluded fullscreen app defers when configured")

    // 4e. Consecutive deferral cap (15m = 900s) forces urgentFullOverlay
    let dCap = BreakArbiter.evaluate(
        snapshot: SensorSnapshot(isFullscreenApp: true, isFrontmostExcluded: true, secondsSinceLastKeystroke: 0.5),
        state: ArbiterState(totalDeferredSeconds: 900, isInPreBreak: true, secondsUntilBreak: 2),
        config: deferCfg
    )
    check(dCap == .allowBreak(presentation: .urgentFullOverlay, controls: .skippable), "15m deferral cap forces urgentFullOverlay")

    // 4f. Integrated meeting + 60s cooldown + typing grace + enforced 5s escape in FocusEngine
    let cal = makeCalendar()
    let clock = ManualClock(currentDate: makeDate(year: 2026, month: 12, day: 17, hour: 14, minute: 0, calendar: cal), calendar: cal)
    let engine = FocusEngine(
        clock: clock,
        preset: .custom(focusSeconds: 60, shortBreakSeconds: 20, longBreakSeconds: nil, roundsBeforeLongBreak: nil),
        arbiterConfig: ArbiterConfig(enforcementMode: .defaultEnforced)
    )
    engine.tick(idleSeconds: 0)
    clock.advance(by: 60)
    engine.tick(idleSeconds: 0, sensorSnapshot: SensorSnapshot(isInMeeting: true))
    check(engine.phase == .meetingSuspended(kind: .short), "Meeting suspends break in engine")

    // Meeting ends -> 60s cooldown
    clock.advance(by: 1)
    engine.tick(idleSeconds: 0, sensorSnapshot: SensorSnapshot(isInMeeting: false))
    check(engine.phase == .meetingSuspended(kind: .short), "Stays suspended immediately after meeting ends (cooldown)")

    clock.advance(by: 60)
    engine.tick(idleSeconds: 0, sensorSnapshot: SensorSnapshot(isInMeeting: false))
    if case .preBreak = engine.phase {
        check(true, "Enters preBreak after 60s meeting cooldown")
    } else {
        check(false, "Expected preBreak after 60s cooldown, got \(engine.phase)")
    }

    // Advance 6s into preBreak (4s left) and type continuously for 30s -> held during grace, then breaks
    clock.advance(by: 6)
    engine.tick(idleSeconds: 0, sensorSnapshot: SensorSnapshot(secondsSinceLastKeystroke: 10))
    for _ in 0..<30 {
        clock.advance(by: 1)
        engine.tick(idleSeconds: 0, sensorSnapshot: SensorSnapshot(secondsSinceLastKeystroke: 0.2))
    }
    checkApprox(engine.typingGraceUsedSeconds, 30.0, "Typing grace caps at 30s")

    // Next 5s completes preBreak -> enforced onBreak
    clock.advance(by: 5)
    engine.tick(idleSeconds: 0, sensorSnapshot: SensorSnapshot(secondsSinceLastKeystroke: 0.2))
    if case .onBreak(_, _, _, _, let controls) = engine.phase {
        check(controls == .enforced(escapeHoldSeconds: 5.0), "Entered enforced break with 5s escape hold")
    } else {
        check(false, "Expected enforced onBreak after typing grace exhausted, got \(engine.phase)")
    }

    // Enforced mode rejects skip and <5s hold, accepts >=5s hold
    check(engine.skipBreak() == false, "Enforced mode rejects skipBreak")
    check(engine.emergencyEscapeBreak(heldSeconds: 4.9) == false, "Enforced mode rejects 4.9s escape hold")
    check(engine.emergencyEscapeBreak(heldSeconds: 5.0) == true, "Enforced mode accepts 5.0s escape hold")
    check(engine.phase == .focusing, "Returns to focusing after 5s emergency escape")
}

// MARK: - 5. Cross-Day Rollover & 30-Day History Tests

func testCrossDayStatsAndJSON() {
    let cal = makeCalendar()
    let day1 = makeDate(year: 2026, month: 12, day: 17, hour: 23, minute: 50, calendar: cal)
    let clock = ManualClock(currentDate: day1, calendar: cal)
    let engine = FocusEngine(clock: clock, preset: .twentyTwentyTwenty)

    engine.tick(idleSeconds: 0)
    clock.advance(by: 300) // 23:55
    engine.tick(idleSeconds: 0)
    check(engine.stats.currentDay.dayKey == "2026-12-17", "Day 1 key is 2026-12-17")
    checkApprox(engine.stats.currentDay.totalFocusSeconds, 300, "Day 1 accumulated 300s")

    // Cross midnight -> 2026-12-18 00:05
    clock.advance(by: 600)
    engine.tick(idleSeconds: 0)
    check(engine.stats.currentDay.dayKey == "2026-12-18", "Rolled over to 2026-12-18")
    check(engine.stats.history.count == 1 && engine.stats.history[0].dayKey == "2026-12-17", "Day 1 archived in history")
    checkApprox(engine.stats.history[0].totalFocusSeconds, 300, "Archived Day 1 preserved 300s")
    checkApprox(engine.focusElapsedSeconds, 0, "Round reset on day rollover")

    // 30-day history pruning
    var store = engine.stats
    var date = makeDate(year: 2026, month: 12, day: 18, hour: 12, minute: 0, calendar: cal)
    for _ in 1...35 {
        date = cal.date(byAdding: .day, value: 1, to: date)!
        store.rolloverIfNeeded(for: date, calendar: cal)
    }
    check(store.history.count == 30, "History must cap at 30 days (got \(store.history.count))")

    // JSON round-trip
    do {
        let encoded = try store.encodeJSON()
        let decoded = try StatsStore.decodeJSON(encoded)
        check(decoded == store, "StatsStore JSON round-trip equality")
    } catch {
        check(false, "StatsStore JSON round-trip threw error: \(error)")
    }
}

// MARK: - Phase 2 regressions and pure display checks

func testPreBreakPresentationAndEnd() {
    let calendar = makeCalendar()
    let date = makeDate(year: 2026, month: 12, day: 17, hour: 12, minute: 0, calendar: calendar)
    let fullscreen = SensorSnapshot(isFullscreenApp: true, isFrontmostExcluded: true)
    let clock = ManualClock(currentDate: date, calendar: calendar)
    let engine = FocusEngine(
        clock: clock, preset: .custom(focusSeconds: 60, shortBreakSeconds: 20, longBreakSeconds: nil, roundsBeforeLongBreak: nil),
        arbiterConfig: ArbiterConfig(fullscreenPolicy: .cornerHUDForExcluded)
    )

    func enterPreBreak() {
        engine.reset()
        engine.tick(idleSeconds: 0)
        clock.advance(by: 60)
        engine.tick(idleSeconds: 0, sensorSnapshot: fullscreen)
    }

    enterPreBreak()
    check(engine.phase == .preBreak(kind: .short, remainingSeconds: 10, presentation: .cornerHUD), "Excluded fullscreen starts corner HUD")
    var observedPhases: [FocusPhase] = []
    engine.onPreBreakEnded = { [weak engine] in
        if let engine = engine { observedPhases.append(engine.phase) }
    }
    clock.advance(by: 6)
    engine.tick(idleSeconds: 0, sensorSnapshot: fullscreen)
    clock.advance(by: 1)
    var typing = fullscreen
    typing.secondsSinceLastKeystroke = 0.1
    engine.tick(idleSeconds: 0, sensorSnapshot: typing)
    check(engine.phase == .preBreak(kind: .short, remainingSeconds: 5, presentation: .cornerHUD), "Typing grace preserves corner HUD")
    checkApprox(engine.typingGraceUsedSeconds, 1, "Typing grace was consumed")
    check(observedPhases.isEmpty, "Countdown and typing grace keep pre-break UI visible")

    engine.arbiterConfig.fullscreenPolicy = .deferForExcluded
    engine.tick(idleSeconds: 0, sensorSnapshot: fullscreen)
    check(observedPhases == [.focusing], "Fullscreen deferral synchronously ends pre-break")
    engine.arbiterConfig.fullscreenPolicy = .cornerHUDForExcluded

    func expectEnd(_ expected: FocusPhase, _ message: String, action: () -> Void) {
        enterPreBreak()
        observedPhases.removeAll()
        action()
        check(observedPhases == [expected], message)
    }

    expectEnd(.focusing, "Snooze synchronously ends pre-break") { _ = engine.snoozeBreak(seconds: 30) }
    expectEnd(.focusing, "Skip synchronously ends pre-break") { _ = engine.skipBreak() }
    expectEnd(.pausedByUser(untilMonotonic: nil), "Pause synchronously ends pre-break") { engine.pause() }
    expectEnd(.idleWaitingFirstActivity, "Reset synchronously ends pre-break") { engine.reset() }
    expectEnd(.focusing, "Preset reset synchronously ends pre-break") { engine.setPreset(engine.preset) }
    expectEnd(.meetingSuspended(kind: .short), "Meeting synchronously ends pre-break") {
        engine.tick(idleSeconds: 0, sensorSnapshot: SensorSnapshot(isInMeeting: true))
    }
    engine.arbiterConfig.meetingCooldownSeconds = 0
    expectEnd(
        .onBreak(kind: .short, remainingSeconds: 20, totalDuration: 20, presentation: .cornerHUD, controls: .skippable),
        "Starting the break synchronously closes the pre-break UI"
    ) {
        clock.advance(by: 10)
        engine.tick(idleSeconds: 0, sensorSnapshot: fullscreen)
    }
}

func testSettingsAndDisplayMath() {
    let settings = LumenSettings(
        eyeShieldConfig: EyeShieldConfig(mode: .manual(kelvin: 3100, brightness: 0.72)),
        preset: .custom(focusSeconds: 45, shortBreakSeconds: 15, longBreakSeconds: 30, roundsBeforeLongBreak: 2),
        blinkConfig: BlinkConfig(enabled: false, intervalSeconds: 120, durationSeconds: 3),
        idleConfig: IdleConfig(shortIdleThresholdSeconds: 90, longIdleThresholdSeconds: 300),
        arbiterConfig: ArbiterConfig(fullscreenPolicy: .cornerHUDForExcluded, enforcementMode: .defaultEnforced),
        excludedColorBundleIDs: ["com.example.color"],
        excludedFullscreenBundleIDs: ["com.example.video"],
        globalResetHotkeyEnabled: false,
        statusBarMode: .ringOnly,
        yieldToNightShift: true
    )
    do {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let decoded = try decoder.decode(LumenSettings.self, from: encoder.encode(settings))
        check(decoded == settings, "LumenSettings JSON round-trip")
        let partialDecoded = try decoder.decode(LumenSettings.self, from: Data("{}".utf8))
        check(partialDecoded == LumenSettings(), "LumenSettings partial/empty JSON falls back to defaults")
        var oldSettings = try JSONSerialization.jsonObject(with: encoder.encode(settings)) as? [String: Any] ?? [:]
        oldSettings.removeValue(forKey: "statusBarMode")
        oldSettings.removeValue(forKey: "yieldToNightShift")
        let legacy = try decoder.decode(LumenSettings.self, from: JSONSerialization.data(withJSONObject: oldSettings))
        check(legacy.statusBarMode == .ringAndCountdown, "Legacy settings default to ring and countdown")
        check(!legacy.yieldToNightShift, "Legacy settings do not yield to Night Shift by default")
        #if canImport(LumenDisplay)
        let calibration = DisplayCalibrationOffset(kelvinDelta: -500, brightnessScale: 0.1)
        let uuid = UUID()
        let calibrations = [uuid: calibration]
        let restored = try decoder.decode([UUID: DisplayCalibrationOffset].self, from: encoder.encode(calibrations))
        check(restored == calibrations, "Per-display calibration JSON round-trip")
        #endif
    } catch {
        check(false, "Settings or display calibration JSON round-trip threw: \(error)")
    }
    #if canImport(LumenDisplay)
    let calibration = DisplayCalibrationOffset(kelvinDelta: -500, brightnessScale: 0.1)
    let identity = GammaLUT.make(kelvin: 6500, brightness: 1)
    check(identity.red.count == 256 && identity.green.count == 256 && identity.blue.count == 256, "LUT uses 256 samples per channel")
    check(identity.red == identity.green && identity.green == identity.blue, "Neutral LUT shares one ramp across channels")
    check(identity.red.first == 0 && identity.red.last == 1, "Neutral ramp spans 0 to 1")
    checkApprox(Double(identity.red[128]), 128.0 / 255.0, tol: 0.00001, "Neutral LUT midpoint is linear")

    let warmed = GammaLUT.make(kelvin: 2700, brightness: 0.9, calibration: calibration)
    let rgb = EyeShieldModel.kelvinToRGB(kelvin: 2200)
    check(warmed.red[255] >= Float(EyeShieldConstants.minBrightness), "Calibrated brightness never drops below the floor")
    checkApprox(Double(warmed.red[255]), 0.35, tol: 0.00001, "Calibrated red endpoint")
    checkApprox(Double(warmed.green[255]), rgb.g * 0.35, tol: 0.00001, "Calibrated green endpoint")
    checkApprox(Double(warmed.blue[255]), rgb.b * 0.35, tol: 0.00001, "Calibrated blue endpoint")
    check(warmed.red.first == 0 && warmed.green.first == 0 && warmed.blue.first == 0, "Warm LUT channels start at black")
    check(zip(warmed.blue, warmed.blue.dropFirst()).allSatisfy { $0 <= $1 }, "Warm LUT is monotonically increasing")
    check(DisplayCalibrationOffset(kelvinDelta: .max).adjusted(kelvin: .max, brightness: 1).kelvin == 6500,
          "Extreme positive calibration clamps without overflow")
    #endif
}

func testPhase3Settings() {
    let anchor = WakeUpAnchorSchedule(
        wakeUpMinute: 345, awakeHours: 15.5, transitionHours: 1.5,
        dayKelvin: 6100, dayBrightness: 0.95, nightKelvin: 2450, nightBrightness: 0.65
    )
    let timed = TimedSchedule(
        dayKelvin: 6000, dayBrightness: 0.92, nightKelvin: 2350, nightBrightness: 0.63,
        nightStartMinute: 1260, nightEndMinute: 390, transitionMinutes: 75
    )
    let anchorMode = EyeShieldMode.wakeUpAnchor(
        wakeUpMinute: 345, awakeHours: 15.5, transitionHours: 1.5,
        dayKelvin: 6100, dayBrightness: 0.95, nightKelvin: 2450, nightBrightness: 0.65
    )
    let timedMode = EyeShieldMode.scheduled(
        dayKelvin: 6000, dayBrightness: 0.92, nightKelvin: 2350, nightBrightness: 0.63,
        nightStartMinute: 1260, nightEndMinute: 390, transitionMinutes: 75
    )
    let manual = (kelvin: 3100, brightness: 0.72)
    let manualMode = EyeShieldMode.manual(kelvin: manual.kelvin, brightness: manual.brightness)
    let encoder = JSONEncoder()
    let decoder = JSONDecoder()

    do {
        for (index, mode) in [anchorMode, timedMode].enumerated() {
            let config = EyeShieldConfig(isEnabled: false, mode: mode)
            // The Phase 2 eyeShieldConfig JSON shape is unchanged.
            let oldConfig = String(decoding: try encoder.encode(config), as: UTF8.self)
            let oldJSON = Data("{\"eyeShieldConfig\":\(oldConfig),\"yieldToNightShift\":true}".utf8)
            var upgraded = try decoder.decode(LumenSettings.self, from: oldJSON)
            check(upgraded.eyeShieldConfig == config && upgraded.yieldToNightShift, "Phase 2 settings keep their prior values")
            check(upgraded.preBreakDurationSeconds == 10 && !upgraded.launchAtLogin, "Phase 2 settings get Phase 3 scalar defaults")
            check(upgraded.wakeUpAnchorSchedule == (index == 0 ? anchor : WakeUpAnchorSchedule()), "Phase 2 wake-up template migration")
            check(upgraded.timedSchedule == (index == 1 ? timed : TimedSchedule()), "Phase 2 timed template migration")
            upgraded.applyEyeShieldScheduleKind(2, fallbackManual: manual)
            check(upgraded.eyeShieldConfig.mode == manualMode, "Switching to manual uses the supplied values")
            upgraded.applyEyeShieldScheduleKind(index, fallbackManual: manual)
            check(upgraded.eyeShieldConfig == config, "Restoring schedule \(index) keeps every migrated parameter")
        }

        var settings = LumenSettings(
            preBreakDurationSeconds: 17.5, launchAtLogin: true,
            wakeUpAnchorSchedule: anchor, timedSchedule: timed
        )
        settings.applyEyeShieldScheduleKind(0, fallbackManual: manual)
        settings.wakeUpAnchorSchedule.wakeUpMinute = 360
        check(settings.eyeShieldConfig.mode == settings.wakeUpAnchorSchedule.mode, "Editing the active wake-up template updates the mode")
        settings.applyEyeShieldScheduleKind(1, fallbackManual: manual)
        settings.timedSchedule.transitionMinutes = 45
        check(settings.eyeShieldConfig.mode == settings.timedSchedule.mode, "Editing the active timed template updates the mode")
        settings.wakeUpAnchorSchedule.awakeHours = 14
        check(settings.eyeShieldConfig.mode == settings.timedSchedule.mode, "Editing the inactive wake-up template keeps the timed mode")

        settings.applyEyeShieldScheduleKind(-1, fallbackManual: manual)
        settings.timedSchedule.nightStartMinute = 1200
        check(settings.eyeShieldConfig.mode == manualMode, "Editing a template in manual mode keeps the manual values")
        var restored = try decoder.decode(LumenSettings.self, from: encoder.encode(settings))
        check(restored == settings, "Phase 3 scalar values and both custom templates persist in manual mode")
        restored.applyEyeShieldScheduleKind(0, fallbackManual: manual)
        check(restored.eyeShieldConfig.mode == settings.wakeUpAnchorSchedule.mode, "Wake-up template restores after reloading manual settings")
        restored.applyEyeShieldScheduleKind(1, fallbackManual: manual)
        check(restored.eyeShieldConfig.mode == settings.timedSchedule.mode, "Timed template restores after reloading manual settings")

        // A persisted template takes precedence over migration from the active mode.
        restored.eyeShieldConfig.mode = timedMode
        let explicit = try decoder.decode(LumenSettings.self, from: encoder.encode(restored))
        check(explicit == restored, "Phase 3 decoding keeps an explicitly stored template")
    } catch {
        check(false, "Phase 3 settings checks threw: \(error)")
    }
}

func testLaunchAgentSpec() {
    do {
        let path = "/Applications/LumenRest & Friends.app/Contents/MacOS/LumenApp"
        let data = try LaunchAgentSpec.renderPlistData(executablePath: path)
        var format = PropertyListSerialization.PropertyListFormat.binary
        let plist = try PropertyListSerialization.propertyList(from: data, format: &format) as? NSDictionary
        check(format == .xml, "LaunchAgent plist uses XML format")
        check(plist?.isEqual(to: [
            "Label": "com.lumenrest.app",
            "ProgramArguments": [path],
            "RunAtLoad": true,
            "KeepAlive": false,
            "ProcessType": "Interactive",
            "LimitLoadToSessionType": "Aqua"
        ]) == true, "LaunchAgent plist round-trips every key and the executable path")
    } catch {
        check(false, "LaunchAgent plist checks threw: \(error)")
    }

    #if os(macOS)
    let fileManager = FileManager.default
    let home = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let userApplications = home.appendingPathComponent("Applications", isDirectory: true)
    let systemApplications = URL(fileURLWithPath: "/Applications", isDirectory: true)
    let mounted = URL(fileURLWithPath: "/Volumes/LumenRest/LumenRest.app", isDirectory: true)
    let build = home.appendingPathComponent(".build/release", isDirectory: true)
    let dist = home.appendingPathComponent("dist/LumenRest.app", isDirectory: true)
    let renamed = userApplications.appendingPathComponent("LumenRest Preview.app", isDirectory: true)
    let standard = userApplications.appendingPathComponent("LumenRest.app", isDirectory: true)

    func resolve(_ bundle: URL) -> LaunchAgentExecutableResolution {
        LaunchAgentSpec.resolveInstalledExecutablePath(bundleURL: bundle, homeDirectory: home)
    }

    func makeExecutable(in bundle: URL, permissions: Int) throws -> URL {
        let executable = bundle.appendingPathComponent("Contents/MacOS/LumenApp")
        try fileManager.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executable)
        try fileManager.setAttributes([.posixPermissions: permissions], ofItemAtPath: executable.path)
        return executable
    }

    defer {
        if fileManager.fileExists(atPath: home.path) {
            do {
                try fileManager.removeItem(at: home)
            } catch {
                check(false, "Could not clean up temporary LaunchAgent fixtures: \(error)")
            }
        }
    }
    do {
        let buildExecutable = try makeExecutable(in: build, permissions: 0o700)
        _ = try makeExecutable(in: dist, permissions: 0o700)
        let renamedExecutable = try makeExecutable(in: renamed, permissions: 0o700)
        let standardExecutable = try makeExecutable(in: standard, permissions: 0o600)

        let systemExecutable = systemApplications.appendingPathComponent("LumenRest.app/Contents/MacOS/LumenApp")
        // A real system installation takes precedence on a developer's machine.
        let systemInstall: LaunchAgentExecutableResolution? =
            fileManager.isExecutableFile(atPath: systemExecutable.path)
            && systemExecutable.resolvingSymlinksInPath().path.hasPrefix("/Applications/")
            ? .ready(executableURL: systemExecutable) : nil
        for bundle in [mounted, build, dist, standard] {
            let expected = LaunchAgentExecutableResolution.notInstalled(
                expectedApplicationsURL: systemApplications, currentBundleURL: bundle
            )
            check(resolve(bundle) == (systemInstall ?? expected), "LaunchAgent skips uninstalled or non-executable bundle at \(bundle.path)")
        }
        check(resolve(renamed) == (systemInstall ?? .ready(executableURL: renamedExecutable)), "LaunchAgent accepts a renamed app directly in Applications")

        let nested = userApplications.appendingPathComponent("Subfolder/Nested.app", isDirectory: true)
        _ = try makeExecutable(in: nested, permissions: 0o700)
        check(resolve(nested) == (systemInstall ?? .notInstalled(expectedApplicationsURL: systemApplications, currentBundleURL: nested)),
              "LaunchAgent rejects a nested Applications bundle")

        try fileManager.removeItem(at: standardExecutable)
        try fileManager.createSymbolicLink(at: standardExecutable, withDestinationURL: buildExecutable)
        check(resolve(standard) == (systemInstall ?? .notInstalled(expectedApplicationsURL: systemApplications, currentBundleURL: standard)),
              "LaunchAgent rejects an executable symlink into the build directory")

        try fileManager.removeItem(at: standardExecutable)
        _ = try makeExecutable(in: standard, permissions: 0o700)
        check(resolve(renamed) == (systemInstall ?? .ready(executableURL: standardExecutable)), "LaunchAgent prioritizes the standard install over the current renamed app")
        check(resolve(mounted) == (systemInstall ?? .ready(executableURL: standardExecutable)), "LaunchAgent resolves an existing install when opened from a mounted image")

        try fileManager.removeItem(at: standardExecutable)
        try fileManager.createSymbolicLink(at: standardExecutable, withDestinationURL: renamedExecutable)
        check(resolve(mounted) == (systemInstall ?? .ready(executableURL: standardExecutable)),
              "LaunchAgent accepts an executable symlink whose target stays in Applications")
    } catch {
        check(false, "LaunchAgent executable resolution checks threw: \(error)")
    }
    #endif
}

// MARK: - Phase 4 Checks

func testPhase4SettingsAndLanguage() {
    let decoder = JSONDecoder()
    do {
        let empty = try decoder.decode(LumenSettings.self, from: Data("{}".utf8))
        check(empty == LumenSettings(), "Empty JSON still decodes to fresh defaults")

        let settings = LumenSettings(language: .en, hasCompletedOnboarding: true,
                                     breakBackgroundStyle: .customImage, customBreakImageFilename: "custom-abcd1234.jpg")
        let encoded = try JSONEncoder().encode(settings)
        let restored = try decoder.decode(LumenSettings.self, from: encoded)
        check(restored == settings, "Phase 4 settings round-trip all four fields")

        let legacy = try decoder.decode(LumenSettings.self, from: Data(#"{"statusBarMode":"ringOnly"}"#.utf8))
        check(legacy.hasCompletedOnboarding && legacy.statusBarMode == .ringOnly,
              "Existing settings skip onboarding and retain legacy values")
        let explicit = try decoder.decode(LumenSettings.self,
                                          from: Data(#"{"statusBarMode":"ringOnly","hasCompletedOnboarding":false}"#.utf8))
        check(!explicit.hasCompletedOnboarding, "An explicit false onboarding value survives migration")
    } catch {
        check(false, "Phase 4 settings checks threw: \(error)")
    }

    for (locale, expected): (String, ResolvedLanguage) in [
        ("zh-Hans-CN", .zhHans), ("zh-Hant-TW", .zhHans), ("ZH-cn", .zhHans), ("en-US", .en), ("fr-FR", .en)
    ] {
        check(AppLanguage.system.resolved(preferredLanguages: [locale]) == expected, "System language resolves \(locale)")
    }
    check(AppLanguage.system.resolved(preferredLanguages: []) == .zhHans, "Empty system languages default to Simplified Chinese")
    check(AppLanguage.system.resolved(preferredLanguages: ["fr-FR", "zh-Hans-CN"]) == .en, "First system language takes precedence")
    check(AppLanguage.en.resolved(preferredLanguages: ["zh-Hans-CN"]) == .en, "Explicit English overrides the system")
    check(AppLanguage.zhHans.resolved(preferredLanguages: ["en-US"]) == .zhHans, "Explicit Chinese overrides the system")
}

func testWallpaperSizing() {
    check(WallpaperSizing.targetMaxPixelSize(imageWidth: 7680, imageHeight: 4320, screenMaxPixelDimension: 3840)
          == 2560, "Large wallpaper is capped at 2560 pixels")
    check(WallpaperSizing.targetMaxPixelSize(imageWidth: 1280, imageHeight: 800, screenMaxPixelDimension: 2560)
          == 1280, "Small wallpaper is not enlarged")
    check(WallpaperSizing.targetMaxPixelSize(imageWidth: 800, imageHeight: 1280, screenMaxPixelDimension: 400)
          == 640, "Wallpaper sizing uses the longest side and a 640-pixel screen floor")
}

#if os(macOS)
func testSingleInstanceLock() {
    let files = FileManager.default
    let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    do {
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
    } catch {
        check(false, "Could not create the temporary lock directory: \(error)")
        return
    }
    defer { try? files.removeItem(at: directory) }
    let lockURL = directory.appendingPathComponent("instance.lock")
    let first = SingleInstanceGuard.tryAcquireLock(at: lockURL)
    check(first != nil, "First instance acquires the lock")
    guard let first = first else { return }
    let competing = SingleInstanceGuard.tryAcquireLock(at: lockURL)
    check(competing == nil, "Competing instance cannot acquire the held lock")
    if let competing = competing { Darwin.close(competing) }
    Darwin.close(first)

    let next = SingleInstanceGuard.tryAcquireLock(at: lockURL)
    check(next != nil, "Another instance acquires the lock after release")
    if let next = next { Darwin.close(next) }
}
#endif

// MARK: - Run All Checks

testEyeShieldModel()
testFocusEngineRhythmsAndBlink()
testDualThresholdIdleAndOnBreakSafety()
testBreakArbiter()
testCrossDayStatsAndJSON()
testPreBreakPresentationAndEnd()
testSettingsAndDisplayMath()
testPhase3Settings()
testLaunchAgentSpec()
testPhase4SettingsAndLanguage()
testWallpaperSizing()
#if os(macOS)
testSingleInstanceLock()
#endif
testParentLockAndKeepAlive()

do {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Hong_Kong")!
    let systemClock = SystemLumenClock()
    let fixedClock = SystemLumenClock(calendar: calendar)
    check(systemClock.calendar == .autoupdatingCurrent, "The default system clock uses an autoupdating calendar")
    check(fixedClock.calendar == calendar, "An explicit system clock calendar stays fixed")
    let date = calendar.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 12))!
    let times = SolarSchedule.times(at: date, calendar: calendar, latitude: 22.32, longitude: 114.17)
    check(times.map { (415...425).contains($0.sunrise) && (1058...1070).contains($0.sunset) } == true,
          "Hong Kong winter sunrise and sunset are in local time")
    check(SolarSchedule.times(at: date, calendar: calendar, latitude: 89, longitude: 0) == nil,
          "Polar night has no sunrise or sunset")
    let summerDate = calendar.date(from: DateComponents(year: 2026, month: 6, day: 21, hour: 12))!
    check(SolarSchedule.times(at: summerDate, calendar: calendar, latitude: 89, longitude: 0) == nil,
          "Polar day has no sunrise or sunset")
    check(SolarSchedule.times(at: date, calendar: calendar, latitude: .nan, longitude: 0) == nil &&
          SolarSchedule.times(at: date, calendar: calendar, latitude: 0, longitude: 181) == nil,
          "Non-finite or out-of-range coordinates have no solar schedule")
    var utcCalendar = calendar
    utcCalendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let utcTimes = SolarSchedule.times(at: date, calendar: utcCalendar, latitude: 22.32, longitude: 114.17)
    check(times.map { (1440 + $0.sunrise - 480) % 1440 } == utcTimes?.sunrise &&
          times.map { (1440 + $0.sunset - 480) % 1440 } == utcTimes?.sunset && utcTimes != nil,
          "Solar times track the calendar time zone and wrap sunrise across midnight")
    var settings = LumenSettings()
    let manual = (kelvin: 5000, brightness: 0.9)
    settings.applyEyeShieldScheduleKind(3, fallbackManual: manual)
    let saved = try JSONEncoder().encode(settings)
    var restored = try JSONDecoder().decode(LumenSettings.self, from: saved)
    check(restored == settings, "Solar settings round-trip without changing fixed schedule values")
    check(restored.useSolarSchedule == true && restored.eyeShieldConfig.mode == restored.timedSchedule.mode,
          "Solar mode persists with a fixed schedule fallback")
    restored.applyEyeShieldScheduleKind(1, fallbackManual: manual)
    check(restored.useSolarSchedule != true, "Fixed schedule disables solar mode")
    for (index, mode) in [(0, settings.wakeUpAnchorSchedule.mode),
                         (2, .manual(kelvin: manual.kelvin, brightness: manual.brightness))] {
        var nonSolar = settings
        nonSolar.applyEyeShieldScheduleKind(index, fallbackManual: manual)
        check(nonSolar.useSolarSchedule != true && nonSolar.eyeShieldConfig.mode == mode,
              "Selecting non-scheduled mode \(index) clears the solar flag")
    }

    // Coordinate parsing checks
    let asciiPair = SolarSchedule.parseCoordinates("28.1975, 112.849")
    check(asciiPair != nil && abs(asciiPair!.latitude - 28.1975) < 0.0001 && abs(asciiPair!.longitude - 112.849) < 0.0001,
          "ASCII comma coordinate pair parses")
    let cjkPair = SolarSchedule.parseCoordinates(" 28.2282，112.9388 ")
    check(cjkPair != nil && abs(cjkPair!.latitude - 28.2282) < 0.0001 && abs(cjkPair!.longitude - 112.9388) < 0.0001,
          "Full-width Chinese comma coordinate pair parses")
    let spacePair = SolarSchedule.parseCoordinates("35.6762 139.6503")
    check(spacePair != nil && abs(spacePair!.latitude - 35.6762) < 0.0001 && abs(spacePair!.longitude - 139.6503) < 0.0001,
          "Whitespace-separated coordinate pair parses")
    check(SolarSchedule.parseCoordinates("长沙") == nil &&
          SolarSchedule.parseCoordinates("91, 112") == nil &&
          SolarSchedule.parseCoordinates("28, 181") == nil &&
          SolarSchedule.parseCoordinates("nan, 112") == nil &&
          SolarSchedule.parseCoordinates("28.2") == nil,
          "Invalid or out-of-range coordinate strings return nil")

    // Built-in offline city lookup checks
    let csZh = SolarSchedule.lookupBuiltInCity("长沙", language: .zhHans)
    let csSuffix = SolarSchedule.lookupBuiltInCity("长沙市", language: .zhHans)
    let csEn = SolarSchedule.lookupBuiltInCity("changsha", language: .en)
    let tokyo = SolarSchedule.lookupBuiltInCity("Tokyo", language: .zhHans)
    check(csZh?.label == "长沙" && csZh?.isValid == true && csSuffix == csZh,
          "Built-in city lookup resolves Chinese names with or without 市 suffix")
    check(csEn?.label == "Changsha" && csEn?.isValid == true,
          "Built-in city lookup resolves case-insensitive English names")
    check(tokyo?.label == "东京" && tokyo?.isValid == true,
          "Built-in city lookup resolves international cities in requested language")
    check(SolarSchedule.lookupBuiltInCity("不存在的神秘小镇", language: .zhHans) == nil,
          "Unknown city returns nil from built-in table")

    // Timezone consistency (VPN / proxy guard) checks
    var shanghaiCalendar = Calendar(identifier: .gregorian)
    shanghaiCalendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
    var laCalendar = Calendar(identifier: .gregorian)
    laCalendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
    check(SolarSchedule.isTimezoneConsistent(longitude: 112.9388, calendar: shanghaiCalendar, at: date),
          "Changsha is consistent with Asia/Shanghai")
    check(SolarSchedule.isTimezoneConsistent(longitude: 87.6168, calendar: shanghaiCalendar, at: date),
          "Urumqi is allowed within Asia/Shanghai offset tolerance")
    check(!SolarSchedule.isTimezoneConsistent(longitude: -118.2437, calendar: shanghaiCalendar, at: date),
          "Los Angeles IP is rejected as inconsistent with Asia/Shanghai")
    check(SolarSchedule.isTimezoneConsistent(longitude: -118.2437, calendar: laCalendar, at: date),
          "Los Angeles is consistent with America/Los_Angeles")

    // Saved solarCoordinates round-trip & legacy JSON compatibility
    var withCoords = settings
    withCoords.solarCoordinates = SolarCoordinates(latitude: 28.2282, longitude: 112.9388, label: "长沙")
    withCoords.windowsSolarIPFallbackEnabled = true
    let coordsJSON = try JSONEncoder().encode(withCoords)
    let decodedWithCoords = try JSONDecoder().decode(LumenSettings.self, from: coordsJSON)
    check(decodedWithCoords.solarCoordinates == withCoords.solarCoordinates,
          "solarCoordinates round-trips through JSON")
    let legacyJSON = Data("{\"useSolarSchedule\":true}".utf8)
    let decodedLegacy = try JSONDecoder().decode(LumenSettings.self, from: legacyJSON)
    check(decodedWithCoords.windowsSolarIPFallbackEnabled && !decodedLegacy.windowsSolarIPFallbackEnabled,
          "Windows IP fallback opt-in persists and defaults off in legacy settings")
    check(decodedLegacy.solarCoordinates == nil,
          "Legacy settings JSON without solarCoordinates decodes as nil")
} catch {
    check(false, "Solar settings checks threw: \(error)")
}

func testParentLockAndKeepAlive() {
    // 1. RFC 6234 SHA-256 test vectors
    check(ParentLockConfig.sha256Hex(Data()) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
          "SHA-256 matches empty vector")
    check(ParentLockConfig.sha256Hex(Data("abc".utf8)) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
          "SHA-256 matches 'abc' vector")

    // 2. PIN format validation
    check(ParentLockConfig.isValidPinFormat("1234") && ParentLockConfig.isValidPinFormat("12345678"),
          "Valid 4..8 digit ASCII PINs are accepted")
    check(!ParentLockConfig.isValidPinFormat("")
          && !ParentLockConfig.isValidPinFormat("123")
          && !ParentLockConfig.isValidPinFormat("123456789")
          && !ParentLockConfig.isValidPinFormat("12a4")
          && !ParentLockConfig.isValidPinFormat("１２３４"),
          "Invalid PIN formats are rejected")

    // 3. PIN hashing, verification, clearPin, and isEffectivelyActive
    var lock = ParentLockConfig(isEnabled: true, authMethod: .pinOnly)
    check(!lock.isEffectivelyActive, "pinOnly without configured PIN is not effectively active")
    check(lock.setPin("2468") && lock.hasPinConfigured, "Setting a valid PIN succeeds")
    check(lock.isEffectivelyActive, "pinOnly with PIN is effectively active")
    check(lock.verifyPin("2468") && !lock.verifyPin("2469") && !lock.verifyPin(""),
          "PIN verification accepts exact match and rejects mismatch/empty")
    lock.clearPin()
    check(!lock.hasPinConfigured && !lock.verifyPin("2468") && !lock.isEffectivelyActive,
          "Clearing PIN invalidates verification and deactivates pinOnly")
    lock.authMethod = .systemAuthOnly
    check(lock.isEffectivelyActive, "systemAuthOnly is active without PIN")
    lock.authMethod = .pinOrSystemAuth
    check(lock.isEffectivelyActive, "pinOrSystemAuth is active with or without PIN")

    // 4. LumenSettings & DailyRecord JSON compatibility
    do {
        var cfg = ParentLockConfig(isEnabled: true, authMethod: .pinOrSystemAuth, lockBreakEscape: true, keepAliveOnForceQuit: true)
        _ = cfg.setPin("1357")
        let settings = LumenSettings(parentLock: cfg, windowsCrashRestartEnabled: true)
        let encoded = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(LumenSettings.self, from: encoded)
        check(decoded.windowsCrashRestartEnabled, "Windows crash restart opt-in persists")
        check(decoded.parentLock == cfg && decoded.parentLock.verifyPin("1357"),
              "LumenSettings round-trips ParentLockConfig")

        let legacySettings = try JSONDecoder().decode(LumenSettings.self, from: Data("{}".utf8))
        check(!legacySettings.windowsCrashRestartEnabled, "Windows crash restart is disabled in legacy settings")
        check(legacySettings.parentLock == ParentLockConfig(),
              "Legacy settings JSON defaults ParentLockConfig")

        let cal = makeCalendar()
        var store = StatsStore(initialDate: makeDate(year: 2026, month: 12, day: 29, hour: 10, minute: 0, calendar: cal), calendar: cal)
        store.currentDay.blockedExitAttempts = 3
        let statsData = try store.encodeJSON()
        let decodedStats = try StatsStore.decodeJSON(statsData)
        check(decodedStats.currentDay.blockedExitAttempts == 3,
              "StatsStore round-trips blockedExitAttempts")

        let legacyRecordJSON = Data("{\"dayKey\":\"2026-12-29\"}".utf8)
        let legacyRecord = try JSONDecoder().decode(DailyRecord.self, from: legacyRecordJSON)
        check(legacyRecord.blockedExitAttempts == 0,
              "Legacy DailyRecord decodes blockedExitAttempts as 0")
    } catch {
        check(false, "ParentLock JSON round-trip threw: \(error)")
    }

    // 5. LaunchAgentSpec KeepAlive on abnormal exit
    do {
        let path = "/Applications/LumenRest.app/Contents/MacOS/LumenApp"
        let data = try LaunchAgentSpec.renderPlistData(executablePath: path, keepAliveOnAbnormalExit: true)
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        let keepAlive = plist?["KeepAlive"] as? [String: Bool]
        check(
            plist?.count == 7
                && plist?["Label"] as? String == "com.lumenrest.app"
                && plist?["ProgramArguments"] as? [String] == [path]
                && plist?["RunAtLoad"] as? Bool == true
                && keepAlive == ["SuccessfulExit": false]
                && plist?["ThrottleInterval"] as? Int == 5
                && plist?["ProcessType"] as? String == "Interactive"
                && plist?["LimitLoadToSessionType"] as? String == "Aqua",
            "LaunchAgent plist encodes KeepAlive SuccessfulExit=false and ThrottleInterval=5"
        )
    } catch {
        check(false, "LaunchAgent KeepAlive plist check threw: \(error)")
    }

    // 6. FocusEngine.resumeBreak
    let cal = makeCalendar()
    let clock = ManualClock(currentDate: makeDate(year: 2026, month: 12, day: 29, hour: 11, minute: 0, calendar: cal), calendar: cal)
    let engine = FocusEngine(clock: clock)
    engine.resumeBreak(kind: .long, remainingSeconds: 45, totalSeconds: 300)
    if case let .onBreak(kind, remaining, total, _, _) = engine.phase {
        check(kind == .long && abs(remaining - 45) < 0.001 && abs(total - 300) < 0.001,
              "FocusEngine.resumeBreak restores active break phase and remaining duration")
    } else {
        check(false, "FocusEngine.resumeBreak did not enter .onBreak")
    }
    clock.advance(by: 45)
    engine.tick(idleSeconds: 0)
    check(engine.phase == .focusing && engine.stats.currentDay.completedBreaks == 1,
          "Resumed break completes after remaining duration")
}

if failedChecks == 0 {
    print("CoreChecks PASSED: \(totalChecks)/\(totalChecks) assertions passed.")
    exit(0)
} else {
    print("CoreChecks FAILED: \(failedChecks)/\(totalChecks) assertions failed.")
    exit(1)
}

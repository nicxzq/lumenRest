# LumenRest for Windows

From the project root on Windows, in a Swift and Windows SDK environment:

```powershell
swift build --configuration release --product LumenWindows
swift run --configuration release CoreChecks
$bin = swift build --configuration release --show-bin-path
& (Join-Path $bin LumenWindows.exe)
```

Open **LumenRest** in the Windows notification area, including the overflow area if Explorer places it there. The tray menu shows the current phase and today's totals. It provides instant rest, a one-hour pause, a manual meeting switch, and settings. Opening LumenRest again asks the existing instance to show its tray menu. **Ctrl+Alt+Shift+R** resets the current round and suspends the software tint if Windows grants the hotkey registration.

Settings and daily statistics live in `%LOCALAPPDATA%\LumenRest` under the current account. Tray settings are written immediately. Statistics are saved every 30 seconds and on session suspension and clean exit, subject to the shared 30-day history limit. To edit custom rhythms, idle thresholds, pre-break duration, arbitration or the fullscreen list, use **Settings → Open settings.json**, then **Reload settings.json**. The shared field `excludedFullscreenBundleIDs` holds Windows executable basenames such as `vlc.exe` on this platform. Matching ignores case. If power or the process is lost, up to one checkpoint interval of changes can be lost.

For a short pre-break and rest walkthrough, start with these fields in the existing settings JSON:

```json
{
  "preset": {
    "custom": {
      "focusSeconds": 20,
      "shortBreakSeconds": 12,
      "longBreakSeconds": 30,
      "roundsBeforeLongBreak": 2
    }
  },
  "preBreakDurationSeconds": 8
}
```

## Windows behavior and limits

- Session idle timing uses `GetLastInputInfo`. Background Raw Input supplies the elapsed time since a keystroke and new Esc presses. LumenRest retains timing and Esc state only. Keyboard grace and double Esc depend on successful registration. Session notifications handle lock, unlock and disconnect when registration succeeds. Power broadcasts handle sleep and resume.
- LumenRest checks Windows audio capture sessions and the current user's camera-use indicators periodically without opening either device. Camera detection depends on the system's availability of its usage indicators. **Meeting mode** can also be set manually. The shared cooldown applies after the detected and manual meeting states clear. Capture-session coverage still needs Windows verification.
- Window bounds approximate foreground fullscreen state. The exclusion policy can defer or use a primary-monitor corner window. Process query failures and fullscreen technologies that bypass normal desktop composition can limit detection or overlay visibility. Secure desktops are outside the overlay's scope.
- Rest uses topmost, nonactivating Win32 windows and a day/night GDI gradient. The primary display has the clock, guidance and controls. Other displays show the background. Display or work-area changes rebuild the windows. Long rests offer breathing text and a Windows lock action. In gentle mode, double Esc within 0.5 seconds skips rest. Enforced rest offers a mouse hold for emergency exit.
- The tray supports a progress ring with countdown tooltip, a ring without a countdown, or a static application icon. The app provides English and Simplified Chinese, a native preferences window, and a first-use tray notification. Rest backgrounds include sky, aurora, stars, a clock and a custom image. The rest controls are pointer-driven. Blur, animation and accessibility parity are pending.
- EyeShield uses app-owned Magnification windows for software tint and dimming. Where the color transform is unavailable, it can use a click-through dimming layer. The color path supports per-display temperature and brightness calibration under **Color and brightness → Display calibration**. It evaluates the shared manual, timed and wake-anchor modes. The optional sunrise and sunset mode requests Windows system location and uses the fixed schedule until location is available. The app removes its filters during pre-break or rest, on lock or sleep, and when a configured color-sensitive executable is foreground. The optional Night light yield uses a read-only interpretation of known Windows state data. If that data is unavailable, LumenRest follows its own schedule. Windows must confirm tint behavior on physical displays, HDR and capture-sensitive content.
- The sign-in toggle is available in the tray and preferences. Both read the current user’s Windows Run registry key to determine whether this installation starts at sign-in.

## Desktop verification pending

Use Windows 10 (version 1703 or later) or Windows 11 with Explorer and the Swift runtime. Build and run the two commands above, then check the following on a desktop session:

1. Open the tray from the mouse and keyboard, change a setting, quit and relaunch. Restart Explorer and verify that the tray entry returns. Launch a second instance. Verify sign-in startup with the toggle enabled and disabled.
2. Verify an idle pause and resume, idle reset, lock/unlock, sleep/wake, midnight rollover and statistics after relaunch.
3. Exercise the pre-break actions, typing grace and deferral limits. Toggle meeting mode across a due break and wait through cooldown. Configure an excluded fullscreen executable and try both corner and deferral policies.
4. Verify full and corner rest, double Esc, early finish, enforced press-and-hold, emergency hotkey and long-break lock. Test two monitors with different DPI and a monitor on the left of the primary, then reconnect one during rest. Verify that closing the rest windows leaves the foreground app usable.

5. Exercise software tint and dimming on SDR and HDR with multiple monitors. Check foreground exclusions and verify that the tint clears on rest, lock, sleep, the emergency hotkey, normal exit and process termination.

The development host is macOS. The Windows Swift sources and manifest were parsed for the Windows target. A Windows SDK type-check, link, desktop run, installer run and resource measurements require a Windows environment.

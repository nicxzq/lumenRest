# LumenRest

[简体中文](README.md) · **English**

[Download v1.0.0 preview](https://github.com/nicxzq/lumenRest/releases/tag/v1.0.0)

A lightweight native eye-care and break-reminder app for macOS 12.7.6+ and Windows x64. Both editions live on `main` and share the Swift core.

## Features

- **Eye Shield (Hardware Gamma LUT & Schedules)**
  - Writes a 256-sample color-temperature (`1900K–6500K`) and software-brightness (`35%–100%`) curve via `CGSetDisplayTransferByTable`, with a click-through `FallbackDimmingOverlay` for incompatible external displays.
  - Supports **Wake-based**, **Timed schedule**, **Sunrise & Sunset** (offline NOAA solar math + opt-in local CoreLocation), and **Manual** modes, plus dark-room brightness coupling and per-display calibration offsets.
  - Built-in Night Shift conflict detection (prompt or auto-yield), automatic color-critical app suspension (Photoshop, Lightroom, Final Cut, DaVinci Resolve, plus custom allowlists), and a global emergency reset hotkey (`Cmd + Ctrl + Option + R`).
- **Focus & Break Engine**
  - Built-in **20-20-20**, **Pomodoro**, **Deep Work**, and **Custom** rhythms, plus independent subtle blink reminders.
  - Dual-threshold idle detection (pause timer at `T1`, count as a natural break at `T2` or on screen lock/sleep) with idle tracking suspended during breaks.
  - Smart **BreakArbiter** respects camera/microphone meetings (`CoreAudio` / `CoreMediaIO`), active typing grace, and full-screen app policies (overlay, allowlisted corner HUD, or defer up to a configurable cap).
- **Aesthetic Multi-Screen Break Overlays**
  - Borderless `nonactivatingPanel` overlays that cover native macOS full-screen Spaces without switching Spaces, with **Dynamic Sky**, **Aurora Wave**, **Starlight Field**, **Minimal Flip Clock**, and **Custom Image** backdrops.
  - Supports **Skippable** mode (double-`Esc` / snooze / end early) and **Enforced** mode (5-second hold-to-exit escape and lock-screen prompt).
- **Lightweight & Self-Contained**
  - Single-instance lock (`flock` + activation handoff), 3-step interactive onboarding, live Chinese/English switching (`Follow System` / `简体中文` / `English`), and optional `LaunchAgent` startup.
  - The native Windows Swift/WinSDK edition has passed CI packaging and launch checks. See the [Windows verification checklist](docs/windows-verification.md) for desktop and hardware tests.

## Requirements & Building (macOS)

- **macOS 12.7.6+** (`x86_64` or `arm64`)
- Xcode Command Line Tools (`Swift 5.7+`; full `Xcode.app` is not required)

On machines where CLT misses `PackageDescription.swiftmodule` for `swift build`, use the direct `swiftc` build script:

```bash
# Debug build & run unit checks
./scripts/build.sh debug
./.build/debug/CoreChecks

# Release build & run unit checks
./scripts/build.sh release
./.build/release/CoreChecks

# Dry-display UI & memory smoke test
LUMEN_DRY_DISPLAY=1 ./.build/release/LumenApp --ui-smoke
```

To build the self-signed app bundle and DMG (`dist/LumenRest.app` and `dist/LumenRest.dmg`):

```bash
./scripts/package.sh
```

## Project Layout

```text
Package.swift        # Selects the platform targets and shared core
Sources/
├── LumenCore/       # Pure Swift state machine, BreakArbiter, EyeShieldModel, SolarSchedule, Settings
├── LumenDisplay/    # Multi-display Gamma LUT engine, fallback overlay, Night Shift monitor, Carbon hotkey
├── LumenSensors/    # Idle time, CoreAudio/CoreMediaIO meeting detection, allowlists, sleep/lock events
├── LumenApp/        # LSUIElement menu bar shell, popover, preferences, solar location, break overlays
├── LumenWindows*/   # Windows tray app and WinSDK interop modules
├── LumenSpike/      # Phase 1 low-level API & footprint spike probe
└── CoreChecks/      # Deterministic assertion test suite
scripts/             # Per-platform build and packaging entry points
packaging/           # macOS bundle metadata and Windows installer configuration
.github/workflows/   # Per-platform GitHub Actions workflows
dist/                # Local build output, ignored by Git
```

## Automated packages

Pushes to `main`, pull requests targeting `main`, and pushes of `v*` tags build the same source revision on both platforms. Each workflow also supports manual runs. After checks pass, download the matching package from the workflow run's **Artifacts** section.

| Platform | Artifact | Packages |
| --- | --- | --- |
| macOS Apple Silicon | `LumenRest-macos-arm64` | `LumenRest-macos-arm64.dmg` |
| macOS Intel | `LumenRest-macos-x86_64` | `LumenRest-macos-x86_64.dmg` |
| Windows x64 | `LumenRest-windows-x64` | Portable ZIP and Inno Setup EXE |

Before tagging a tested `main` commit, update `CFBundleShortVersionString` and `CFBundleVersion` in `packaging/Info.plist`. The Windows installer reads its version from `CFBundleShortVersionString`. Use the matching `vX.Y.Z` tag to build release candidates for all platforms. Publishing those files as a GitHub Release is a separate step. The macOS app is ad-hoc signed and the Windows installer is unsigned.

## Docs & Feedback

- Design spec: `docs/superpowers/specs/2026-12-17-lumenrest-design.md`
- Phase 1 spike report: `docs/phase1-spike-report.md`
- Website: [carlxu.cn](https://carlxu.cn)
- Feedback: `xzq123@gmail.com`

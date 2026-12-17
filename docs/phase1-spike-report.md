# Phase 1 可行性尖峰实测报告（macOS 12.7.6）

- **测试日期**：2026-12-17
- **测试环境**：
  - OS：`macOS 12.7.6`（Build `21H1320`，`x86_64`）
  - 编译器：`Apple Swift version 5.7.2 (swiftlang-5.7.2.135.5 clang-1400.0.29.51)`
  - SDK：`/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk`（`MacOSX13.1.sdk`）
- **验证目标**：`Sources/LumenSpike/main.swift`

---

## 1. 实测命令与原始输出

### 1.1 工具链构建实测（SwiftPM vs `swiftc`）

#### SwiftPM 直接调用实测（发现环境缺陷）
```bash
swift build -c debug
```
实际输出：
```text
error: 'lumenrest': Invalid manifest
/Users/carlxu/github/lumenrest/Package.swift:2:8: error: no such module 'PackageDescription'
import PackageDescription
       ^
```
原因定位：
```bash
ls -la /Library/Developer/CommandLineTools/usr/lib/swift/pm/ManifestAPI
pkgutil --files com.apple.pkg.CLTools_Executables | grep -i ManifestAPI
```
输出显示本机 CLT 14.2 仅安装了 `libPackageDescription.dylib`，缺失 `PackageDescription.swiftmodule`，导致 `swift build` / `swift run` 在解析任何 `Package.swift` 清单时即报 `no such module 'PackageDescription'`（无完整 `Xcode.app`）。

#### `swiftc` 兜底构建实测（`scripts/build.sh`）
```bash
./scripts/build.sh debug && ./.build/debug/CoreChecks && ./.build/debug/LumenApp
```
实际输出：
```text
[build.sh] Building LumenRest (debug, target=x86_64-apple-macosx12.0)...
[build.sh] Build succeeded: .build/debug/{LumenApp,CoreChecks,LumenSpike}
CoreChecks PASSED: 89/89 assertions passed.
LumenRest App skeleton (Phase 1/1)
```

---

### 1.2 三项底层行为尖峰实测（`LumenSpike`）

执行命令：
```bash
./.build/debug/LumenSpike
```

实际完整输出：
```text
=== Spike 1: CGSetDisplayTransferByTable + kill -9 + CGDisplayRestoreColorSyncSettings ===
[1/5] Baseline LUT: err=0 samples=256 RGB_last=(1.0000, 1.0000, 1.0000)
[2/5] Child reported: CHILD_LUT_APPLIED setErr=0 err=0 samples=256 RGB_last=(0.8500, 0.5557, 0.2914)
[3/5] Parent readback while child alive: err=0 samples=256 RGB_last=(0.8500, 0.5557, 0.2914)
[4/5] Sent SIGKILL to child pid=22571, terminationStatus=9, reason=2
[4b/5] Readback 1.5s after kill -9: err=0 samples=256 RGB_last=(1.0000, 1.0000, 1.0000)
       -> Auto-restored by macOS after kill -9? YES
[5/5] Readback after CGDisplayRestoreColorSyncSettings(): err=0 samples=256 RGB_last=(1.0000, 1.0000, 1.0000)
       -> Restored to baseline? YES

=== Spike 2: Idle Sensor, CoreAudio/CoreMediaIO, NSPanel + NSVisualEffectView Footprint ===
[Memory] Process start phys_footprint: 1.50 MB
[Sensor] CGEventSource.secondsSinceLastEventType: 276.440 s
[Sensor] CoreAudio input devices: 1, anyRunning=false
[Sensor] CoreMediaIO camera devices: 1, anyRunning=false
[Memory] After NSApplication.shared(.accessory): 2.86 MB
[UI] NSPanel created: level=1000 (screenSaver=1000), material=fullScreenUI, blendingMode=behindWindow, frame=1280x800
[Memory] With active fullscreen NSPanel + NSVisualEffectView: 3.87 MB
[Memory] After releasing NSPanel: 3.86 MB
```

---

## 2. 结论与 Phase 2 架构决策

| 验证项 | 实测结果 | 对 Phase 2 的指导结论 |
|---|---|---|
| **Gamma LUT + `kill -9` 自动还原** | 子进程写入 2700K/0.85 LUT (`0.8500, 0.5557, 0.2914`) 后被 `SIGKILL` 强杀，1.5s 后系统自动还原至 `(1.0000, 1.0000, 1.0000)`；`CGDisplayRestoreColorSyncSettings()` 亦 100% 恢复原厂基线 | **无需独立常驻 Watchdog 守护进程**。保留启动/退出调用 `CGDisplayRestoreColorSyncSettings()` + 全局应急热键复位即可，既安全又省内存 |
| **空闲与硬件会议传感（零权限）** | `CGEventSource.secondsSinceLastEventType` 正常返回空闲秒数（`276.440 s`）；CoreAudio（1 路输入设备）与 CoreMediaIO（1 路摄像头）只读查询 `DeviceIsRunningSomewhere` 成功，无任何隐私弹窗 | `LumenSensors` 可完全以只读 API 实现空闲检测与会议硬件感知，符合“零权限骚扰”原则 |
| **`NSPanel` + `NSVisualEffectView` 与内存基线** | `NSApplication(.accessory)` 常驻 **2.86 MB**；挂载全屏 `1280x800` `NSPanel(.screenSaver, [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle])` + `NSVisualEffectView(.fullScreenUI, .behindWindow)` + `CAGradientLayer` 峰值 **3.87 MB** | 远低于设计规格的常驻 `< 30 MB`、峰值 `< 45 MB` 红线，具备充裕的视觉美学余量 |
| **构建方式（macOS 12.7.6 CLT 14.2）** | `Package.swift` 已按 `swift-tools-version: 5.7` 完整声明，但本机 CLT 缺失 `PackageDescription.swiftmodule` 导致 `swift build` 报错；`scripts/build.sh` 直接调用 `swiftc` 零依赖构建全部 6 个目标通过 | 保留 `Package.swift` 兼容标准 Xcode/SwiftPM 环境；在本机 CLT 环境下使用 `./scripts/build.sh [debug|release]` 完成日常开发与后续 `.app`/`.dmg` 打包，或由 Caesar 决定是否重装完整 CLT/Xcode 修复 `PackageDescription.swiftmodule` |

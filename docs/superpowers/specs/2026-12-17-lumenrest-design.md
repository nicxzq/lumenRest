# LumenRest 设计规格说明书（Design Spec）

- **文档版本**：v1.0
- **创建日期**：2026-12-17
- **项目归属**：`DEV-LAB`（独立仓 `/Users/carlxu/github/lumenrest`）↔ 知识库入口 `01_PROJECTS/生活/近视防控/README.md`
- **目标平台**：macOS 12.7.6+（x86_64 / arm64 原生支持，仅依赖 Xcode Command Line Tools Swift 5.7.2 + SwiftPM，无需完整 Xcode.app）

---

## 1. 产品定位与 JTBD

- **JTBD（进度）**：从“长时间盯屏忘休息、夜间高亮度眩光刺眼、现有护眼工具要么厚重耗内存（Electron 100MB+）、要么闭源收费且不支持 macOS 12、要么在全屏/会议/打字时粗暴打断”的状态，迁移到“常驻内存 < 30MB、美观克制、全屏 Space 不失效、能自动识别离开与会议、兼具科学护眼调色温/降亮与温柔节奏休息”的日常桌面陪伴体验。
- **核心设计原则**：
  1. **美学第一**：以温润克制的天空/极光渐层 + 原生系统级毛玻璃（`NSVisualEffectView`）+ 柔和呼吸光环为核心视觉语言，拒绝弹窗广告与粗糙提示框。
  2. **极致轻量**：纯原生 Swift + AppKit + CoreAnimation（不使用 Electron/WebView，不用高开销 SwiftUI 主容器），常驻 footprint **< 30MB**，休息遮罩期峰值 **< 45MB**，休息结束立即释放遮罩窗口。
  3. **零权限骚扰**：不申请“屏幕录制”权限（不用桌面截屏 API）、不申请“辅助功能”权限（不用键盘内容监听器）、不申请“定位”权限（用起床时间锚定与手动日程计算渐进色温曲线）。

---

## 2. 系统架构与模块边界（4 + 1 模块）

使用 Swift Package Manager（`platforms: [.macOS(.v12)]`）划分为 5 个独立 Target：

```text
Sources/
├── LumenCore/       # 纯 Swift 状态机、仲裁器(Arbiter)、色温日程算法、统计存储（零 AppKit 依赖）
├── LumenDisplay/    # 多屏 Gamma LUT 色温+降亮渲染、外接屏软件暗化兜底、热插拔与复位保护
├── LumenSensors/    # 双阈值空闲检测、CoreAudio/CoreMediaIO 会议感知、全屏/前台 App 白名单、睡眠锁屏监听
├── LumenApp/        # LSUIElement 菜单栏进度环、NSPopover 极简控制台、10 秒预告浮窗、全屏多屏 NSPanel 休息遮罩
└── CoreChecks/      # 自建轻量可执行断言套件（替代 XCTest，因 CLT 无 XCTest）
```

### 2.1 `LumenCore`（纯状态机与仲裁核心）

所有时间推进基于单调时钟（`mach_continuous_time` / 注入 `Clock` 协议），与系统 UI 解耦，支持全确定性单测。

- **双轴独立运行**：
  1. **护眼色彩引擎（EyeShield）**：输出目标 `(kelvin: Int, brightness: Double, active: Bool, suppressedReason: String?)`。
     - 色温范围：`1900K – 6500K`；软件亮度下限固定为 `0.35`（35%），防止误调成纯黑屏。
     - **渐进节律曲线**：支持「手动固定」「日间/夜间定时」「起床时间锚定（Wake-up Anchor）」三种模式；按起床时间倒推睡前 2 小时渐进滑落至暖色温（如 2700K），并按**暗室双低联动**同步下调软件亮度，避免夜间白底高对比眩光。
  2. **用眼休息引擎（FocusEngine）**：统一为**多段节律引擎**，内置预设并支持自定义（小时/分钟/秒）：
     - `20-20-20`：专注 `20m` → 短休 `20s`
     - `番茄专注`：专注 `25m` → 短休 `5m`（每 4 轮触发 1 次 `15m` 长休）
     - `深度工作`：专注 `50m` → 短休 `10m`
     - `眨眼微提示`：独立轻节律（默认每 `8m` 触发一次 2 秒无焦点边缘呼吸提示）
- **双阈值空闲规则（解决日常用电脑自动计时的精确性）**：
  - 每天首次检测到用户操作即开始当日累计；跨自然日自动归档清零当日计时器（保留最近 30 天 JSON 轻历史）。
  - **关键边界（防死锁）**：当状态机处于 `onBreak`（休息中）时，**暂停空闲检测**，避免休息不碰鼠标导致本轮被误判定为离开并重置。
  - 仅在 `focusing` 阶段监测 `idleSeconds`：
    - 达到短阈值 `T1`（默认 **3 分钟**）→ 进入 `awayPaused` 状态，**冻结计时**（不推进也不清零）。
    - 恢复键鼠操作 → 立即恢复 `focusing` 累计。
    - 连续无操作达到长阈值 `T2`（默认 **10 分钟**，且强制 `T2 >= 当前预设休息时长`）或系统触发锁屏/睡眠 → 记为一次**自然休息**，清空本轮专注累计（`focusElapsed = 0`），保留当日累计用眼时长与休息次数。
- **仲裁器（`BreakArbiter`）**：纯函数输入当前传感器快照（`isInMeeting`, `isFullscreenApp`, `isFrontmostExcluded`, `secondsSinceLastKeystroke`, `snoozeCount`, `totalDeferredSeconds`, `enforcementMode`），输出明确决策：
  - **会议中（摄像头或麦克风硬件占用）**：挂起休息弹窗，会议结束后冷却 **60 秒**再评估触发。
  - **打字流宽限**：进入休息前 **10 秒**弹出底部轻量预告胶囊；若最后 5 秒仍有高频输入，自动宽限至多 **30 秒**再落幕，避免中断思路。
  - **全屏应用/视频/游戏**：检测到全屏且处于延后配额内时，可按用户偏好选择「全屏穿透落幕（默认开启，满足“全屏模式时也不影响”）」或「对白名单视频/游戏 App 自动退避为角落轻 HUD」。
  - **延后上限（防护眼失效）**：因会议/打字/全屏连续延后设累计上限（默认 **15 分钟**）；达到上限后若非会议硬件占用，强制给出高醒目预告并进入休息周期。

### 2.2 `LumenDisplay`（护眼色彩与安全恢复）

- **主路径（硬件 Gamma LUT）**：通过 `CGSetDisplayTransferByTable` 将色温矩阵（Blackbody 近似 RGB 缩放）与软件亮度曲线合成为 256 采样点 LUT 写入各 `CGDirectDisplayID`（已在本机 macOS 12.7.6 实测通过：`err=0, samples=256`）。
- **兜底路径（外接不兼容屏）**：针对 DisplayLink / AirPlay / Sidecar 等硬件 LUT 不生效的显示器，若写入或回读不响应，则自动降级为该屏幕专属的纯透传半透明暗化层（`NSWindow` with `ignoresMouseEvents = true`, `.screenSaver - 1` 层级）。
- **多屏配置与热插拔**：以 `CGDisplayCreateUUIDFromDisplayID` 为键保存每块屏幕校准偏移；注册 `CGDisplayRegisterReconfigurationCallback` 及系统唤醒通知（`NSWorkspace.didWakeNotification`），500ms 防抖后自动重应用色温。
- **三层色彩恢复机制**：
  1. **系统级退避**：正常退出（`applicationWillTerminate`）与每次启动初始化均调用 `CGDisplayRestoreColorSyncSettings()`；Phase 1 尖峰实测 `kill -9` 强退后系统色彩恢复表现以决定是否需要轻量 Watchdog。
  2. **Night Shift 冲突感知**：只读探查 `CoreBrightness` 状态（或系统色温变化），若检测到系统 Night Shift 正在启用，则在菜单栏面板顶部温柔提示冲突，提供“一键暂避/切换至 LumenRest 接管”选项，避免双重叠黄。
  3. **全局应急复位热键**：通过 Carbon `RegisterEventHotKey` 注册热键（默认 `Cmd + Ctrl + Option + R`），无需辅助功能权限即可一键瞬间还原原厂色彩并退出遮罩。

### 2.3 `LumenSensors`（轻量只读传感器）

- **空闲时间**：`CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)`（本机实测无需任何隐私授权）。
- **硬件级会议检测**：参考 MIT 开源项目 `fikrikarim/repose`，监听 `CoreMediaIO`（`kCMIOHardwarePropertyDevices` + `kCMIODevicePropertyDeviceIsRunningSomewhere`）与 `CoreAudio` 麦克风设备运行态，零日历权限、自动覆盖 Zoom / 腾讯会议 / 飞书 / FaceTime / Teams / Slack。
- **全屏与专业软件检测**：通过 `NSWorkspace.shared.frontmostApplication?.bundleIdentifier` 匹配用户白名单（如 Photoshop / Lightroom / Final Cut / DaVinci Resolve / 全屏播放器），在专业色彩软件前台时自动临时挂起暖色温滤镜。
- **休眠与锁屏监听**：订阅 `NSWorkspace.willSleepNotification` / `didWakeNotification` 及分布式锁屏通知 `com.apple.screenIsLocked` / `screenIsUnlocked`。

### 2.4 `LumenApp`（极简美学与全屏 Space 兼容）

- **纯 AppKit 常驻壳**：`Info.plist` 设置 `LSUIElement = true`（无 Dock 图标），状态栏展示「极简进度环 + 等宽数字倒计时」（支持完整/紧凑/纯图标三态，点击呼出 `NSPopover` 面板）。
- **NSPopover 极简控制台**（宽 ~310pt）：
  - 顶部：当前状态标签 + 节律切换（20-20-20 / 番茄 / 自定义）+ 护眼开关
  - 中部：色温滑块（6500K ↔ 1900K）+ 软件亮度滑块（100% ↔ 35%）+ 快捷预设（办公/夜间/暗室低蓝光）
  - 底部：今日用眼时长、已完成休息、自然离开次数、一键「立即休息 / 暂停 1 小时 / 偏好设置」
- **休息前 10 秒预告胶囊**：屏幕底部居中或右上角轻悬浮毛玻璃胶囊（`nonactivatingPanel`，不抢当前输入焦点），展示倒计时「10s 后进入远眺休息」，提供「立即休息」「推迟 1m / 5m」「跳过本次」。
- **多屏全屏美学休息遮罩（全屏 Space 不打断）**：
  - 每块显示器创建一个 `NSPanel`：
    - `styleMask: [.borderless, .nonactivatingPanel]`
    - `level = .screenSaver`（`1000`，确保覆盖全屏视频/浏览器/PPT/IDE Space）
    - `collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]`（本机实测通过，不触发 macOS Space 自动切换）
  - **视觉层级（美学第一）**：
    - 底层：系统原生 `NSVisualEffectView(.fullScreenUI, .behindWindow)` 融化当前桌面 + 随日夜变化的低饱和度天空/极光 `CAGradientLayer`。
    - 主屏中心：极简大字号远眺引导语（如“将目光投向 6 米外远方”）、呼吸节奏圆环（长休时 4s 吸 / 6s 呼，CoreAnimation 驱动 60fps 零 CPU 锯齿）、等宽数字倒计时与当前时钟。
    - 副屏：仅保留静谧毛玻璃天空渐层，保持克制与低视觉噪声。
  - **双模式控制（默认温和、可切强制）**：
    - **可跳过模式（默认）**：支持点击「延后 1 分钟」「跳过休息」「提前结束」，或按两下 `Esc` 跳过。
    - **强制模式**：隐藏普通跳过按钮，仅在底部提供极克制的**「长按 5 秒紧急退出」**环形按钮（防演示或线上故障卡死）；长休阶段另提供「一键锁屏起身」按钮。
  - **内存与显存回收**：休息结束执行 0.4s 淡出动画后立即 `orderOut` 并释放所有遮罩 `NSPanel` 与图层对象，确保回到常态 < 30MB。

---

## 3. 验收标准（Definition of Done）

1. **构建与启动**：本机 `macOS 12.7.6` 仅用 `swift build -c release` + 打包脚本生成 `LumenRest.app` 与 `LumenRest.dmg`，本地自签可正常双击启动。
2. **内存与性能**：`footprint` / `vmmap` 实测常态运行驻留内存 **< 30MB**，全屏遮罩展示期间峰值 **< 45MB**，休息退出后内存回落。
3. **全屏与多屏验证**：在系统原生全屏 Space（如 Safari/视频全屏）下触发预告与休息遮罩，不切屏、稳定覆盖；多显示器拔插后色彩与遮罩正常重布局。
4. **色彩安全**：`CGSetDisplayTransferByTable` 正常调节色温与亮度，退出或触发全局复位热键后 100% 还原原厂色彩；完成 `kill -9` 强退色彩表现实测记录。
5. **逻辑与单测**：`CoreChecks` 覆盖双阈值空闲、休息中防误重置、会议/打字流仲裁、跨日统计与色温曲线全部核心用例且 100% 通过。
6. **独立验收**：每个 Phase 结束后经 Roman Legion 异构 `Posca`（`legion run posca --against <cli>`）核对产物与实测日志后记账。

---

## 4. 分阶段执行路线

| 阶段 | 目标 | 关键验证点 |
|---|---|---|
| **Phase 1（底座尖峰 + Core）** | 搭好 SwiftPM 四模块骨架；完成 `LumenCore` + `CoreChecks`；用最小验证程序实测 `kill -9` Gamma 恢复、全屏 Space `NSPanel` 覆盖、硬件会议传感与常驻内存基线 | `swift run CoreChecks` 全绿；实测全屏 Space 覆盖与 `kill -9` 恢复行为 |
| **Phase 2（核心功能闭环）** | 实现完整 `LumenDisplay`（LUT + 兜底遮罩 + 白名单退避 + 热键复位 + Night Shift 提示）、`LumenSensors`、菜单栏 `NSPopover`、10s 预告胶囊、双模式美学休息遮罩（天空/毛玻璃 + 呼吸圆环 + 长按 5s 逃生） | 端到端手动实操所有模式、全屏、热插拔与双阈值空闲 |
| **Phase 3（打磨、打包与验收）** | 补齐偏好设置窗口、开机自启（`LaunchAgent`）、应用图标、眨眼微提示、内存压测与跨 CLI `Posca` 独立验收，输出 `.app` + `.dmg` | `footprint < 30MB`、Posca `PASS (6/6)`、任务台账闭环 |

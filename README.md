# LumenRest

**简体中文** · [English](README.en.md)

[下载 v1.0.0 预览版](https://github.com/nicxzq/lumenRest/releases/tag/v1.0.0)

LumenRest 是一款轻量的原生护眼与休息提醒应用，支持 macOS 12.7.6 及以上版本和 Windows x64。两个版本共用 Swift 核心，分别通过 macOS 菜单栏和 Windows 系统托盘操作。

## 下载安装

打开 [v1.0.0 发布页](https://github.com/nicxzq/lumenRest/releases/tag/v1.0.0)，在 **Assets** 中选择对应的文件。

| 平台 | 文件 | 用法 |
| --- | --- | --- |
| Windows x64 安装版 | `LumenRest-windows-x64-setup.exe` | 双击安装 |
| Windows x64 便携版 | `LumenRest-windows-x64.zip` | 将整个 ZIP 解压到同一目录，再双击 `LumenRest.exe` |
| macOS Apple Silicon | `LumenRest-macos-arm64.dmg` | 打开 DMG，将 LumenRest 拖入「应用程序」 |
| macOS Intel | `LumenRest-macos-x86_64.dmg` | 打开 DMG，将 LumenRest 拖入「应用程序」 |

Windows 成品包已包含 Swift 和 Visual C++ 运行库，无需另行安装开发工具。macOS 应用采用 ad-hoc 签名，Windows 安装器未签名。Windows 已通过 CI 的便携版启动、安装版启动和卸载检查，真实桌面和显示器交互仍待[验收](docs/windows-verification.md)。

## 主要功能

- **护眼调节**：根据起床时间、固定时段或当地日出日落调整屏幕色温和亮度，也可手动设置。macOS 版支持逐屏校准及 Night Shift 冲突提示。
- **专注与休息**：内置 20-20-20、番茄钟、深度工作和自定义节律，可单独开启眨眼提醒。根据空闲、会议和全屏状态调整提醒时机。
- **休息屏保**：提供动态天空、极光、星空、翻页时钟和自定义图片等背景，可设置跳过或强制休息模式。
- **日常使用**：支持简体中文、英文和跟随系统，可设置登录时自动启动。

## 从源码构建

### macOS

安装 Xcode Command Line Tools（Swift 5.7 或更新版本），然后在仓库根目录运行：

```bash
./scripts/build.sh release
./.build/release/CoreChecks
./scripts/package.sh
```

打包产物位于 `dist/LumenRest.app` 和 `dist/LumenRest.dmg`。

### Windows x64

安装 Swift 工具链、MSVC C++ Build Tools 和 Windows SDK。当前 CI 使用 Swift 6.4.1。源码编译、便携版打包和安装版的步骤见 [Windows 构建与验收](docs/windows-verification.md)。

## 仓库结构与打包

`Package.swift` 按平台选择目标。`Sources/LumenCore` 存放共享逻辑，`Sources/LumenApp` 存放 macOS 应用，`Sources/LumenWindows*` 存放 Windows 应用和 WinSDK 模块。平台打包脚本位于 `scripts/`，本地安装包输出到 `dist/`。

推送到 `main`、创建面向 `main` 的拉取请求或推送 `v*` 标签时，[GitHub Actions](https://github.com/nicxzq/lumenRest/actions) 会构建两个平台。开发构建可从运行页的 **Artifacts** 下载，公开版本可从 [Releases](https://github.com/nicxzq/lumenRest/releases) 下载。版本号和打包细节见 [英文文档](README.en.md#automated-packages)。

## 文档与反馈

- [设计文档](docs/superpowers/specs/2026-12-17-lumenrest-design.md)
- [Windows 验收清单](docs/windows-verification.md)
- [项目作者网站](https://carlxu.cn)
- 反馈邮箱：xzq123@gmail.com

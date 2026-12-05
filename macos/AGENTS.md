# AGENTS.md — macOS 平台工程

本目录管理 macOS 平台原生 Cocoa/Flutter 宿主工程。

## 规则与约束

- **权限与沙盒**：`Runner/DebugProfile.entitlements` 与 `Runner/Release.entitlements` 严格保留 `com.apple.security.app-sandbox`（禁用 `com.apple.security.temporary-exception.sbpl` 等私有例外，也不引入任何沙盒目录迁移逻辑）；麦克风权限（`NSMicrophoneUsageDescription`）与网络权限（`com.apple.security.network.client`、`com.apple.security.network.server`）在 Entitlements 与 `Info.plist` 中维护，Hardened Runtime 下必须保证 Rust 原生动态库正确签名。
- **全局快捷键与本地调试签名**：全局快捷键在 App Sandbox 内通过 `Runner/MainFlutterWindow.swift` 的 Listen-Only `CGEventTap` 实现只观察不吞输入，按当前绑定按需订阅键盘事件与鼠标侧键（`otherMouseDown` / `otherMouseUp`，仅 Mouse 4 / Mouse 5，事件掩码变化时重建 tap），依赖系统「输入监控」（Input Monitoring）权限（禁止使用需要辅助功能权限的 `NSEvent.addGlobalMonitorForEvents`）。本地调试构建须使用固定签名证书，避免每次重新编译导致代码签名变化、从而使 TCC 输入监控授权失效。
- **构建适配**：支持 Apple Silicon (`arm64`) 与 Intel (`x86_64`) 双架构；Opus 与 cpal 音频依赖由系统 AudioUnit 与 CoreAudio 框架支持。
- **窗口与标题栏**：采用无边框与内容融合设计，窗口自绘顶栏避免与系统红绿灯按钮重叠。
- **菜单栏托盘与关闭至托盘**：`Runner/MainFlutterWindow.swift` 通过 `NSStatusBar.system.statusItem` 以 `18x18 pt` 单色模板图（`isTemplate = true`）提供五态语音状态菜单栏托盘，并在 `windowShouldClose`（含 `Cmd+W`）拦截主窗口关闭（全屏态先退出全屏并在 `didExitFullScreenNotification` 复核 `shouldKeepRunningInTray` 后再 `orderOut(nil)` 避免残留黑屏 Space）；`Runner/AppDelegate.swift` 通过 `applicationShouldTerminateAfterLastWindowClosed`、`applicationShouldHandleReopen` 与 `applicationShouldTerminate` 分别保证托盘常驻、Dock 唤回与 `Cmd+Q` / Dock 显式退出。

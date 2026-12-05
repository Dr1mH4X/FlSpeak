# Agent Note: 桌面系统托盘与关闭至托盘架构

Status: implemented

## Problem

桌面语音客户端在关闭主窗口后常需常驻后台保持语音频道在线，同时在不增加第三方 pub 托盘插件与 Linux CI 额外系统构建依赖的前提下，跨 Windows、macOS、Linux 三端稳定处理窗口关闭拦截、显式退出、全屏隐藏恢复、单实例唤醒、无托盘宿主环境的防后台僵尸进程降级，并与两阶段低占用休眠状态机严密闭环。

## Decision

在三端原生宿主实现一等系统托盘与关闭拦截，通过 `flspeak/tray` 通道与 `lib/core/platform/desktop_tray.dart` 中的 `DesktopTrayController`（`desktopTrayProvider`）对接，复用 `flspeak/window` 与 `AppPowerModeController`（`appPowerModeProvider`）完成低占用休眠闭环。

- **一等原生托盘实现与零额外依赖**：
  - **Windows**（`windows/runner/tray_manager.*`、`flutter_window.*`、`window_controller.*`）：基于 Win32 `Shell_NotifyIconW` 与 `CreatePopupMenu` / `TrackPopupMenuEx` 渲染单色状态托盘图标（读取 `HKCU\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize\SystemUsesLightTheme` 区分浅色/深色任务栏前景，按 `GetSystemMetricsForDpi(SM_CXSMICON, dpi)` 以 4x4 超采样解析 SDF 生成 32 位预乘 BGRA `HICON`，随 `iconState`、`WM_SETTINGCHANGE` `ImmersiveColorSet` 与 `WM_DPICHANGED` 重绘刷新）与右键菜单，在 Windows 10 1903+（`RtlGetVersion` `dwBuildNumber >= 18362`）经 `uxtheme.dll` ordinal 135/136 同步暗色菜单主题（随 `ImmersiveColorSet` 与 `FlutterWindow` `setBackgroundColor` 刷新），并监听 `RegisterWindowMessageW(L"TaskbarCreated")` 与 `WM_POWERBROADCAST`（`PBT_APMRESUMEAUTOMATIC` / `PBT_APMRESUMESUSPEND`）配合 2 秒定时重试（先 `NIM_MODIFY` 后 `NIM_ADD`）恢复图标。左键单击触发 `primaryClick` 恢复并聚焦主窗口，右键弹出菜单。
  - **macOS**（`macos/Runner/MainFlutterWindow.swift`、`AppDelegate.swift`）：基于 `NSStatusBar.system.statusItem` 与 `NSMenu`（`autoenablesItems = false`）以 `18x18 pt` 矢量模板图（`NSImage.isTemplate = true`）渲染单色状态菜单栏图标，由系统自动适配浅色/深色菜单栏与选中高亮，按系统状态栏菜单习惯通过菜单项触发恢复窗口、会话快捷控制与退出。
  - **Linux**（`linux/runner/tray_manager.*`、`my_application.cc`）：直接复用已链接的 GIO `GDBusConnection` 导出 `org.kde.StatusNotifierItem`（`/StatusNotifierItem`，`IconName` 返回空串，以 24x24 与 48x48 大端 ARGB32 单色 `IconPixmap` 呈现五态语音图标并在状态变化时发出 `org.kde.StatusNotifierItem.NewIcon` 信号）与 `com.canonical.dbusmenu`（`/MenuBar`），打包应用图标仅用于 `gtk_window_set_icon`，全程不依赖 `libayatana-appindicator3-dev` 或其他新增 CI 系统包。
- **窗口关闭拦截、显式退出与防后台僵尸进程不变量**：
  - 仅当 `closeToTray == true`、当前桌面环境托盘宿主可达（`available == true`）且非显式退出（`!explicitQuit`）时拦截主窗口关闭请求：Windows 在 `FlutterWindow::MessageHandler` 先于 `HandleTopLevelWindowProc` 拦截 `WM_CLOSE` 并同步调用 `SetSkipTaskbar(true)` 与 `Hide()`；macOS 在 `NSWindowDelegate.windowShouldClose`（同时经 `performKeyEquivalent` 覆盖 `Cmd+W`）拦截并调用 `orderOut(nil)`；Linux 在 GTK `delete-event` 拦截并调用 `gtk_widget_hide`。
  - 显式退出入口（托盘菜单「退出」、macOS `Cmd+Q` / Dock 退出、Windows `WM_QUERYENDSESSION` / `WM_ENDSESSION`、进程终止信号）一律绕过关闭拦截；托盘退出与 `TsClientApp.didRequestAppExit()` 统一执行按住说话释放、指针缓存清理、全局热键注销与 `shutdownLoggingPipeline()` 收尾。
  - 无活跃托盘宿主（如未安装 AppIndicator 扩展的原生 GNOME、Linux Watcher 权威属性 `IsStatusNotifierHostRegistered` 为假或 Windows `Shell_NotifyIconW` 不可用）时，`available` 为 `false`，关闭窗口安全降级为正常退出，绝不隐藏为无任务栏、无托盘入口的不可达进程；Linux 在收到 `StatusNotifierHostRegistered`、`StatusNotifierHostUnregistered` 或 `IsStatusNotifierHostRegistered` 属性失效时统一回查 Watcher 权威属性值（按序号去重），避免多宿主环境下误判离线；若托盘宿主在窗口已隐藏期间确认消失，原生层与 `DesktopTrayController` 均立即唤回主窗口。
- **全屏安全与单实例唤醒**：
  - Windows 全屏态隐藏前调用 `WindowController::ExitFullScreenForHide()` 同步还原样式与窗口框，不投递异步 `SC_MAXIMIZE` 防止隐藏后重新弹出；恢复与单实例激活消息 `GetActivateMessage()` 统一走 `ShowFromTray()`，先经 `WindowController::RestoreAndShow()` 同步恢复显示与放置态（最小化态同步 `SW_RESTORE`，否则 `SW_SHOW`），窗口具备 `WS_VISIBLE` 后再调用 `SetSkipTaskbar(false)` 恢复任务栏按钮，并在 `TaskbarCreated` 到达且窗口可见未隐藏时复核任务栏按钮。
  - macOS 全屏态隐藏前先设置 `pendingHideAfterExitFullScreen` 并调用 `toggleFullScreen(nil)`，在 `NSWindow.didExitFullScreenNotification` 到达后复核 `shouldKeepRunningInTray`（含 `closeToTrayEnabled`）再 `orderOut(nil)` 避免残留黑屏 Space；`AppDelegate` 通过 `applicationShouldTerminateAfterLastWindowClosed` 与 `applicationShouldHandleReopen` 支持托盘常驻与 Dock 点击唤回。
  - Linux `MyApplication` 默认使用唯一应用标识（按 `GLIB_CHECK_VERSION(2, 74, 0)` 选用 `G_APPLICATION_DEFAULT_FLAGS` / `G_APPLICATION_FLAGS_NONE`，可通过 `FLSPEAK_ALLOW_MULTIPLE_INSTANCES=1` 放开调试多开），隐藏前调用 `gtk_window_unfullscreen`，二次启动在 `my_application_activate` 检测到已有 `main_window` 时直接显示并聚焦既有窗口。
- **单色状态图标、直达动作菜单、低占用闭环与双端偏好对齐**：
  - 原生层只负责渲染与转发动作，`DesktopTrayController` 按 `sessionViewProvider` 窄切片（含 `muted`、`deafened`、`away`，隔绝高频遥测与语音电平）与 `appLocalizationsProvider` 幂等构建并同步 `iconState` 与托盘菜单（含语言热切换）：未连接且未重连时展示空闲单色图标并收敛为「显示 FlSpeak」与「退出」；会话活动期间（`connected || reconnecting`）按确定性优先级 `away > deafened > muted > online` 切换单色状态图标，并在菜单中展示服务器与频道状态、「关闭/开启麦克风」「关闭/开启扬声器」「标记/取消离开」三态直达动作（`reconnecting` 时置灰保留展示）及「断开连接」。
  - 窗口隐藏至托盘与通过托盘、Dock 或单实例恢复时，原生层同步发出 `flspeak/window` 的 `hide` / `show` 与 `flspeak/tray` 的 `onTrayHiddenChanged`，`DesktopTrayController` 同时监听 `WindowChrome.isVisible` 保持与 `AppPowerModeController.setTrayHidden` 严格一致：隐藏瞬间进入 `ShallowSleep`，持续 10 秒进入 `DeepSleep`，唤醒立即回到 `Foreground` 并触发确定性快照对齐。
  - `设置 -> 通用` 下新增仅桌面端显示的「关闭至托盘」开关（默认开启，移动端隐藏，无 Tooltip 或冗余说明文案）；同步更新 Rust `core/session` 的 `UiSettings.close_to_tray`（`#[serde(default = "default_true")]`，camelCase `closeToTray`）与 Dart `SessionPreferences.closeToTray`，保障 `PreferencesStore.save()` 经 FFI `update_ui_from_json` / `get_json` 往返无字段丢失。

## Alternatives considered

- **引入第三方 Flutter 托盘 pub 插件（如 `tray_manager` / `system_tray`）**：Linux 侧强制依赖 `libayatana-appindicator3-dev` / `libappindicator3-dev`，需要修改 CI 与发布流水线系统包并在无该动态库的发行版上运行失败，且无法与本仓库自研的 Windows 沉浸式窗口控制、macOS 全屏退场守卫与 Linux 单实例逻辑深度协同。
- **Linux 侧退化为 `GtkStatusIcon` 或强行依赖 XEmbed**：`GtkStatusIcon` 在 Wayland 原生会话下不可用且在 GTK3 中已废弃；基于 GIO `GDBusConnection` 直接实现 `org.kde.StatusNotifierItem` 与 `com.canonical.dbusmenu` 同时原生覆盖 X11 与 Wayland，并可精确探测宿主在线状态以落实防僵尸进程不变量。
- **在无托盘宿主时将关闭按钮改为最小化到任务栏**：对用户而言点击关闭按钮却变成最小化违背直觉，而安全降级为正常退出既保证进程绝对可达，也符合原生 GNOME 等无托盘桌面环境的标准关闭预期。
- **仅在 Dart 侧新增 `closeToTray` 而不修改 Rust `UiSettings`**：`PreferencesStore.save()` 通过 FFI 经 Rust `SettingsManager::update_ui_from_json` 序列化回写，缺失字段的 `UiSettings` 会在落盘时静默丢弃该偏好；双端对齐 schema 并补齐往返单测彻底消除该风险。

## Consequences

- 桌面三端在关闭主窗口时默认平滑转入系统托盘常驻并自动进入两阶段低占用休眠，同时保留语音、全局快捷键、消息持久化与屏幕共享推流。
- Linux 保持既有 `libgtk-3-dev` / `libx11-dev` / `libxi-dev` 构建依赖集合不变，且单实例语义确保从应用启动器再次点击图标时直接唤起托盘中隐藏的窗口。
- `UiSettings` 与 `SessionPreferences` 均对缺少 `closeToTray` 的存量配置回填默认值 `true`，不破坏向后兼容。

## Testing

- Rust 设置单测（`core/session/src/settings/schema.rs` 与 `manager.rs`）锁定 `close_to_tray` 默认值、存量 JSON 回填、`closeToTray` camelCase 往返与 `update_ui_from_json` / `get_json` 全链路持久化。
- Dart 单测与 widget 测试（`test/core/platform/desktop_tray_test.dart`、`test/core/preferences_test.dart`）覆盖五态单色图标优先级（`away > deafened > muted > online` 及未连接态）、直达动作三态菜单（麦克风/扬声器/离开）中英热切换与禁词守卫、高频遥测/说话事件幂等去重、快捷控制动作派发、显式退出日志收尾与幂等保护、`TsClientApp.didRequestAppExit()` 统一热键与按住说话收尾、无托盘宿主降级与运行期宿主消失自动唤回、原生事件驱动的隐藏至托盘到 10 秒深休眠再到唤醒闭环、`flspeak/tray` 通道编码、以及桌面显示/移动端隐藏的通用设置行。
- 源码结构锁测试（`test/core/platform/desktop_tray_runner_structure_test.dart`）锁定 Windows / macOS / Linux 三端原生单色状态图标（Windows `SystemUsesLightTheme` + `GetSystemMetricsForDpi` + `WM_DPICHANGED` + `CreateIconIndirect`、macOS `18x18` `isTemplate = true`、Linux `IconPixmap` + `NewIcon` 信号）、Windows 暗色右键菜单、2 秒恢复重试、同步还原先于任务栏恢复、macOS 全屏退场复核、Linux 多宿主权威属性回查、关闭拦截、显式退出绕过、单实例唤醒、Linux 零 AppIndicator 依赖与第三方来源登记。

## Related

- [低占用后台分级休眠架构](2026-12-05-low-power-background-sleep.md)
- [架构](../../../../docs/architecture.md)
- [Linux 平台工程](../../../../linux/AGENTS.md)
- [Flutter 界面文案与操作按钮](../../../../docs/defensive-patterns/ui.md)

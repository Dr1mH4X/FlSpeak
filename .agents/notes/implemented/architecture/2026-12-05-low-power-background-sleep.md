# Agent Note: 低占用后台分级休眠架构

Status: implemented

## Problem

语音客户端在桌面端常被长时间最小化或隐藏至系统托盘，在后台伴随高负载游戏运行；移动端则频繁进入后台由前台服务保活。仅在个别叶级组件监听 `AppLifecycleState` 存在三类缺口：Rust 侧音频线程与 `LevelPublisher` 仍以 50 Hz 持续计算 RMS 并跨 FFI 唤醒 Dart 主 isolate，`Speaking` / `SelfSpeaking` 持续驱动状态重建；桌面三端原生窗口最小化与隐藏事件未统一接通至 Dart，无法仅靠 Flutter 默认生命周期可靠识别 `SW_HIDE`、`orderOut:` 或 GTK 撤回；长时间不可见期间，Rust 周期目录轮询与跨频道探测、Flutter 重型工作区子树、已解码图像缓存及远端屏幕共享画面纹理渲染仍持续占用 CPU、内存与显存。

## Decision

建立「可见性输入抽象 -> 两阶段分级功耗状态机 -> 跨层确定性降载与唤醒自愈」的跨平台低占用架构，默认开箱即用，不暴露底层开关或说明文案。

- **输入源与策略解耦**：在 `lib/core/power_mode.dart` 定义 `SurfaceVisibilityInput` 与 `AppPowerModeController`（`appPowerModeProvider`），统一收敛 `AppLifecycleState`、原生窗口最小化（`WindowChrome.isMinimized`）、原生窗口可见性（`WindowChrome.isVisible`）与系统托盘隐藏标志（`trayHidden`）。仅当四者均表明表面可见时处于 `foreground`；桌面端失焦但窗口仍可见的 `AppLifecycleState.inactive` 保持 `foreground`，避免双屏或并排场景误休眠。`SurfaceVisibilityInput.trayHidden` 与原生窗口隐藏事件共享同一状态机入口，由 `AppPowerModeController.setTrayHidden` 与 `flspeak/window` 的 `hide` / `show` 共同驱动。
- **三端桌面原生窗口可见性贯通**：Windows（`windows/runner/window_controller.cpp`、`flutter_window.cpp`）、macOS（`macos/Runner/MainFlutterWindow.swift`）与 Linux（`linux/runner/my_application.cc`）统一通过 `flspeak/window` 通道上报去重后的 `minimize` / `restore` / `hide` / `show` 事件并响应 `isMinimized` / `isVisible` 查询。三端均维护首次显示守卫（`has_shown_once_` / `hasShownOnce` / `window_shown_once`），防止启动首帧前的预隐藏窗口状态误触发休眠。
- **两阶段分级降载**：
  - **即时浅休眠（`ShallowSleep`，表面不可见瞬间）**：停止零恢复成本的纯视觉高频开销。Dart 根部 `_AppTickerMode` 关闭整树 `TickerMode`，`VoiceActivityRibbon`、`NetworkTelemetryPanel` 与 `MicTestMeter` 通过 `ref.listenManual(isAppForegroundProvider, ...)` 同步取消流监听与轮询定时器；`SessionController` 经串行 latest-wins 队列调用 `CoreSession.setPowerMode(ShallowSleep)`，Rust 立即关闭 `SharedMeter` 与 `LevelPublisher` 停止 50 Hz RMS 计算与跨 FFI 推送，并抑制 `Speaking` / `SelfSpeaking` 广播。
  - **延迟深休眠（`DeepSleep`，持续不可见满 10 秒后）**：防抖定时器（`defaultDeepSleepDelay = 10s`）避免用户短暂切出 2–3 秒切回时的重建闪烁或重连感；重叠不可见事件（如先 `minimize` 后 `hidden`）不重置已计时长，`AppLifecycleState.detached` 取消定时器而不安排深休眠。进入深休眠后，Dart 在 `WorkspaceShell` 与 `WorkspacePage`（涵盖宽屏嵌页、移动端窄屏与桌面缩窄推入的二级路由）将重型工作区子树替换为纯色 `ColoredBox`（保持 `GoRouter`、`Navigator`、`SettingsPage`、窄屏断开自动退栈监听与 Riverpod 上下文，并将活动页签与未发送聊天文本草稿托管至 `workspaceMainTabProvider` 和 `workspaceChatDraftsProvider`），清空 `PaintingBinding.instance.imageCache` 与 `_AvatarCache` 内存请求表；`StreamViewerController` 解绑 `RTCVideoRenderer.srcObject`（原生层移除视频渲染 sink，停止纹理上传与像素转换），同时完整保留 WebRTC 连接与远端音频播放；Rust `actor::power::PowerSleepState` 暂停 30 秒周期快照轮询与开放协议 `ProbeNext` / 成员自动探测，折叠非关键目录、头像、网络、权限与非活跃态（既未推流亦未观看）频道流列表更新为脏标记。
- **核心链路零损与屏幕共享后台保活**：语音采集、编解码、混音与播放线程、协议心跳与自动重连、桌面全局快捷键（含按住说话、开关麦克风、开关扬声器、离开、切换语音模式）、实时聊天消息持久化与未读角标、Android 会话前台服务通知在浅休眠与深休眠期间全部保持实时运行。本机推流（`streamPublisher` / `ActivePublish`）与观看远端屏幕共享（`streamViewer` / `ActiveWatch`）在浅休眠与深休眠期间均不断开连接且保持信令与音频播放实时运行；观众端在浅休眠内保持视频渲染挂载以支撑短切回零闪烁，进入深休眠后仅解绑 `RTCVideoRenderer.srcObject` 挂起画面渲染（深休眠期间抵达的 `CoreEvent_StreamOffer` 亦正常建连播放音频并延后画面挂载），返回前台时自动重新绑定同一远端流恢复画面。
- **唤醒确定性对齐**：返回 `Foreground` 时，Rust 立即恢复电平发布并下发权威 `Speaking` / `SelfSpeaking`；由 `DeepSleep` 唤醒时按脏标记确定性补发缓存 `Snapshot`、`Streams`、`Network`、`AccessChanged` 与排序去重后的 `AvatarUpdated`，恢复被延后的开放协议探测，并在错过周期轮询时投递 `SessionSignal::WakeupDirectorySync` 执行服务端权威快照拉取，不使用任何时序猜测或延迟轮询。

## Alternatives considered

- **仅在 Dart 侧忽略高频事件，不改动 Rust 与 FFI**：实现简单，但 Rust 音频线程仍以 50 Hz 计算 RMS，FFI 2 线程 Tokio 转发任务与 Dart 主 isolate 事件循环仍持续被跨边界消息唤醒，30 秒目录轮询与 900 ms 开放协议探测继续耗电耗带宽，无法解决后台游戏场景的 CPU 占用问题。
- **深休眠时在根部卸载 `GoRouter` / `Navigator` 或 `SettingsPage`**：会导致窄屏推入的路由与对话框丢失，且 `SettingsPage.dispose()` 会错误中止正在进行的麦克风测试；改为在 `WorkspaceShell` 与窄屏 `WorkspacePage` 层裁剪重型工作区子树，同时托管页签与文本草稿，既释放频道树、聊天流、成员列表与图像渲染开销，又保持路由栈与设置页完整。
- **深休眠时直接断开观众侧屏幕共享连接（`closeSession` + `leaveStream`）**：用户在后台游戏或最小化窗口时常需持续收听队友共享屏幕的声音（如背景音乐、攻略视频或游戏语音提示），深休眠主动断流会导致后台听音中断且切回前台必须重新加入流并重新协商 ICE；改为保留 WebRTC 连接与音频播放、仅解绑 `RTCVideoRenderer.srcObject` 停止画面渲染，兼顾低渲染占用与后台连续听音体验。
- **单阶段即时深休眠（无 10 秒防抖）**：用户短暂最小化或切换窗口 2–3 秒即卸载工作区与断开正在观看的屏幕共享，切回时出现明显重绘闪烁与重新协商延迟。
- **各叶级组件继续各自维护 `WidgetsBindingObserver`**：无法感知桌面原生窗口最小化、隐藏或系统托盘隐藏状态，且逻辑分散在三处易漂移；收敛为 `appPowerModeProvider` 单一状态源，在 `AppPowerModeController.build()` 中按 `BindingBase.debugBindingType()` 同步读取 `initialAppLifecycleStateProvider` 并挂载单一观察者，同时兼容独立组件单测与纯 Dart 单测。

## Consequences

- `plugins/flspeak_ffi` 新增 `CorePowerMode` 枚举与 `CoreSession::set_power_mode` 方法；Dart `SessionController` 通过 latest-wins 串行队列调用，消除并发 FFI 乱序风险。
- 深休眠期间若本端被服务端移动到前端未知的频道（含深休眠期间新建且尚未收录进目录的频道），`Actor::ensure_self_channel_known_to_ui` 先基于最新自身位置尝试补发或拉取权威快照，并清空目录脏位，确保 Android 会话前台服务通知展示准确频道名。
- 成员头像在深休眠清空内存请求表后，唤醒时重新向 Rust 请求并直接命中磁盘缓存，不产生额外网络传输。
- `SurfaceVisibilityInput.trayHidden` 与原生窗口 `hide` / `show` 通道共同作为同一两阶段休眠状态机与唤醒自愈链路的显式可见性输入契约。

## Testing

- `core/audio` 单元测试（`level::tests::shared_meter_inactivity_suppresses_readings_and_clears_mic`）锁定 `SharedMeter` 暂停读数与清空发送电平。
- `core/session` 单元测试（`events::tests::inactive_level_publisher_suppresses_levels_until_resumed`、`actor::power::tests::*`、`actor::streams::tests::deep_sleep_coalesces_idle_streams_view_and_keeps_publisher_live`、`actor::streams::tests::deep_sleep_keeps_active_watch_live_and_emits_watch_end_cleanly`）锁定浅休眠停发电平与说话事件、深休眠折叠目录/头像/网络/权限/空闲流更新并保持推流与观看态信令及未知频道快照直通、断线清脏保留档位，以及唤醒确定性对齐与 `WakeupDirectorySync`。
- Flutter 测试（`test/core/power_mode_test.dart`、`test/core/stream_viewer_test.dart`）通过 `fakeAsync` 与 widget 测试确定性覆盖桌面 `inactive` 不误触、即时浅休眠、10 秒防抖取消与进入深休眠、多输入源重叠与 `trayHidden`、latest-wins FFI 同步、推流与观看双端保活且深休眠挂起画面渲染/唤醒恢复画面/音频持续播放、重型工作区卸载与页签/草稿恢复、`imageCache` 与头像缓存清理、以及深休眠期间全局快捷键与 Android 前台通知持续工作。
- 结构锁测试（`test/core/platform/window_visibility_runner_structure_test.dart`）锁定 Windows / macOS / Linux 三端原生 runner 的可见性事件、查询接口与首帧前守卫。

## Related

- [后端核心链路与生命周期](../../../../docs/backend.md#低占用休眠与唤醒对齐)
- [音频](../../../../docs/audio.md#电平)
- [Flutter 界面性能与帧预算](../../../../docs/defensive-patterns/ui-performance.md#后台与不可见状态休眠)
- [会话 Actor 调度与 tsclient-rs 所有权](2026-10-08-session-actor.md)
- [桌面系统托盘与关闭至托盘架构](2026-12-05-desktop-system-tray.md)

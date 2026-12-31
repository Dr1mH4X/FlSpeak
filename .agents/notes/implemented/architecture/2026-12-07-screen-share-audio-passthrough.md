# Agent Note: 屏幕共享跨平台音频透传与零分叉宿主覆写架构

Status: implemented

## Problem

TeamSpeak 6 屏幕共享经由独立 WebRTC 连接传输音视频，而频道语音由 Rust `core/audio` 独立链路承载。直接消费上游 `flutter_webrtc` 存在五类结构性缺口：macOS 的 `getDisplayMedia` 未实现音频采集且默认 `AVAudioEngine` / `VoiceProcessingIO` 会占用麦克风；Windows 进程环回被硬编码下混为单声道且未穿透解析 `ApplicationFrameHost.exe` 宿主下的 UWP 子窗口 PID 及旧版系统回退；Linux 仅使用阻塞式 `pa_simple_read` 采集默认系统混音，既无法按进程隔离或自排除，又在 `module-suspend-on-idle` 空闲挂起时触发停流死锁；Android 观看端在未关闭 `AudioSwitchManager` 时会抢占系统音频焦点、切入通信模式并诱发蓝牙 SCO 切换，干扰 Rust `cpal` AAudio 语音链路；Dart 观看端若在 `setRemoteDescription` 前改写远端 Offer SDP 会将带声音的 `a=sendonly` 破坏为 `a=inactive`，且缺乏连续音量调节与统一的能力探测契约。

## Decision

在不分叉、不内嵌 `flutter_webrtc` 插件源码，且保持 `tsclient-rs` 协议层、Rust 语音引擎边界与上游预编译 `libwebrtc` 二进制完全不变的前提下，采用**零分叉宿主侧覆写**方案（依赖官方 `flutter_webrtc` 1.7.0 与宿主 MethodChannel `flspeak/screen_audio`）实现桌面端 48 kHz 立体声屏幕共享音频透传、全平台（含 Android）高保真立体声观看与统一能力边界：

- **统一宿主通道与能力契约（`flspeak/screen_audio`）**：桌面宿主应用注册 `flspeak/screen_audio` MethodChannel，由 `lib/core/platform/screen_audio_channel.dart` 封装跨平台 `getScreenAudioCapabilities` 查询（不触发 `WebRTC.initialize()`），未注册该通道或 Web 环境自动返回 `ScreenAudioCapabilities.unsupported`。各平台与共享源的精确能力边界如下：

| 平台与运行时 | 后端标识 | 整屏声音 | 整屏自排除 | 窗口声音 | 窗口自排除 | 边界说明与用户提示 |
|---|---|---|---|---|---|---|
| Windows 10 19041+ | `wasapi_process_loopback` | 支持 | 支持 | 支持 | 支持 | 整屏排除自身 PID；窗口按 `GetWindowThreadProcessId` 捕获目标进程树，对 UWP `ApplicationFrameHost.exe` 穿透解析子 `Windows.UI.Core.CoreWindow` 真实 PID；优先以显式 48 kHz 立体声 `WAVEFORMATEXTENSIBLE`（`FL\|FR`）+ `AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM` 初始化，回退路径按 `nBlockAlign` 与 `dwChannelMask` 完成多声道下混 |
| macOS 13+ | `screencapturekit` | 支持 | 支持 | 支持 | 支持 | 整屏排除自身应用并开启 `excludesCurrentProcessAudio`；窗口按 `SCWindow.windowID` 匹配后使用应用级 `SCContentFilter` 仅采集目标应用并排除自身进程 |
| Linux PipeWire（X11） | `pipewire` | 支持 | 支持 | 支持 | 支持 | 运行时 `dlopen("libpipewire-0.3.so.0")`；整屏动态链接除自身进程树外的音频输出节点；窗口经 `_NET_WM_PID` 与 `/proc` 后代进程树仅链接目标应用节点 |
| Linux PipeWire（Wayland） | `pipewire` | 支持 | 支持 | 不支持 | 不支持 | 整屏按自身进程树排除；Wayland 门户不暴露窗口 PID，窗口音频标记 `wayland_portal` 并禁用开关 |
| Windows 10 < 19041 | `wasapi_system_loopback` | 支持 | 不支持 | 不支持 | 不支持 | 整屏回退至原始系统音频标准渲染端点环回，共享启动后经 `NoticeCenter` 发出 `NoticeCode.screenShareAudioEchoWarning`；窗口音频标记 `os_version_too_old` |
| Linux 纯 PulseAudio | `pulseaudio` | 支持 | 不支持 | 不支持 | 不支持 | 使用异步 `pa_threaded_mainloop` + `pa_stream` 采集原始系统音频默认接收器 `.monitor`（规避空闲挂起死锁），启动后经 `NoticeCenter` 发出 `NoticeCode.screenShareAudioEchoWarning`；窗口音频标记 `no_pipewire` |
| Android（所有版本） | `none` | 不支持 | 不支持 | 不支持 | 不支持 | 推流端降级为纯视频（`audio: false`、跳过选择器且不展示音频开关、不因屏幕共享申请 `RECORD_AUDIO`）；观看端保留立体声 48 kHz 播放与音量控制 |
| macOS < 13 / Linux 无后端 | `none` | 不支持 | 不支持 | 不支持 | 不支持 | `isAnyAudioSupported == false`，隐藏音频开关并以纯视频共享 |

- **Windows 与 Linux 的 CMake 目标源文件替换**：在 `windows/CMakeLists.txt` 与 `linux/CMakeLists.txt` 中（`include(flutter/generated_plugins.cmake)` 之后），对 `flutter_webrtc_plugin` 目标的 `SOURCES` 属性过滤上游 `application_loopback_capturer.cc` / `pulse_loopback_capturer.cc`、`loopback_capturer_factory.cc` 与 `flutter_screen_capture.cc`，替换为宿主目录下的 `windows/runner/screen_audio/` 与 `linux/runner/screen_audio/` 实现（严格遵守上游 `flutter_screen_capture.h` 与 `loopback_capturer.h` 的 ABI 布局，不引发 ODR 冲突）。宿主应用（`windows/runner/flutter_window.cpp`、`linux/runner/my_application.cc`）同时注册 `flspeak/screen_audio` 上报能力；Dart 在 Windows 与 Linux 上继续向 `getDisplayMedia` 传入包含 `sourceType` 与四项 APM 关闭标志的音频约束。
- **macOS 宿主侧工厂注入与 ScreenCaptureKit 音轨桥接**：在 `macos/Runner/` 中实现自定义 48 kHz 立体声 `<RTCAudioDevice>`（`ScreenShareAudioDevice`，使用 `kAudioUnitSubType_DefaultOutput` 纯输出与 `os_unfair_lock` 环形缓冲输入，完全绕开麦克风与 `VoiceProcessingIO`）、macOS 13+ `ScreenCaptureKit` 音频采集器（`ScreenShareAudioCapturer`）以及宿主插件（`ScreenShareAudioPlugin`）。在 `MainFlutterWindow.swift` 完成 `RegisterGeneratedPlugins` 后、任意 Dart WebRTC 调用触发 `initialize:` 前，将基于自定义 `RTCAudioDevice` 构建的 `RTCPeerConnectionFactory` 注入 `FlutterWebRTCPlugin.sharedSingleton.peerConnectionFactory`。推流时 macOS 由官方 `flutter_webrtc` 采集视频（`getDisplayMedia({'video': ..., 'audio': false})`），再经 `flspeak/screen_audio` 调用 `startScreenAudioCapture` 创建并向 `localTracks`（封装为 `LocalAudioTrack`）与 `localStreams` 注册音轨；Dart 仅通过公开 `package:flutter_webrtc/flutter_webrtc.dart` 接口的 `HostScreenAudioTrack` 封装返回的 `trackId` 并调用 `stream.addTrack(track, addToNative: false)`，在 `stopScreenShare`、异常回滚或控制器销毁时无条件调用 `stopScreenAudioCapture`，并监听 `onAudioTrackEnded` 实现音频中断而视频持续运行。
- **Android 推流纯视频降级与观看端完整能力保留**：由于零分叉方案无法安全访问官方 `flutter_webrtc` 内部 `OrientationAwareScreenCapturer` 的私有 `MediaProjection` 字段，亦无法外部接入 `JavaAudioDeviceModule.Builder.setAudioBufferCallback`，Android 推流固定降级为纯视频（`StreamPublisherController` 强制 `effectiveAudio = false`、不申请 `RECORD_AUDIO`、`screen_share_picker_dialog.dart` 跳过选择器直接走 `MediaProjection` 纯视频共享）。Android 宿主在 `MainActivity.kt` 保留 `AudioSwitchManager.setAudioSessionManagementEnabled(false)` 防止抢占 Rust `cpal` AAudio 焦点与蓝牙 SCO，并与其他平台一致在首次 WebRTC 调用前按需执行 `ensureWebRtcInitialized()`（不再在 `lib/main.dart` 启动期预热），显式下发 `bypassVoiceProcessing: true`、`audioSampleRate: 48000`、`audioOutputSampleRate: 48000` 及 Android `USAGE_MEDIA` / `CONTENT_TYPE_MUSIC` 播放属性，在任意插件调用前锁定 `PeerConnectionFactory` 配置，完整保留观看端 48 kHz 立体声解码、连续音量调节与静音切换。
- **Android 动态音频路由与 AAudio DSP 边界**：Rust `core/audio` 在 Android 上经 `cpal` 保持 AAudio 默认属性（播放 `AAUDIO_USAGE_MEDIA` / `AAUDIO_CONTENT_TYPE_MUSIC`，采集 `AAUDIO_INPUT_PRESET_VOICE_RECOGNITION`），采集链仅运行 DeepFilterNet3 降噪与联合 VAD，未集成软件 AEC/AGC。Dart 经 `flspeak/audio_routing` MethodChannel 将会话活跃态、当前输入/输出设备 ID（`aaudio:<id>`）与开麦状态同步给 `AndroidAudioRouteController`（全程不调用 `requestAudioFocus`）：扬声器、有线耳机、USB 音频、蓝牙 A2DP 纯听以及蓝牙麦静音态均保持 `AudioManager.MODE_NORMAL` 与 `STREAM_MUSIC`；仅当用户选定听筒输出（`TYPE_BUILTIN_EARPIECE`）或在开麦/测麦态启用蓝牙通信麦（`TYPE_BLUETOOTH_SCO` / `TYPE_BLE_HEADSET`）时才切入 `MODE_IN_COMMUNICATION`、绑定对应通信设备并将音量控制绑定至 `STREAM_VOICE_CALL`；切回其他设备、断线、前台服务停止或经 `AudioDeviceCallback` 检测到热拔出时立即释放通信设备并恢复 `MODE_NORMAL` 与 `STREAM_MUSIC`（检测到系统通话 `MODE_IN_CALL` / `MODE_RINGTONE` 时不覆盖）。
- **窗口隔离硬不变量与非自排除回声提示**：窗口共享时若当前平台不支持窗口音频、目标窗口归属应用或进程无法解析、或宿主音频流激活失败，原生层与 Dart 层一律返回空音轨并维持视频正常推流，同时经 `NoticeCenter` 发出 `NoticeCode.screenShareWindowAudioUnavailable`，严禁静默回退到全系统声音采集。对于不支持自身进程排除的平台（Windows < 19041、Linux 纯 PulseAudio），整屏声音明确按原始系统音频采集，在共享启动后经 `NoticeCenter` 发出 `NoticeCode.screenShareAudioEchoWarning` 提示用户可能包含频道语音。
- **TS6 协议兼容、立体声 Opus 协商与观看端不变量**：`tsclient-rs` 保持未修改；发布端严格按 `MID 0 = video`、`MID 1 = audio` 通过 `addTransceiver`（`SendOnly`）建轨，无音轨或音轨结束后保留空 `SendOnly` 占位并在未裁切编解码器的原样 Offer 路径上将 `a=inactive` 修正为 `a=sendonly`，按真实音轨状态上报 `PublishOptions.audio`；推流中途静音仅切换 `MediaStreamTrack.enabled` 不重协商。按 RFC 7587，发布端在存在活跃本地音轨时默认在 `setLocalDescription` 前向 Opus `a=fmtp` 注入 `stereo=1;sprop-stereo=1`（超 9,150 字节命令预算时 `normalizeSdpForTs6` 裁剪冗余编码并完整保留 Opus 立体声 `a=fmtp`，`setLocalDescription` 失败时回退至原始 Offer）；观看端向 `setRemoteDescription` 传入未经改写的原始 Offer SDP，按远端音频方向协商 Answer（`recvonly` 或 `inactive`），并在 `recvonly` 场景下于 `setLocalDescription` 前向 Opus `a=fmtp` 注入 `stereo=1`（不注入 `sprop-stereo=1`，`setLocalDescription` 失败时回退至原始 Answer），延迟至视频轨到达后才绑定 `renderer.srcObject`（修复同 `stream.id` 音先于画黑屏），仅在远端流 `hasAudio == true` 时显示连续音量滑块（`0.0..1.0`）与静音切换，并在结束会话时先禁用、静音并停止远端音轨再关闭连接。

## Alternatives considered

- **主仓内嵌补丁版 `third_party/flutter_webrtc`**：将整个 `flutter_webrtc` 源码通过 `dependency_overrides` 收入主仓虽然可以自由改动包括 Android `GetUserMediaImpl` 与 `JavaAudioDeviceModule` 在内的全部插件代码，但会显著放大仓库体积、引入第三方源码长期同步与合并冲突成本，并在每次升级 `flutter_webrtc` 时需要人工重放四端补丁；宿主侧覆写把改动严格收敛在 `macos/Runner/`、`windows/runner/` 与 `linux/runner/`，零插件分叉维护负担。
- **维护独立外部 Git Fork 仓库**：将插件补丁拆分到独立外部仓库会使跨层契约（Dart、桌面宿主与 CI 依赖）分裂为跨仓同步与提交哈希绑定，增加离线构建失败与上游版本漂移风险。
- **在 Android 侧通过反射或字节码插桩访问 `flutter_webrtc` 私有状态**：强行反射读取 `OrientationAwareScreenCapturer` 的私有 `MediaProjection` 或钩挂 `JavaAudioDeviceModule.Builder` 会在上游内部重构、R8/ProGuard 混淆以及 Android 新版本非 SDK 接口限制下发生运行期崩溃；相比之下，Android 推流诚实降级为纯视频而完整保留观看端立体声与音频隔离更稳健。
- **从源码自行编译全平台 `libwebrtc` 二进制**：自行构建四端 Chromium WebRTC 会带来数小时级构建开销、巨型二进制分发与长期工具链维护负担；宿主侧直接复用官方预编译 `WebRTC.xcframework`、桌面预编译库与 Maven `io.github.webrtc-sdk:android` 即可零重编达成桌面端音频透传与全平台立体声播放。
- **窗口音频失败时自动降级为整屏系统内录**：用户在共享单个应用窗口时默认预期其他应用与频道语音不会被广播，静默扩大采集范围构成严重隐私泄漏与回声风险，因此强制维持窗口隔离不变量。
- **在屏幕共享音轨中混入麦克风输入**：频道语音已由 Rust `core/audio` 独立 UDP 链路低延迟传输，若将麦克风混入屏幕共享 WebRTC 音轨会导致频道成员听到带明显延迟的双重语音与回声。
- **Android 语音会话全程常驻 `MODE_IN_COMMUNICATION`**：将整个会话锁定在通信模式虽可借系统硬件通话链路压制扬声器开麦回声，但会把外放、有线耳机与蓝牙 A2DP 播放强制降至单声道窄带通话音质并损伤屏幕共享立体声体验；按需切换模式保留了绝大多数监听场景的 48 kHz 媒体通道保真度。

## Consequences

- `pubspec.yaml` 精确锁定官方 `flutter_webrtc: 1.7.0`（不使用 `^` 范围约束，无 `third_party/flutter_webrtc/` 目录与 `dependency_overrides` 负担），防止意外 `pub upgrade` 破坏 Windows/Linux CMake 私有头文件替换的 ABI 布局；主动升级上游版本时仅需核对 CMake 过滤的文件名与 `flutter_screen_capture.h` ABI，以及 macOS `FlutterWebRTCPlugin.peerConnectionFactory` / `localTracks` 属性契约。
- Android 扬声器免提开麦在 `MODE_NORMAL` 下保留未压缩媒体音质，但由于 `core/audio` 当前仅含 DeepFilterNet3 降噪与联合 VAD 而无软件 AEC/AGC，高音量外放开麦可能存在声学回声权衡（佩戴耳机、静音或切入听筒即可规避）。
- Android 屏幕共享推流保持纯视频且不展示音频开关，若未来上游 `flutter_webrtc` 在 Android 公开 `MediaProjection` 或 `AudioPlaybackCapture` 钩子，可在不破零分叉约束的前提下重新评估接入。
- Linux CI 与发版构建依赖保留 `libpipewire-0.3-dev` 头文件以启用 PipeWire 编译期路径，但二进制运行期通过 `dlopen` 动态探测，在仅安装 PulseAudio 或无音频守护进程的 Linux 环境中仍可正常启动并降级。
- Windows < 19041 与纯 PulseAudio Linux 整屏共享声音无法排除 FlSpeak 自身语音播放，运行期通过 `NoticeCode.screenShareAudioEchoWarning` 显式告知用户，推荐佩戴耳机或关闭屏幕共享声音。

## Related

- [音频架构](../../../../docs/audio.md)
- [整体架构](../../../../docs/architecture.md)
- [音频边界决策](2026-10-08-audio-boundary.md)
- [会话 Actor 调度与 tsclient-rs 所有权](2026-10-08-session-actor.md)
- [屏幕共享音频传输平台边界与 macOS 暂时排除（已归档）](../../archived/architecture/2026-11-06-screen-share-audio-platform-boundaries.md)

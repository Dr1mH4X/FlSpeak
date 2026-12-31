# 架构

## 分层与职责边界

```text
Flutter UI (lib/) ──> FFI 边界 (plugins/flspeak_ffi) ──> session ──> proto ──> tsclient-rs
                                                                        └──> server
```

Dart 只负责 UI、纯 UI 偏好、OS 文件/剪贴板/热键/托盘桥接与 WebRTC；业务协议、连接边界、音频、媒体缓存、权限与非 UI 持久化归 Rust。Dart 不持有身份私钥，音频帧不过 FFI。crate 依赖方向由 `tool/check_repo_rules.dart` 校验。

## 线程与并发模型

| 线程 | 职责 |
| --- | --- |
| Flutter main isolate | UI 与 `Stream<CoreEvent>` 消费 |
| FFI runtime（2 线程，`OnceLock`） | 事件转发（`broadcast` → `StreamSink`）、图片抓取与更新检查旁路 |
| `session` 线程 | 单线程 Tokio runtime + `LocalSet`，独占 `tsclient-rs::Client` 并串行执行全部协议调用 |
| `voice-capture` / `voice-playback` | 双线程全双工音频，cpal 回调只搬无锁环形队列；编码包回交 actor 调用 `send_voice` |

`session` 独占单线程 `LocalSet` 的原因：`tsclient-rs` 的建连 future 不是 `Send`（见 [.agents/notes/implemented/architecture/2026-10-08-session-actor.md](../.agents/notes/implemented/architecture/2026-10-08-session-actor.md)）。

## 旁路与跨层契约

- **事件与电平**：协议事件经有界广播流收敛为 `SessionView`（慢订阅丢旧事件）；50 Hz 电平走独立最新值缓存合并进事件流，不占协议广播容量（见 [音频](audio.md#电平)）。
- **版本更新检查**：`check_for_updates` 走 `core/session` 旁路与全局异步锁，不入 Actor 队列，失败不覆盖最近一次成功缓存；构建期 `--dart-define=APP_DISPLAY_VERSION` 只影响 Dart 侧展示，更新比较以 `CARGO_PKG_VERSION` 为基准。
- **低占用休眠与托盘无头驻留**：桌面宿主经 `flspeak/window` 与 `flspeak/tray` 通道驱动功耗档位，后端分级暂停电平与非关键增量同步（见 [后端核心链路与生命周期](backend.md#低占用休眠与唤醒对齐)）；仅隐藏至系统托盘且连续 30 秒无媒体推流/观看、麦克风测试、文件或聊天图片传输、快捷键录制及按住说话按下等阻塞活动时，前端保存纯文本瞬态 UI 上下文、清空图像缓存、排空偏好并仅关闭前端文件日志观察器，随后卸载 Flutter 引擎，由原生宿主经动态绑定的 C-ABI 接管托盘菜单与全局热键。唤醒恢复时经 `CoreSession.attachOrInit` 附着常驻会话，并在 `runApp` 前通过 `SessionBootstrap` 单次拉取水合快照与缓冲事件，首帧直接渲染目标路由（`AppRoutes.workspace` 或 `AppRoutes.connect`）；仅显式退出应用时才停止持久化会话与后端日志管道。
- **日志**：前后端按 UTC 日期分写 `frontend.YYYY-MM-DD.log` 与 `backend.YYYY-MM-DD.log`，职责边界见 [docs/defensive-patterns/logging.md](defensive-patterns/logging.md)。

## 与 tsclient-rs 的关系

地址发现（Nickname、`_ts3._udp` SRV、`_tsdns._tcp` + TCP 41144 TSDNS）与双栈建连直接复用上游 `tsclient-rs`；`core/proto` 仅封装显式端口跳过 SRV、Android 动态 DNS 注入、代理 HTTP 客户端装配与传输主机校验；中性增量改进回馈上游。上游会为每个处理器、每个包 spawn 任务，因此每类事件只注册一个处理器。本地联调上游见 [开发流程](development.md#本地改上游-tsclient-rs)。

## 尚未接线

- 第三方图片尺寸守卫：AVIF 文件头尺寸校验（见 [images.md](images.md)）。
- 文件传输：普通文件上传 UI、断点续传与长期传输历史（见 [channels.md](channels.md)）。
- 音频前处理：无 AEC 与 AGC（上行 DeepFilterNet3 降噪与停顿软噪声门仅覆盖 Opus Voice 频道）。
- 身份升级进度：仅有开始/完成事件，无百分比。

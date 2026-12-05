# 架构

## 分层

```text
Flutter UI (lib/)
  │  只读 sessionViewProvider；只发语义化命令
  ▼
FFI 边界 (plugins/flspeak_ffi)
  │  api/ 是 flutter_rust_bridge 唯一解析的模块
  ▼
session      命令队列 + 事件广播，独占 Client
  ▼
proto        SRV/IPv4 解析 + 最终连接边界 + deny-all 解析器 + 建连
  ├────────> server   服务器档案、地址解析与本地登记
  ▼
tsclient-rs           协议实现（版本见 Cargo.toml）
```

Flutter 负责界面，Rust 负责协议、连接边界与音频。Dart 不持有身份私钥，也不把音频帧带过 FFI。Dart 仅负责 UI、纯 UI 偏好、OS 文件/剪贴板/热键桥接与 WebRTC；业务协议、媒体缓存、重试/权限/业务常量与非 UI 持久化一律归 Rust + FFI。

音频是旁路：capture/playback 两条线程各自独占 cpal 流，cpal 回调只搬 `ArrayQueue`；编码后的包回到 actor，由 actor 串行 `send_voice`。详见 [audio.md](audio.md)。

## 一次连接

```text
Dart: registerServer(label, "ts.example.com:9987")
  └─ FFI 转发 ─> actor ─> server::parse_address
                 ├─ 拒绝：不是 IP/域名、端口非法或裸昵称
                 └─ 通过：写 preferences.json，广播 Servers 事件
Dart: connect(id, nickname)
  └─ FFI 转发 ─> actor
        ├─ 从档案取 host:port（连接目标只能来自档案）
        ├─ 读/生成 identity.json（Dart 拿不到私钥）
        ├─ proto::resolve_target 做 SRV 与 A 记录解析（产出 IPv4 SocketAddr）
        ├─ proto::client 对原始域名与 SRV 目标做官方主机检查
        ├─ 注入 DenyResolver + Client::new（直接以 IPv4 SocketAddr 建连）
        ├─ connect() + wait_connected()（8s 超时；连续 3 次超时提升身份等级）
        └─ 成功：广播 State(Connected{client_id, channel_id}) → Snapshot
             → History；进入支持的频道后启动语音
Dart: listChannels() / moveToChannel() / sendText()
  └─ 全部经同一个命令队列串行执行
```

`server::parse_address` 只接受 IP、域名、`localhost` 和可选端口。裸昵称会被拒绝，因此 `named.myteamspeak.com/lookup` 不会从正常录入路径进入。`proto::client` 是唯一的最终出口检查：原始域名与 SRV 返回目标命中官方主机清单时直接拒绝。SRV 查询异常时先记录警告再回退到档案主机；所有域名经 `core/proto` 的 `hickory-resolver` 统一解析为 IPv4 `SocketAddr`（Android 由宿主 `ConnectivityManager` 经 FFI 同步 DNS 上游并保留 `223.5.5.5` / `1.1.1.1` 备用），A 记录解析失败直接报错，不回退给协议库做系统解析。完整边界规则与 Android DNS 上游注入见[连接边界](connection-boundary.md)。

## 事件流

Rust 侧把协议事件收敛成 `SessionEvent`，FFI 翻成 `CoreEvent`（freezed），Dart 的 `SessionController` 再收敛成一个不可变 `SessionView`：

```text
State / Servers / Snapshot / History / TextMessage / ClientJoined / ClientLeft /
ClientMoved / Voice / Speaking / SelfSpeaking / IdentityUpgrade / IdentityUpgraded /
Poked / AccessChanged / Transfer* / Log / Denied / Failed
```

- 广播通道容量 256；订阅慢时旧事件被丢弃，订阅者收到 `Lagged` 后继续。
- 电平使用独立的最新值缓存，经会话订阅合并到单个 FFI 事件流；投递与代次规则见[音频](audio.md#电平)。
- 前端功耗状态机经 `set_power_mode` 向 Actor 同步 `Foreground` / `ShallowSleep` / `DeepSleep` 三档位，在窗口不可见期间分级停发电平、说话光环与非关键增量事件；详细策略见[后端核心链路与生命周期](backend.md#低占用休眠与唤醒对齐)。
- 桌面三端原生宿主经 `flspeak/window` 与 `flspeak/tray` 通道承接窗口可见性、系统托盘（菜单栏）常驻、关闭至托盘拦截与单实例唤醒；Dart 侧 `DesktopTrayController` 响应式同步菜单状态并闭环驱动功耗状态机的 `trayHidden` 输入，详见[桌面系统托盘与关闭至托盘架构](../.agents/notes/implemented/architecture/2026-12-05-desktop-system-tray.md)。
- `Log` 事件目前不入界面，保留给调试面板。
- 语音帧不在这条链路上。

## 版本更新检查

FFI 的 `check_for_updates` 直接调用 `core/session` 的独立函数，不进入 Actor 命令队列；避免阻塞连接与消息命令。请求固定访问 `api.github.com` 的 Releases 列表，按 SemVer 选出当前通道可用的最高版本，缓存 6 小时并携带 ETag。缓存文件 `update-cache.json` 与 `preferences.json` 同目录，只保存远端候选版本与 URL。Rust 用全局异步锁串行化检查，并把网络或解析失败合并为最近一次成功缓存的状态；Dart 只接收并渲染最终 `UpdateStateView`。应用展示版本号经 `plugins/flspeak_ffi` 的 `app_version` 返回，支持在构建时注入 `APP_DISPLAY_VERSION` 覆盖而保持 `CARGO_PKG_VERSION` 作为更新检查的唯一 SemVer 基准。

## 日志

Flutter 启动时把 `<应用支持目录>/logs` 传递给 Rust 与 Dart，两端分别按 UTC 日期输出结构化 NDJSON（`frontend.YYYY-MM-DD.log` 与 `backend.YYYY-MM-DD.log`）。Dart 观察器驱动生命周期清理，Rust 侧通过滚动文件 worker 控制保留数量。记录字段、分层职责边界与保留策略见[跨平台日志分层与职责边界](defensive-patterns/logging.md)及[跨平台结构化日志](../.agents/notes/implemented/architecture/2026-11-07-cross-platform-logging.md)。

## 线程与并发模型

| 线程 | 职责 |
| --- | --- |
| Flutter main isolate | UI、`Stream<CoreEvent>` 消费 |
| FFI runtime（2 线程，`OnceLock`） | 事件转发任务（`broadcast` → `StreamSink`）、图片抓取与更新检查请求 |
| `session` 线程 | current-thread runtime + `LocalSet`，串行执行所有协议调用 |
| `voice-capture` 线程 | cpal 输入、格式转换、VAD/PTT、20ms Opus、发送节拍 |
| `voice-playback` 线程 | cpal 输出、基于 seq 的自适应 jitter/FEC/PLC 解码/混音、水位驱动与格式转换 |

会话线程必须独占的原因见 [.agents/notes/implemented/architecture/2026-10-08-session-actor.md](../.agents/notes/implemented/architecture/2026-10-08-session-actor.md)：tsclient-rs 的建连 future 不是 `Send`。

## 目录职责

| 路径 | 职责 |
| --- | --- |
| `core/server` | `ServerProfile`、`ServerRegistry`、地址解析；无网络、无协议依赖 |
| `core/proto` | `resolve_target`、`DenyResolver`、最终连接边界、`client()`、`check_transfer_host()` |
| `core/session` | `SessionHandle` / actor / 档案与身份持久化 / 全局日志订阅器 / 第三方图片抓取与图床上传 / 版本更新检查与最终状态合并 |
| `core/audio` | 设备枚举、双线程采集/播放、Opus、VAD、jitter/PLC、软削波 |
| `plugins/flspeak_ffi` | Dart 侧类型、转发、事件桥、生成物 |
| `lib/` | UI、状态收敛、本地化、Dart 日志观察器 |

## 与 tsclient-rs 的关系

依赖 crates.io 上 `Cargo.toml` 声明的 `tsclient-rs`。上游是 teamspeak-js 的结构化移植，公共 API 刻意与 JS 对齐，所以本项目的连接边界逻辑留在 `core/proto`，不推回上游；仅将中性的纯增量改动提交上游 PR（候选见[双线程全双工音频架构](../.agents/notes/implemented/architecture/2026-10-18-full-duplex-audio.md)）。上游为每个处理器、每个包 spawn 一个任务，因此每类事件只注册一个处理器。本地替换上游调试的方式见[开发流程](development.md#本地改上游-tsclient-rs)。

## 尚未接线

- 聊天图片：官方 myTS 附件只显示“不支持的图片格式”；第三方 URL 抓取与 HTTP PUT 图床上传已接线，磁盘缓存与解码像素上限尚未接线。详见 [images.md](images.md)。
- 聊天正文：Dart `MessageContent` 渲染 TS6 Markdown 的一个子集；原始文本不做转换，历史里保留原样。
- TSDNS：可选 legacy fallback，当前只做 SRV，未实现 TSDNS。
- 文件传输：频道文件浏览、下载和进度已接线；普通文件上传 UI、断点续传尚未接线。详见 [channels.md](channels.md)。
- 历史清除入口：历史已持久化并回放，设置页还不能清除。
- 音频处理：没有回声消除（AEC）、自动增益控制（AGC）与去混响；上行语音降噪见[音频](audio.md)。
- 频道创建/删除没有实时事件，通过每 30 秒轮询一次快照同步。
- 身份升级的挖矿进度只有开始/完成事件，没有百分比。

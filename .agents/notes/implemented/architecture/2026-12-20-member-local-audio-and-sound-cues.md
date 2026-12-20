# Agent Note: 单人本地音频与混音管线提示音

Status: implemented

## Problem

在多人语音频道中，不同远端成员的实际采集响度与底噪差异明显，用户需要对单个成员独立调节本地响度或一键静音，且该偏好须在重连 `client_id` 变化及同 `uid` 多开客户端间保持一致、不改动服务器状态。同时，连接/断线、频道人员变动、被戳、收到私信以及开关麦克风/扬声器缺少轻量听觉反馈；若额外打开第二条系统音频流播提示音，不仅与既有设备热切换、扬声器静音门控和无头托盘后台驻留割裂，还会引入额外系统资源占用与首字吞音问题。

## Decision

- **按成员全局 `uid` 的本地音量与本地静音**：在 `core/audio` 中新增 `member_audio` 模块并在 `PlaybackPipeline` 的 `Talker` 混音前施加 `-100%` 至 `+100%` 线性增益偏移（`((100 + offset) / 100.0)`，对应 `0.0–2.0` 线性倍数）及独立本地静音标志；增益变更按 10 ms（480 帧）线性斜坡平滑插值，避免突变咔嗒声。本地静音直接清零解码输出 PCM，并将其排除在活跃说话人列表（隐藏说话光环）、`priority_buf` 闪避检测与 `remote_rms` 统计之外，确保界面、闪避与电平语义一致。`core/session` 的 `AudioSettings`（schema v6）按成员全局 `uid` 持久化非默认覆盖表（LRU 上限 256 条，`0%` 且未静音自动淘汰），Actor 在快照与加入/离开事件中将该表解析并下发至所有匹配的在线非自身 `client_id`。
- **单总线混音本地提示音与解码安全边界**：内置 13 项提示音（`connect`、`disconnect`、`channel_join`、`channel_leave`、`poke`、`dm_receive`、`mic_unmute`、`mic_mute`、`speaker_unmute`、`speaker_mute`、`stream_start`、`stream_join`、`stream_stop`）归入 7 个开关分组（`connection`、`channel`、`poke`、`direct_message`、`microphone`、`speaker`、`screen_share`），由 `tool/generate_cues.dart` 生成至 `assets/sounds/*.ogg`，并在冷启动 `runApp` 与自动建连前通过 `rootBundle` 注入 Rust（无头重接时跳过重复注入）。自定义提示音原子写入 `<store_dir>/sound_cues/<cue_id>.<ext>`（限制 `<= 2 MiB` 且 `<= 5 s`），通过 `core/audio::cues` 统一解码：Ogg Opus 使用纯 Rust Ogg 页拆包与现有 `rusty-opus`（处理 `pre_skip`、`output_gain` 与 EOS 裁剪），WAV/Ogg Vorbis/MP3/FLAC 使用可选依赖 `symphonia`。解码严格按 `48_000 × 5` 帧流式熔断防 OOM，统一重采样为 48 kHz 立体声 `f32`、清理非有限值、峰值限幅至 `0.85` 并加 2 ms（96 帧）首尾淡入淡出。
- **门控时序、互斥打断与空闲流生命周期**：提示音在远端语音扬声器静音门控及 `remote_rms` 计算之后混入播放总线，`speaker_mute` 携带 `bypass_deafen: true`，使关闭扬声器时远端人声即刻归零而该提示音仍可完整播完，后续普通提示音则被抑制。同组新音以 5 ms（240 帧）淡出打断旧音，限制并发上限 4 与槽位容量 8 以防叠加失真。播放流空闲挂起时长设为 12 s 并带 30 ms（1440 帧）冷启动微静音预热（预热期间冻结提示音游标）防吞短音效首字；`StopSession` 立即向前端通报 `ready: false` 但允许在途 `disconnect` 提示音在原流播完，试听与断连态提示音按需开启临时输出流并在尾音排空或 12 s 空闲后自动关闭。
- **极简 `prism_ui` 交互与无损组件迁移**：成员右键菜单与紧凑端菜单复用 `SecondaryMenu`、`ContextMenuRegion` 与 `prism_ui` `PopupMenu`，保持无分隔线的紧凑纯动作列表：「私信」「戳一戳」后紧跟单个「本地音频」入口，再列为权限管理与踢出项。音量滑块与本地静音开关合入 `showAppModal` 的「本地音频」弹窗（与权限管理一致的模态入口），内含 `Switch`、`-100%` 至 `+100%` `Slider`、重置按钮与带符号百分比；成员详情页常驻只读显示带符号百分比（含 `0%`）。静音态拖动滑块仅在目标值大于 `-100%` 时自动解除本地静音（`-100%` 保持静音）；拖动过程以 `persist: false` 合并下发，松手、重置、切换静音与弹窗销毁兜底时以 `persist: true` 写盘。本地静音以独立图标与 `TonalChip` 表达。同步将触及的旧手写行容器与状态胶囊迁移至 `PressSurface` 与 `TonalChip`，不改变既有交互语义与测试覆盖。设置页在二级「通用」下新增三级「提示音」子页，包含总开关、提示音音量滑块与 7 个分组行（点击弹出 `showAppModal` 管理组内 1–3 项音效的试听、替换与恢复默认）。

## Alternatives considered

- **使用 `0%–200%` 绝对百分比刻度**：绝对刻度需要用户心算 `100%` 为基准，且 `0%` 会产生与「本地静音」重叠的隐性无声状态；采用 `-100%` 至 `+100%` 偏移刻度更直观表达增减，并明确保留 `muted` 作为独立语义（仅拖动 `> -100%` 时解除）。
- **依赖 `symphonia` 统一解码所有格式（含 Opus）**：`symphonia` 0.5 不自带 Opus 解码器；直接复用项目已有的 `rusty-opus` 搭配轻量纯 Rust Ogg 拆包既避免引入额外 C 依赖，又保证与语音频道解码一致。
- **为提示音另开第二条系统音频输出流**：双输出流会与扬声器静音、设备切换及无头托盘生命周期脱节，并在移动与桌面平台上增加音频会话竞争；单总线混音以 12 s 空闲挂起和 30 ms 预热即可同时兼顾低功耗与首字完整性。
- **保留按住说话起止提示音**：高频瞬时按键场景下提示音容易干扰语音沟通且并非用户所需，最终精简为 10 项核心事件提示音与 6 个分组开关。
- **把音量滑块直接暴露在右键菜单或成员详情页，或拆分多个音频菜单项**：滑块卡片堆在菜单顶部会撑大并破坏动作列表节奏，菜单分隔线与多个音频条目也会拉长列表；常驻详情页则让只读资料页变成调节面板。改为无分隔线纯动作菜单、单个「本地音频」模态弹窗，详情页仅只读显示带符号百分比（含 `0%`）。
- **使用 `@visibleForTesting` 私有 `PopupMenuCard` 拼装滑块弹窗**：依赖测试可见内部原语会在 `prism_ui` 升级时带来无预警破坏风险，改为组合公开 `AnchoredPopupRoute`、`LiquidGlass`/`Surface`、`Slider` 与 `PopupMenu`。

## Consequences

- `AudioSettings` schema 版本升至 `6`，`SettingsManager::update_audio_from_json` 合并前端偏好时始终保留 `member_audio` 与 `sound_cues`；断连与重连不会清空前端内存中的覆盖表与提示音设置。
- `lib/main.dart` 在冷启动与重接两类路径均捕获 `SessionBootstrap`，在单次 `hydrate()` 中原子获取 `memberAudio`、`soundCues`、`micGainDb`、`servers` 与 `serverIcons`，同时避免向 `SessionController.build()` 增加额外启动 FFI 调用而破坏测试替身。
- 所有音频处理、解码与混音均留在 Rust 侧闭环执行，FFI 仅传递控制参数、事件与元数据，零音频样本跨 FFI。

## Testing

- `core/audio` 单元测试覆盖：单人增益线性斜坡与静音排除（说话光环/优先闪避/`remote_rms`）、13 项内置 `.ogg` 真实解码、Ogg Opus 裁剪与 `symphonia` 回退、超长 5 s 流式熔断与峰值限幅、`speaker_mute` 门控后混入与 `bypass_deafen`、同组 5 ms 淡出打断、并发上限与临时流生命周期。
- `core/session` 单元测试覆盖：schema v6 归一化与 256 条 LRU 淘汰、偏好 JSON 合并保留、自定义音效原子写入与清理、重连 `client_id` 变更及同 `uid` 多开同步、初始连接与自身切频道快照防洪峰、全部 13 项事件触发（含屏幕共享自己/他人起止与加入防重）与预览绕过开关。
- `plugins/flspeak_ffi` 测试覆盖：新增视图、事件、错误映射与 `hydrate()` 透传；Flutter 测试覆盖：冷启动水合、控制器合并与断连保留、右键菜单无分隔线纯动作与单一本地音频入口、本地音频弹窗的音量/静音持久化与 `-100%` 静音联动（关闭弹窗兜底写盘）、详情页常驻只读显示音量百分比（含 `0%`）、本地静音隐藏光环与状态图标、三级「提示音」设置页与弹窗试听/替换/恢复默认。

## Related

- [音频架构](../../../../docs/audio.md)
- [术语表](../../../../GLOSSARY.md)
- [音频帧不过 FFI](2026-10-08-audio-boundary.md)
- [双工音频引擎](2026-10-18-full-duplex-audio.md)
- [麦克风增益流水线与隐式设备记忆](2026-12-13-microphone-gain-and-device-memory.md)
- [设置页三级导航与子标题规范](2026-11-07-settings-three-level-navigation-and-subheadings.md)

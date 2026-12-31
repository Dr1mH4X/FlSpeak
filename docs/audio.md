# 音频

## 全双工线程边界

采集（`voice-capture`）与播放（`voice-playback`）跑在两条独立线程，互不阻塞；cpal 回调只读写无锁环形队列，严禁分配、加锁、IO 或动态格式化（日志只用 `core/audio` 的静态字面量宏，由 `tool/check_repo_rules.dart` 校验）。控制命令与语音帧分走两条有界通道，避免语音洪峰挤掉静音/停采指令；编码后的语音包回交 `session` actor 串行调用 `send_voice`。

## 频道 Codec 与上行不变量

- **频道属性决定编码器**：TeamSpeak 的 codec 与 `codec_quality`（0–10）属于频道而非客户端全局配置，Opus 不支持中途切换声道数，进入 codec 4（Opus Voice 单声道）与 codec 5（Opus Music 立体声）频道必须重建编码器；目标码率随频道 `codec_quality` 动态映射并在切换频道或实时编辑频道质量时热更新，其中 Opus Voice 映射至 `16–64 kbps` 并显式声明 `OPUS_SIGNAL_VOICE` 以保持在 SILK/Hybrid 模式内确保带内 FEC 生效，Opus Music 映射至 `32–128 kbps` 留出 VBR 峰值余量；48 kHz 浮点采集链按固定六槽串联（80 Hz 二阶高通 → DeepFilterNet3 与基于 `lsnr` 的停顿软噪声门 → 麦克风增益与 `-1.5 dBFS` 联动限幅 → 联合 VAD/PTT 与双帧预卷 → 淡入淡出、末端软饱和与 Opus 编码），其中高通、DeepFilterNet3（10 ms 子帧连续双解码、20 ms 帧内两个 `lsnr` 取最大值、异步加载预热与 10 ms 双流交叉淡化、两级实时超时退化）及停顿软噪声门仅作用于 codec 4 并在 codec 5 自动旁路，麦克风增益（`-20 dB` 至 `+20 dB`，含正向放大去直流、逐样本平滑插值与双声道联动峰值限幅）在 codec 4 与 codec 5 均生效。
- **自适应 Opus 带内 FEC**：Opus Voice 编码器默认开启带内 FEC 但在零丢包时将 `packet_loss_perc` 保持为 `0`（不设保底），由 `session` 侧自适应控制器根据网络遥测与本地保活丢包经 EWMA 平滑与迟滞挡位动态调整 `0%–25%` 冗余，并在单包超过 484 字节上限时退化保护包体积。
- **包体积与过期门控**：TeamSpeak 单包上限 500 字节，编码器与 actor 共用 484 字节载荷预算；actor 发送前丢弃过期包并复核连接、频道、codec、静音与 PTT 状态，状态变更立即使在途旧包失效。
- **停发与静音语义**：mute/deafen 立即清空采集与待发缓冲并停发（仅在结束活跃发言段时补发单个 0 字节 EOS 尾包），解静音后绝不补发旧音频。
- **麦克风测试回环**：本地回环锁定 codec 4 并按自由发言拾音以完整复用同一条六槽采集链路（80 Hz 高通、DeepFilterNet3、停顿软噪声门、麦克风增益与联合 VAD），不向服务器发包、不计入活跃说话人或远端电平；已连接服务器时临时标记 `client_away=1`，退出后原样恢复会话状态。

## 下行与设备策略

- 每个远端说话人维护独立 `OpusDecoder` 与自适应 jitter/FEC/PLC 状态机；0 字节 EOS 尾包触发平滑淡出而不走 PLC；deafen 清空远端说话人状态但保留本地测试回环。
- **优先发言人自动闪避（Priority Speaker Ducking）**：播放混音层按 `priority_buf` / `normal_buf` 双总线混音，在应用本地静音与单人增益后仅当同频道优先发言人存在超过 `-80 dBFS`（`1e-4`）门限的有效输出 PCM 时，以 25 ms 起音 / 250 ms 保持 / 350 ms 释放的逐样本指数包络将其他普通远端说话人平滑压低 `-15 dB`；多位优先发言人之间互不闪避，本地麦克风测试回环不受闪避影响。
- **单人本地音量与本地静音**：播放混音层按成员全局 `uid` 应用 `-100%` 至 `+100%` 线性增益偏移（`((100 + offset) / 100.0)`，范围 `0.0–2.0`）与独立本地静音标志；增益变化经 10 ms（480 帧）线性斜坡平滑过渡，本地静音直接清零输出 PCM 并将其排除在活跃说话人列表（说话光环）、`priority_buf` 闪避触发与远端 RMS 之外，不改变服务器状态。覆盖表按 `uid` 持久化于 `AudioSettings`（schema v6，LRU 上限 256 条，默认 `0%` 且未静音条目自动淘汰），并在成员重连 `client_id` 变化及同 `uid` 多开客户端间自动同步。
- **本地事件提示音**：13 项内置提示音（`connect`、`disconnect`、`channel_join`、`channel_leave`、`poke`、`dm_receive`、`mic_unmute`、`mic_mute`、`speaker_unmute`、`speaker_mute`、`stream_start`、`stream_join`、`stream_stop`）归入 7 个开关分组（`connection`、`channel`、`poke`、`direct_message`、`microphone`、`speaker`、`screen_share`），由 `tool/generate_cues.dart` 生成至 `assets/sounds/*.ogg`，冷启动时经 `rootBundle` 在 `runApp` 与自动建连前预加载进 Rust，直接混入播放主总线（不占用第二条系统音频流，天然兼容无头托盘与设备切换）。自定义提示音原子写入 `<store_dir>/sound_cues/<cue_id>.<ext>`（上限 2 MiB、5 s），其中 Ogg Opus 经纯 Rust Ogg 拆包与 `rusty-opus` 解码，WAV/Ogg Vorbis/MP3/FLAC 经 `symphonia` 解码；解码按 `48_000 × 5` 帧流式熔断防 OOM，统一重采样至 48 kHz 立体声 `f32`、清理非有限样本、峰值限幅至 `0.85` 并施加 2 ms（96 帧）首尾淡入淡出。提示音在远端语音静音门控与 `remote_rms` 统计之后混入，`speaker_mute` 标记 `bypass_deafen: true` 以确保关闭扬声器时远端人声即刻归零但该提示音完整播完且后续普通提示音被抑制；同组新音以 5 ms（240 帧）淡出打断旧音，并发上限 4、队列容量 8。播放流空闲挂起时长为 12 s，冷启动带 30 ms（1440 帧）微静音预热并暂挂提示音游标以防吞首字；`StopSession` 允许在途 `disconnect` 提示音在原流播完，试听与断连态提示音按需开启临时流并在尾音排空或空闲 12 s 后自动关闭。
- **设备热重载与路由策略**：切换设备只重建受影响方向，不影响协议会话。系统音频设备拓扑变更采用事件驱动监听（Windows 经 `IMMNotificationClient` 覆盖 `eConsole`/`eCommunications` 默认设备变更及端点增删与状态变更，macOS 经 CoreAudio 监听 `kAudioHardwarePropertyDevices` 与默认输入/输出设备，Android 经路由桥复用 `AudioDeviceCallback`），零轮询、回调内零堆分配/加锁/COM 查询并做防抖合并；Linux 当前默认使用 ALSA（无 PipeWire/PulseAudio 默认设备热切换事件流）。有限重试耗尽进入 `RecoveryState::Failed` 后，在活跃态且非 `PermissionDenied` 时由拓扑事件自动唤醒恢复；挂起态的采集与播放流收到拓扑事件时检查流错误并核验显式指定设备是否已移除；设备列表刷新由无载荷 `AudioDevicesChanged` 通知驱动，`session` 与 UI 均不常驻设备列表缓存。Android 端过滤虚拟占位端点并归并内置麦克风/扬声器，完整保留外接有线/蓝牙/USB 设备；麦克风增益按物理输入设备的跨平台稳定指纹隐式记忆（系统默认自动关联实际默认物理设备，热重路由与设备失效回退时自动同步），界面仅暴露当前生效设备的单一增益滑块。

## 电平

- 电平通道只传本端发送与远端混音两个 0–1 标量，绝不携带样本；经独立最新值缓存合并到 FFI 事件流，慢消费者直接跳过中间读数。
- 采集与播放携带电平代次（已连接用连接代次，未连接麦克风测试用独立测试代次）；断连、停测、静音或代次切换立即清零读数，旧代次迟到回调不得污染当前画面。
- 进入 `ShallowSleep` / `DeepSleep` 时停止 RMS 计算与 50 Hz 推送，但采集、编解码、混音与播放线程保持运行。

## 失败语义

设备打开失败只派发 `Voice` 提示并保持协议会话（聊天、频道、文件传输不受影响）；音频线程 panic 不得拖死 actor。

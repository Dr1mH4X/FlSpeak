# Agent Note: 纯 Rust DeepFilterNet3 降噪与六槽采集管道

Status: implemented

## Problem

基于轻量 Bark 频带实数掩码（如 RNNoise v0.1）与纯能量门控的采集链路在日常语音场景存在明显短板：面对风扇与空调稳态底噪、机械键盘与鼠标等瞬态杂音时说话期间仍残留明显底噪与敲击声；纯能量门限无法结合神经网络语音置信度，停顿期与尾音阶段易被杂音或远场低音量环境人声误触发；缺少前置高通滤波时，低频敲桌与喷麦气流会直接冲击降噪与 VAD。同时四端发布矩阵涵盖 Windows、macOS（x64/arm64）、Linux 与 Android，仓库须保持纯 Rust 零 C/C++ 工具链与离线自洽，不得引入运行时外部权重下载破坏连接边界。

## Decision

- **纯 Rust DeepFilterNet3 推理子模块与四端统一引擎**：全平台（桌面与 Android）统一以 48 kHz 原生 **DeepFilterNet3 标准版**（约 30 ms STFT/前瞻算法延迟，`f32` 单精度）作为唯一语音降噪引擎。在 `core/audio/src/denoise/` 下按职责拆分为 DSP 数学（`dsp`）、ONNX 归档编译与推理引擎（`engine`）及异步生命周期控制器（`slot`），全部错误以 `thiserror` 结构体 `DenoiseError` 强类型传播。依赖仅来自 crates.io 纯 Rust 包（`tract-onnx`、`tract-pulse`、`realfft`、`num-complex`、`flate2` 的 `rust_backend` 与无 `xattr` 的 `tar`），零 Git 依赖、锁定单线程执行以规避 Android 大小核线程抢占与热节流，并按 MIT/Apache-2.0 在 [开源软件声明](../../../../assets/THIRD_PARTY_NOTICES.txt) 规范署名。
- **连续双解码推理与受监督高频 ERB 掩码**：在 DeepFilterNet3 的训练图结构中，`df_dec` 直接基于原始频谱覆写 `0–4.8 kHz`（前 `nb_df = 96` 频点），因此 `erb_dec` 仅在 `>= 4.8 kHz` 高频段受监督、低频 ERB 频带未受监督。引擎在完整模式（`Full`）下始终连续执行 `enc → erb_dec`（仅掩码 `>= 4.8 kHz`）`→ df_dec`（覆写 `0–4.8 kHz`），不做高信噪比语中跳步或 `-12 dB` 硬切零，以保持 `erb_dec`/`df_dec` 循环状态持续在线、消除低频梳状衰减水声与清辅音截断，仅在连续 100 ms 低于 `-100 dBFS` 的纯数字零静音段防呆跳过；一级过载退化（`ErbHighBandOnly`）跳过 `df_dec` 且仅对受监督的 `>= 4.8 kHz` 施加 ERB 掩码，保持 `0–4.8 kHz` 人声核心无损。
- **独立权重 crate 静态内嵌**：将约 8 MB 的上游压缩归档 `DeepFilterNet3_onnx.tar.gz` 随仓库存放于独立零依赖内部 crate `core/df3-weights` 并经 `include_bytes!` 导出，仅由 `core/audio` 的 `audio` feature 依赖。修改 `core/audio` 源码不再触发 8 MB 资产重哈希与重编；OS 动态库按需分页映射使关闭降噪时不常驻物理内存；四端、桌面无头托盘与 `cargo test` 零路径部署自洽，严格守住 [连接边界](../../../../docs/connection-boundary.md)。
- **固定六槽采集管道与 10 ms / 20 ms 帧长对齐**：48 kHz 浮点采集链路固定串联六槽并按功能开关与频道 codec 决定执行或透传，随帧携带 `FrameMeta { lsnr_db: Option<f32> }` 元数据，且「测试麦克风」本地回环（`enter_loopback` 锁定 `codec 4` 与自由发言）完全复用同一条六槽链路。具体顺序与对齐规则如下：
  1. **80 Hz 二阶 Butterworth 高通滤波（`hpf`）**：仅 `codec 4` 常驻，先切直流偏置、敲桌震动与空调低频轰鸣；`codec 5`（Opus Music 立体声）自动旁路以保低频与零相位无损。
  2. **DeepFilterNet3 + 停顿软噪声门（`denoise` + `gate`）**：仅 `codec 4` 在降噪开启时执行，`codec 5` 自动旁路。每个 20 ms（960 样本）采集帧拆分为两个 10 ms（480 样本）子帧，依次执行高通、DF3 与停顿软噪声门；每 10 ms 子帧产出局部信噪比 `lsnr`，20 ms 帧边界取两个 10 ms 子帧有效 `lsnr` 的最大值作为本 20 ms 帧的 `FrameMeta.lsnr_db`（两子帧均无有效值时为 `None`）。停顿软噪声门紧接 DF3 输出、位于手动增益上游，利用 `lsnr` 领先合成输出 10 ms 的时序优势，采用 `-7.5 dB` 开门 / `-10.5 dB` 维持迟滞、约 `2 ms` 快速平滑起音、`200 ms` 保持（处于 `150–250 ms` 区间）与 `80 ms` 平滑释放，将非人声停顿衰减至约 `-26 dB`（处于 `-24` 至 `-30 dB` 区间）而非硬切零，既避免后置 `+20 dB` 增益放大停顿底噪，又防止压低开口清辅音或产生死寂抽吸感。
  3. **麦克风增益与峰值限幅（复用 `MicConditioner`）**：位于 DF3 与软噪声门下游，提供 `-20 dB` 至 `+20 dB` 隐式按设备记忆手动增益、`-1.5 dBFS` 双声道联动峰值限幅及正向放大所需的 `18 Hz` 去直流。由于 DF3 内置 1 秒时间常数的 ERB 均值与复数单位归一化，增益后置使拖动滑块不震荡 DF3 内部状态，且 DF3 始终处理未经限幅非线性畸变的线性原始波形；链路不引入常开 AGC，防止静默期抬升同屋背景人声。
  4. **联合开麦控制与双帧预卷（`HybridVad` / PTT）**：自由发言模式下，当 `FrameMeta.lsnr_db` 为 `Some(lsnr)` 时采用两个 10 ms 子帧 RMS 的较大值评估近场能量，要求同时越过 `lsnr` 门限（`0.0 dB` 开麦、`-7.0 dB` 维持）与增益后近场能量门限（迟滞关断比例 `0.65`）才开麦，既拦截机械键盘脉冲又挡住低音量远场环境人声；当 `lsnr_db` 为 `None`（降噪关闭、预热、`codec 5` 或过载透传退化）时退化为经典 20 ms 平均绝对振幅迟滞 VAD，保持默认 `0.015` 门限在无降噪场景不误触发。自由发言开麦前保留最近 2 帧（40 ms）`preroll`，经 `VoicePacer` 按 20 ms 节拍平稳送出以保住弱辅音起音。按住说话模式按按键状态发包，上游降噪、软门与增益限幅照常工作。
  5. **开麦首帧 `2.5 ms` 线性淡入、停嘴末帧 `7.5 ms` 线性淡出、末端软饱和封顶（`soft_ceiling_frame`）与 Opus 编码发送**。
- **异步模型生命周期、预热双流交叉淡化与两级过载退化**：开启降噪时由后台线程按单调代次号构建并优化 `tract` 图，快速开关连点自动解绑旧通道并丢弃过期代次的成功实例或错误结果；预热期间采集循环保持透传并置 `lsnr = None`，模型就绪后先用实时输入跑满 3 帧（30 ms）内部滑窗再以 10 ms（480 样本）线性交叉淡化切入，消除首帧空白掉音。关闭降噪或二级过载退化切回透传时，由旧后端再跑最后 10 ms 子帧与透传流做 10 ms 交叉淡化，随后交由后台线程释放权重内存。运行期看门狗监测每 20 ms 帧推理耗时：连续 5 帧超过 18 ms 预算先进入一级退化（`ErbHighBandOnly`），若仍持续超时或模型异常则进入二级退化回退透传（保留 80 Hz 高通与能量迟滞 VAD）并经静态日志宏记录告警；一级退化下连续 150 帧满足半预算后自动重建 `df_dec` 循环状态并恢复完整 DF3，且 `Full ↔ ErbHighBandOnly` 切换均在同一帧内合成两路相位对齐频谱做 10 ms 真双流交叉淡化。
- **极简设置面**：沿用「设置 > 语音 > 麦克风」现有的降噪开关、麦克风增益滑块与测试麦克风布局，不额外暴露自由发言触发门限控件。

## Alternatives considered

- **保留高信噪比跳步（`lsnr > 20/30 dB` 跳过 `df_dec`/`erb_dec`）与 `-12 dB` 硬切零**：虽可节省极少量算力，但在 DF3 权重下跳过 `df_dec` 会暴露未受监督的 `erb_dec` 低频 `0.14–0.38` 掩码导致严重梳状水声与音量塌陷，冻结 GRU 状态也会在重入时产生毛刺，硬切零则违背 `-26 dB` 软噪声门体验并吞掉弱辅音；全程连续推理实测仅占极低单核预算，稳定性与听感远优于跳步。
- **无降噪退化模式同样改用 10 ms 子帧最大 RMS**：对纯宽带底噪而言 10 ms 最大 RMS 比 20 ms L1 均值高出约 20%–35%，会使默认 `0.015` 门限在关闭降噪时对常规室内底噪误触发；按 `lsnr` 有无分流能量度量可在开启 DF3 时提速起音检出、关闭降噪时维持原有抗误触表现。
- **保留 `nnnoiseless` 作为双档轻量回退引擎**：引入档位概念与两套独立噪声门/VAD 参数维护成本；四端统一 DF3 配合两级看门狗退化可保持单开关极简心智并在弱机上平滑兜底。
- **选用 GTCRN（16 kHz 核心）或自研移植 RNNoise v0.2**：GTCRN 需高低频拆分且极限机械键盘抑制弱于 48 kHz 原生复数深滤波的 DF3，RNNoise v0.2 仍属 22 频带实数掩码架构且缺乏 Rust 现成实现。
- **引入 C++ ONNX Runtime（`ort`）或操作系统原生语音隔离（`VoiceProcessingIO` / APO / Android 硬件 DSP）**：C++ 运行时会破坏纯 Rust 跨平台工具链洁净度并增加四端动态库分发负担；OS 原生语音处理在 Linux 与通用 USB 麦上不一致，且会破坏既有的媒体音质与屏幕共享音频隔离边界。
- **通过 Cargo Git 依赖直接拉取上游 `deep_filter` crate**：会引入仓库唯一的 Git 依赖并拖入旧版 `tract` 与多通道/WAV 无关模块，不利于 Rust 2024、零 `unwrap` 门禁以及精细的两级超时控制。
- **把权重放入 Flutter `assets/` 或构建期联网拉取**：Flutter assets 需要跨 FFI 传路径、在 Android 上额外拷贝落盘并影响桌面无头托盘与纯 Rust 单测自洽；构建期拉取则会破坏离线构建体验。
- **停顿软噪声门硬切零或引入常开 AGC**：硬切零在语尾与呼吸间隙会产生明显吞字与死寂抽吸感；常开 AGC 会在静默期抬升增益，把同屋室友或电视背景人声放大成主声。

## Consequences

- `core/df3-weights` 一次性引入约 7.6 MiB 压缩静态权重，Rust 动态库产物因权重与 `tract-onnx`/`tract-pulse` 纯 Rust 推理栈合计增加约 12–16 MiB，语音频道增加约 30 ms DF3 算法延迟；`cargo test -p audio --no-default-features` 保持零推理依赖编译。
- 音频设置 Schema、FFI 协议与 Flutter 设置界面保持向后兼容；「麦克风增益」滑块拖动与「测试麦克风」本地回环直接反映六槽链路真实上行效果。
- 增益与限幅在六槽链路中位于 DF3 与软噪声门下游的契约同步记录于 [麦克风增益流水线与隐式设备记忆](2026-12-13-microphone-gain-and-device-memory.md)。

## Testing

- `core/df3-weights` 单元测试校验内嵌归档体积与 Gzip 魔数。
- `core/audio` 单元测试覆盖：80 Hz 高通滤波直流与低频衰减及通带保真；停顿软噪声门 2 ms 起音、200 ms 保持、释放至约 `-26 dB`、迟滞带拦截微弱瞬态杂音及 `lsnr = None` 透传；联合 VAD 在 `Some(lsnr)` 下对后半帧弱起音的 10 ms 最大 RMS 检出、拦截机械键盘敲击与远场低音量人声及 `lsnr = None` 下中等底噪不误触发；DF3 STFT/ISTFT 重建、ERB 滤波器组与连续双解码在室内轻噪下无低频水声塌陷、高频 ERB 一级退化不损低频人声及 `-45 dBFS` 动圈麦保真；异步加载 3 帧预热切入、快速开关连点丢弃过期代次、两级过载退化与 `df_dec` 重置的双流 10 ms 交叉淡化；2 帧 `preroll` 在自由发言弱起音保字、强机械键盘零误开麦以及经 `VoicePacer` 与回环延迟队列零丢包送出；`codec 5` 自动旁路与「测试麦克风」回环复用六槽链路。

## Related

- [音频架构](../../../../docs/audio.md)
- [连接边界](../../../../docs/connection-boundary.md)
- [开源软件声明](../../../../assets/THIRD_PARTY_NOTICES.txt)
- [麦克风增益流水线与隐式设备记忆](2026-12-13-microphone-gain-and-device-memory.md)
- [双工音频引擎](2026-10-18-full-duplex-audio.md)
- [发送侧电平](2026-11-21-transmit-level-meter.md)

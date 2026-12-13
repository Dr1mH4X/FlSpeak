# Agent Note: 纯 Rust DeepFilterNet3 降噪与六槽采集管道

Status: implemented

## Problem

基于 `nnnoiseless`（2017 版 RNNoise v0.1，约 85 KB 权重、22 个 Bark 频带实数掩码）与纯能量门控 `EnergyVad` 的采集链路在日常语音场景下存在明显短板：面对风扇与空调稳态底噪、机械键盘与鼠标等瞬态杂音时说话期间仍残留明显底噪与敲击声；`CapturePipeline` 未消费神经网络的语音置信度且能量门限固定，停顿期与尾音阶段易被杂音或远场低音量环境人声误触发；采集链路缺少前置高通滤波，低频敲桌与喷麦气流会直接冲击降噪与 VAD。同时四端发布矩阵涵盖 Windows、macOS（x64/arm64）、Linux 与 Android，仓库须保持纯 Rust 零 C/C++ 工具链与离线自洽，不能引入运行时外部权重下载破坏连接边界。

## Decision

- **纯 Rust 精简 DeepFilterNet3 推理管线与四端统一替换**：全平台（桌面与 Android）彻底移除 `nnnoiseless`，统一以 48 kHz 原生 **DeepFilterNet3 标准版**（约 40 ms 算法延迟，`f32` 单精度）作为唯一语音降噪引擎。在 `core/audio` 内直接基于 crates.io 纯 Rust 依赖（`tract-onnx`、`tract-pulse`、`realfft`、`num-complex`、`flate2` 的 `rust_backend` 与无 `xattr` 的 `tar`）实现精简 STFT/ISTFT、ERB 滤波器组、指数归一化与复数深滤波前向管线，零 Git 依赖、锁定单线程执行以规避 Android 大小核线程抢占与热节流，并按 MIT/Apache-2.0 在 [第三方代码](../../../../docs/THIRD-PARTY.md) 规范署名。
- **独立权重 crate 静态内嵌**：将约 8 MB 的上游压缩归档 `DeepFilterNet3_onnx.tar.gz` 随仓库存放于独立零依赖内部 crate `core/df3-weights` 并经 `include_bytes!` 导出，仅由 `core/audio` 的 `audio` feature 依赖。修改 `core/audio` 源码不再触发 8 MB 资产重哈希与重编；OS 动态库按需分页映射使关闭降噪时不常驻物理内存；四端、桌面无头托盘与 `cargo test` 零路径部署自洽，严格守住 [连接边界](../../../../docs/connection-boundary.md)。
- **固定六槽采集管道与 10 ms / 20 ms 帧长对齐**：48 kHz 浮点采集链路固定串联六槽并按功能开关与频道 codec 决定执行或透传，随帧携带 `FrameMeta { lsnr_db: Option<f32> }` 元数据，且「测试麦克风」本地回环（`enter_loopback` 锁定 `codec 4` 与自由发言）完全复用同一条六槽链路。具体顺序与对齐规则如下：
  1. **80 Hz 二阶 Butterworth 高通滤波（`hpf`）**：仅 `codec 4` 常驻，先切直流偏置、敲桌震动与空调低频轰鸣；`codec 5`（Opus Music 立体声）自动旁路以保低频与零相位无损。
  2. **DeepFilterNet3 + 停顿软噪声门（`denoise` + `gate`）**：仅 `codec 4` 在降噪开启时执行，`codec 5` 自动旁路。每个 20 ms（960 样本）采集帧拆分为两个 10 ms（480 样本）子帧，依次执行高通、DF3 与停顿软噪声门；每 10 ms 子帧产出局部信噪比 `lsnr`，极低 `lsnr` 纯噪段跳过解码器省电；20 ms 帧边界取两个 10 ms 子帧有效 `lsnr` 的最大值作为本 20 ms 帧的 `FrameMeta.lsnr_db`（两子帧均无有效值时为 `None`）。停顿软噪声门紧接 DF3 输出、位于手动增益上游，采用约 5 ms 平滑起音、约 200 ms 保持（处于 150–250 ms 区间）与约 80 ms 平滑释放，将非人声停顿衰减至约 `-26 dB`（处于 `-24` 至 `-30 dB` 区间）而非硬切零，既避免后置 `+20 dB` 增益放大停顿残余底噪，又减少吞尾音与死寂抽吸感。
  3. **麦克风增益与峰值限幅（复用 `MicConditioner`）**：从旧版降噪上游移至 DF3 与软噪声门下游，继续提供 `-20 dB` 至 `+20 dB` 隐式按设备记忆手动增益、`-1.5 dBFS` 双声道联动峰值限幅及 `codec 5` 所需的 18 Hz 正向去直流。由于 DF3 内置 1 秒时间常数的 ERB 均值与复数单位归一化，增益后置使拖动滑块不再震荡 DF3 内部状态，且 DF3 始终处理未经限幅非线性畸变的线性原始波形；本期不上 AGC 以防放大同屋背景人声，接口保留 `FrameMeta` 扩展位。
  4. **联合开麦控制（`HybridVad` / PTT）**：自由发言模式下，当 `FrameMeta.lsnr_db` 为 `Some(lsnr)` 时要求同时越过 `lsnr` 神经语音门限与增益后近场能量门限才开麦，并以更低的迟滞关断门限维持发言与 hangover 尾音，既拦截键盘敲击又挡住低音量远场室友声；当 `lsnr_db` 为 `None`（降噪关闭、模型预热中、`codec 5` 或过载透传退化）时自动退化为纯能量迟滞 VAD。按住说话模式按按键状态发包，上游降噪、软门与增益限幅照常工作。
  5. **淡入淡出、末端软饱和封顶（`soft_ceiling_frame`）与 Opus 编码发送**。
- **异步模型生命周期、短交叉淡化与两级过载退化**：开启降噪时由后台线程构建并优化 `tract` 图（带单调代次号，快速连点自动丢弃过期任务），预热期间采集循环直接透传并置 `lsnr = None`，绝不阻塞实时音频回调或 `voice-capture` 命令队列；关闭降噪时立即切回透传并将旧模型移交后台线程释放内存。模型异步切入、关闭卸载以及过载退化切换透传时，在过渡边界施加 10 ms（480 样本）线性交叉淡化以消除波形跳变爆音。运行期看门狗监测每 20 ms 帧推理耗时：连续多帧超时先进入一级退化，跳过最重的 `df_dec` 退回仅 ERB 粗降噪与 `lsnr`（算力约减半）；若仍持续超时或模型初始化失败，进入二级退化回退透传（保留 80 Hz 高通与能量迟滞 VAD）并经静态日志宏记录告警，保持语音会话不断；重开降噪、切编解码或从 ERB 粗降噪恢复完整 DF3 时重建 `df_dec` 循环状态并配合交叉淡化平滑切入。
- **极简设置面保持不变**：沿用「设置 > 语音 > 麦克风」现有的降噪开关、麦克风增益滑块与测试麦克风布局，本期不新增自由麦触发门限控件，待实测同屋高音量背景人声场景后再评估是否独立增补。

## Alternatives considered

- **保留 `nnnoiseless` 作为双档轻量回退引擎**：可为弱机或竞技低延迟保留 10 ms 档位，但会在设置页引入档位概念与两套独立噪声门/VAD 参数维护成本；改为四端统一 DF3 配合 `lsnr` 静默跳步与两级看门狗退化，能保持单开关极简心智并在弱机上平滑兜底。
- **选用 GTCRN（16 kHz 核心）或自研移植 RNNoise v0.2**：包体更小且延迟更低，但 GTCRN 需高低频拆分且极限机械键盘抑制弱于 48 kHz 原生复数深滤波的 DF3，RNNoise v0.2 仍属 22 频带实数掩码架构且缺乏 Rust 现成实现。
- **引入 C++ ONNX Runtime（`ort`）或操作系统原生语音隔离（`VoiceProcessingIO` / APO / Android 硬件 DSP）**：C++ 运行时会破坏纯 Rust 跨平台工具链洁净度并增加四端动态库分发负担；OS 原生语音处理在 Linux 与通用 USB 麦上不一致，且会破坏既有的媒体音质与屏幕共享音频隔离边界。
- **通过 Cargo Git 依赖直接拉取上游 `deep_filter` crate**：会引入仓库唯一的 Git 依赖并拖入旧版 `tract` 与多通道/WAV 无关模块，不利于 Rust 2024、零 `unwrap` 门禁以及精细的两级超时跳步控制。
- **把权重放入 Flutter `assets/` 或构建期联网拉取**：Flutter assets 需要跨 FFI 传路径、在 Android 上额外拷贝落盘并影响桌面无头托盘与纯 Rust 单测自洽；构建期拉取则会破坏离线构建体验。
- **停顿软噪声门硬切零或引入常开 AGC**：硬切零在语尾与呼吸间隙会产生明显吞字与死寂抽吸感；常开 AGC 会在静默期抬升增益，把同屋室友或电视背景人声放大成主声。

## Consequences

- `core/df3-weights` 一次性引入约 7.6 MiB 压缩静态权重，Rust 动态库产物因权重与 `tract-onnx`/`tract-pulse` 纯 Rust 推理栈合计增加约 12–16 MiB，语音频道增加约 40 ms 算法延迟；`cargo test -p audio --no-default-features` 保持零推理依赖编译。
- 音频设置 Schema、FFI 协议与 Flutter 设置界面零破坏性改动；「麦克风增益」滑块拖动与「测试麦克风」本地回环直接反映六槽链路真实上行效果。
- 前置增益与 DF3 顺序调换后，[麦克风增益流水线与隐式设备记忆](2026-12-13-microphone-gain-and-device-memory.md) 中增益相对降噪位置的事实已同步更新并互链。

## Testing

- `core/df3-weights` 单元测试校验内嵌归档体积与 Gzip 魔数。
- `core/audio` 单元测试覆盖：80 Hz 高通滤波直流与低频衰减及通带保真、停顿软噪声门平滑起音/200 ms 保持/释放至约 `-26 dB` 与 `lsnr = None` 透传、联合 VAD 的 `lsnr` 与能量迟滞双门限及 `lsnr = None` 退化、DF3 STFT/ISTFT 重建与 ERB 滤波器组及特征归一化对齐、DF3 真实权重加载与稳态宽带噪/瞬态敲击抑制、低电平动圈麦（约 `-45 dBFS`）通过 DF3 与后置 `+20 dB` 增益不吃字且不放大停顿底噪、异步加载/卸载与快速连点竞态、过渡短交叉淡化无跳变、两级过载退化与 `df_dec` 状态重置、`codec 5` 自动旁路以及「测试麦克风」回环复用六槽链路。

## Related

- [音频架构](../../../../docs/audio.md)
- [连接边界](../../../../docs/connection-boundary.md)
- [第三方代码](../../../../docs/THIRD-PARTY.md)
- [麦克风增益流水线与隐式设备记忆](2026-12-13-microphone-gain-and-device-memory.md)
- [双工音频引擎](2026-10-18-full-duplex-audio.md)
- [发送侧电平](2026-11-21-transmit-level-meter.md)

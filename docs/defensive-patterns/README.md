# 防御性模式

机械规则由 `clippy.toml`、`tool/check_language.dart` 与 `tool/check_repo_rules.dart` 自动校验；本目录只保留自动化无法判定的编码与审查准则。

<a id="changing-read-map"></a>
## 你在改什么 | 动手前必读

| 你在改什么（Changing） | 动手前必读（Read） | 核心人工核查点 |
|---|---|---|
| Flutter 界面、弹窗、文案、无障碍 | [ui.md](ui.md)、[../ui-design.md](../ui-design.md)、[lib/AGENTS.md](../../lib/AGENTS.md) | 遵循上游原语与单向主题链路；合成安全过渡与玻璃表面；视口适配浮层与单层扁平列表；交互态几何统一与单一热区；同心圆角与非破坏性位图裁切；文案极简、无实现细节外溢；单层语义节点与标签完整；文案入 `assets/arb/`。 |
| Dart 测试、本地化校验 | [../testing.md](../testing.md) | 禁纯文案复读测试；Widget 定位优先用稳定 `Key`，文案绑定断言引用生成 `l10n`；动态插值只断言参数；ARB 测试只测结构。 |
| Flutter 性能、列表、动画、休眠 | [ui-performance.md](ui-performance.md)、[../ui-design.md](../ui-design.md) | 长列表用 `PrismListView`/`SliverPrismList`；窄 `.select` + `MemoBuilder`/`WidthBuilder`；高频绘制隔 `RepaintBoundary` + `CustomPaint(repaint:)`；后台同步休眠；缩略图限 `cacheWidth`。 |
| 会话生命周期、Actor、并发 | [../architecture.md](../architecture.md)、[../backend.md](../backend.md)、[core/AGENTS.md](../../core/AGENTS.md) | `Client` 协议调用仅经 `core/session` Actor 串行执行；断线/切频道清理收口至子状态 `reset_*`。 |
| 连接边界、地址校验、文件/图片传输 | [../connection-boundary.md](../connection-boundary.md)、[core/AGENTS.md](../../core/AGENTS.md) | 不接 myTeamSpeak 账号与鉴权附件；守住图片 SSRF 防护与传输主机校验；放宽边界先写 [决策记录](../../.agents/notes/AGENTS.md) 并补回归测试。 |
| 音频采集、编解码、播放 | [../audio.md](../audio.md)、[core/AGENTS.md](../../core/AGENTS.md) | 音频帧不过 FFI；cpal 实时回调零分配、零锁、零 IO、零动态格式化。 |
| 错误处理、警告与时序 | [general.md](general.md) | 跨层用 `thiserror`/`#[from]`，不吞错；消除警告根因而非压制；时序不承载正确性。 |
| 缺陷诊断与代码审查 | [review.md](review.md) | 先读源码与实测，不臆测、不客套、结论附最小验证证据。 |
| 新增命令、传输、原生桥接或前后端日志 | [logging.md](logging.md) | 后端命令成功记 INFO、返回 Err 前记 WARN；前端 target 限 `app`/`preferences`/`hotkey`/`stream` 且显式传入；敏感信息红线；UI 仅映射稳定 notice code。 |

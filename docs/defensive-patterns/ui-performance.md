# Flutter 界面性能与帧预算

禁用 `Priority.idle` 由 `tool/check_repo_rules.dart` 校验，`LiquidGlassMode.none` 默认值由 `test/core/preferences_test.dart` 锁定，剖析流程见 [fls-ui-performance](../../.agents/skills/fls-ui-performance/SKILL.md)。

## 帧预算基线

60 Hz 单帧 `16 ms`、120 Hz `8 ms`（Android UI isolate 跑在平台主线程）。单条数据更新引起的重建数、重绘边界数与查询计算开销不得随数据总规模增长。

## 列表按需构建

随用户数据增长的滚动容器（频道树、成员、聊天、服务器、文件）统一经 [lib/widgets/prism.dart](../../lib/widgets/prism.dart) 使用 `PrismListView` 或 `SliverPrismList`，提供 `itemExtent` 或 `estimatedItemExtent` 并用 `gap` 声明间距；禁止用 `ListView(children:)`、`Column` 铺展或原生 `ListView.builder`/`SliverList` 承接长列表。行数有界短页可直接构建。

## 重建隔离与低光栅成本

- 禁止在页面壳层或列表宿主直接 `ref.watch(sessionViewProvider)` / `ref.watch(preferencesProvider)`；用 `.select(...)` 将高频字段拆入叶级消费组件，列表行用 `MemoBuilder` 缓存，仅依赖宽度时用 `WidthBuilder` 替代 `LayoutBuilder`。历史消息静态挂载，入场动效仅作用于新消息并受 `MediaQuery.disableAnimationsOf` 门控。
- 高频电平（50 Hz）与连续动画使用 `RepaintBoundary` + `CustomPaint(repaint:)` 隔离，不在 `AnimatedBuilder` 内触发父级 `setState`；`WidthBuilder` 外围隔离 `RepaintBoundary`。
- 列表缩略图通过 `RemoteImage` 传 `cacheWidth`/`cacheHeight` 约束解码尺寸，大图查看保留原分辨率；避免为每张卡片重复包裹 `Opacity` 或离屏 `BackdropFilter`/`ImageFilter.blur`。

## 后台与不可见状态休眠

- 高频流、周期定时器与动画必须经 `appPowerModeProvider` 与 `TickerMode.valuesOf(context).enabled` 同步门控（用 `ref.listenManual` 立即取消，不靠 `setState` 等不会触发的后台 `build()`）；桌面端失焦（`AppLifecycleState.inactive`）保持活跃。

## 线性计算与回归测试

- `build()` 与列表回调中的树扁平化、分组与过滤保持线性复杂度并按不可变引用记忆化；阻塞 I/O 或重计算下沉 `Isolate.run` 或 Rust `core/`。
- 回归测试断言确定性计数（重建数、祖先 `RenderRepaintBoundary` 重绘数、按需挂载数、流挂起状态，见 `test/features/workspace/workspace_performance_test.dart`），禁止在 JIT `flutter test` 中断言毫秒耗时。

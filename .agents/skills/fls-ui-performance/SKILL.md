---
name: fls-ui-performance
description: 诊断、剖析与优化 Flutter 界面掉帧、过量重建、整屏重绘、长列表卡顿、图片解码占内存或后台空转时使用。
---

# FlSpeak UI 性能诊断与优化

坚持零第三方性能包，优先用 Flutter 内置探针定根因，并将确定性计数固化为回归测试。

## Sources of truth

- [docs/defensive-patterns/ui-performance.md](../../../docs/defensive-patterns/ui-performance.md)
- [test/features/workspace/workspace_performance_test.dart](../../../test/features/workspace/workspace_performance_test.dart)

## 工作流步骤

1. **界定场景与足量夹具**：锁定单一高负载场景（50 Hz 电平、1 Hz 遥测、长频道树、百条消息或切后台），用接近上限的数据规模压测。
2. **先数后计时**：用内置探针定位根因——`debugOnRebuildDirtyWidget` 统计重建、`debugProfilePaintsEnabled` + `debugOnProfilePaint` / `RenderRepaintBoundary.debugSymmetricPaintCount` 统计重绘、`debugPrintMarkNeedsLayoutStacks` / `debugPrintMarkNeedsPaintStacks` 溯源脏标。临时探针脚本测完即删，不遗留仓库。
3. **按因施治**：按 [docs/defensive-patterns/ui-performance.md](../../../docs/defensive-patterns/ui-performance.md) 收窄 `.select`、切至 `PrismListView` / `MemoBuilder` / `WidthBuilder`、隔离 `RepaintBoundary` + `CustomPaint(repaint:)`、接入休眠门控或限制缩略图 `cacheWidth`。
4. **固化计数回归与真机复核**：把重建上限、祖先重绘为 0、按需挂载数或流释放写入单测（禁用易脆 JIT 毫秒阈值）；涉及光栅掉帧时在 `--profile`/`--release` 真机复核。

## 验证命令

```sh
flutter test test/features/workspace/workspace_performance_test.dart test/features/workspace/widgets/voice_activity_ribbon_test.dart test/features/workspace/widgets/network_status_test.dart test/widgets/expressive_frame_test.dart test/widgets/remote_image_test.dart
flutter build apk --profile
```

## 报告要求

报告测量场景与夹具规模、前后计数对比（标注 JIT 探针或真机 profile）、根因与采用规则、未改动项理由，以及回归测试与静态检查结果。

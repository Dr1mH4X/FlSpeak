---
name: fls-client-ui-ux
description: 设计、修改或审查 Flutter 界面与交互时使用：核对文案精简、无障碍语义、Prism 复用及暗色模式。
---

# FlSpeak UI/UX 开发与审查

## Sources of truth

- [docs/defensive-patterns/README.md](../../../docs/defensive-patterns/README.md)
- [docs/defensive-patterns/ui.md](../../../docs/defensive-patterns/ui.md)
- [docs/ui-design.md](../../../docs/ui-design.md)
- [lib/AGENTS.md](../../../lib/AGENTS.md)

## 工作流步骤

1. 确定改动涉及的页面、组件、主题与 `arb/` 词条。
2. 对照 [docs/defensive-patterns/ui.md](../../../docs/defensive-patterns/ui.md) 核对自动化无法判定的项：文案极简无冗余说明、无底层细节外溢、优先经 `lib/widgets/prism.dart` 复用 `prism_ui` 公开原语（如 `AnchoredPopupRoute`、`LiquidGlass`、`Surface`、`PressSurface`、`Slider`、`TonalChip`，缺口在 `lib/widgets/prism.dart` 补导出）并 `hide` 冲突的 `material_ui` 控件；触碰的旧自绘组件在不破坏既有交互语义与测试范围的前提下迁移到 `prism_ui`；同时核对无障碍 `semanticLabel` 与暗色模式对比度。
3. 改动 `arb/` 后运行 `flutter gen-l10n`。
4. 运行验证命令与受影响组件测试。

## 验证命令

```sh
flutter gen-l10n
dart format lib test
flutter analyze --no-fatal-infos
dart tool/check_repo_rules.dart
flutter test test/features/...
```

## 报告要求

列出受影响组件路径、ARB 变更、主观 UX/无障碍/Prism 复用核对结果，以及分析、规则门禁与单测结果。

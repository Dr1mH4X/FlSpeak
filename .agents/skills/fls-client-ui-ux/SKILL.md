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

1. 确定改动涉及的页面、组件、主题与 `assets/arb/` 词条。
2. 对照 [docs/defensive-patterns/ui.md](../../../docs/defensive-patterns/ui.md) 与 [docs/ui-design.md](../../../docs/ui-design.md) 核对自动化无法判定的项：文案精简无冗余说明（禁止用 `·` 拼接信息段、禁止与勾选状态重复的文字、异常说明走 `NoticeCenter`、不向终端用户暴露「密钥」等底层实现词）；输入框常态无描边靠填充面阶区分、表单下拉框经 `FormSelectField` 共享 `InputDecorationTheme` 并配独立上置标题；`PopupAnchor` 延迟回调具备 `mounted` 守卫；上游原语复用与单向主题链路；分组列表间距单一来源（`SectionColumn` + `ListHeader` 不叠加外层 `bottom` 或额外 `SizedBox`/垂直内边距）；合成安全的过渡动效与玻璃表面；视口适配的浮层与单层信息层级；交互态几何统一与单一热区；同心圆角与非破坏性媒体裁切；无障碍语义与暗色/纯黑模式对比度。
3. 改动 `assets/arb/` 后运行 `flutter gen-l10n`。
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

列出受影响组件路径、ARB 变更、主观 UX/视觉与交互准则/无障碍/Prism 复用核对结果，以及分析、规则门禁与单测结果。

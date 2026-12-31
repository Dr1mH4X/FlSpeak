# 测试约定

常规测试入口见根 [justfile](../justfile)（`just test`、`just rust-test`、`just rust-test-proto`、`just check`），输出语言由 `tool/check_language.dart` 校验，测试禁写 `l10n` 字符串字面量等值断言由 `tool/check_repo_rules.dart` 校验，ARB 结构一致性由 `tool/check_repo_rules.dart` 与 `test/localization_test.dart` 校验。

## 单测摆放与夹具规范

- **Rust**：单测放在同文件 `#[cfg(test)] mod tests { use super::*; }` 中紧贴实现，测试名用英文 `snake_case`，断言用 `assert!`/`assert_eq!`，不依赖网络或真实服务器。
- **Dart**：单测集中在根 `test/` 下镜像 `lib/` 目录并命名为 `<被测文件>_test.dart`。验证中文 locale 的 widget test 须显式指定 `Locale('zh')`，中文数据只作 UI 夹具，不进入测试描述或失败消息。
- **按改动面选最小测试集**：改动单 crate 时只跑所属 crate 及直接依赖，不反射式跑全量。

## 本地化测试与断言

- **禁纯文案复读测试**：只校验某个 `l10n` key 是否等于特定硬编码字符串、不涉及业务逻辑或状态的测试直接删除（直接对 `AppLocalizations` 成员做字符串字面量等值断言由 `tool/check_repo_rules.dart` 的 `test-no-l10n-literal-assertion` 规则拦截）。
- **解耦 Widget 测试定位与断言**：定位组件优先用稳定 `Key`（`find.byKey(...)`），必要时在对应 Widget 补上稳定 `Key`；确实需要验证文案渲染或绑定关系时，使用生成的本地化对象引用（如 `l10n.xxx`），不在断言中硬编码自然语言字符串。
- **收敛动态插值与复数测试**：涉及变量注入或复数的文案，只断言动态参数（如数值、昵称）出现在输出中，不锁死周围的自然语言措辞或整句模板。
- **ARB 校验只测结构**：静态一致性校验只覆盖结构性问题（各语言 key 对齐、值类型、占位符集合与 `@key.placeholders` 元数据一致、ICU 语法合法且 `plural`/`select`/`selectordinal` 包含 `other` 分支），不校验具体翻译内容；当前由 `tool/check_repo_rules.dart` 校验 key 对齐、孤立元数据与 [GLOSSARY.md](GLOSSARY.md) 禁用术语，由 `test/localization_test.dart` 校验全部 `assets/arb/*.arb` 的值类型、占位符集合与 ICU 语法。

## 手动真实环境测试与探测（不走 CI）

以下入口默认忽略或仅在手动调用时连网，按职责分层摆放：

- **协议层服务器探测**（`core/proto/examples/server_probe.rs`，无音频与 FFI 编译开销）：`just probe ts.example.com [--json] [--raw] [--channels] [--clients]`；复用 `core/proto` 与 `core/server` 建连配置，对比 `initserver` 被动缓存与 `serverinfo` / `servergetvariables` 主动查询结果（密码与权限密钥经 `FLSPEAK_PROBE_*` 环境变量传入）。
- **会话层真实连接集成测试**（`core/session/tests/live_connect.rs`，关闭音频不触发麦克风权限）：`just live-test ts.example.com [昵称]`；额外设置 `FLSPEAK_TEST_ICON_DIR` 可验证并导出频道图标（需目标服务器含自定义图标）。

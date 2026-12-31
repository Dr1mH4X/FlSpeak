# AGENTS.md — Android 平台工程

签名密钥禁提交与最小权限声明由 `tool/check_repo_rules.dart` 校验。

- 麦克风权限仅在用户触发语音输入时动态申请，不在启动时预索取。
- NDK 与预编译产物经 `tool/setup.dart` 准备，不随意升级 Gradle Wrapper 版本。

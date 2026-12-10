# 跨平台日志分层与职责边界

`SessionController` 禁写日志、后端 `lossy(true)` 与 `backend` 前缀由 `tool/check_repo_rules.dart` 校验，输出英文由 `tool/check_language.dart` 校验。

## 单一事实来源

会话状态机、协议执行、频道切换与底层网络错误的日志归 Rust `core/session` 独占（`backend.YYYY-MM-DD.log`）；前端不得越权重复记录后端领域状态。

## 前端日志允许范围

前端日志（`frontend.YYYY-MM-DD.log`）仅记录表现层与宿主侧故障：应用启动与版本（`target: 'app'`）、本地偏好读写/迁移降级（`preferences`）、原生集成与全局快捷键异常（`target: 'hotkey'`）、前端独占的 WebRTC 推流与 SDP/ICE 协商（`target: 'stream'`）。

## 诊断与 UI 文案边界

详细诊断只写后端日志，UI 绝不直接展示 Rust 内部错误或 `message` 原文；跨 FFI 提示统一传递稳定 notice code（`voice.*`、`session.*`），由 Dart 在 `arb/` 映射本地化文案。昵称、频道名、服务器消息与上游原文保持原语言。

# 跨平台日志分层与职责边界

`SessionController` 禁写日志、后端 `lossy(true)` 与 `backend` 前缀、`core/audio` 仅用静态字面量宏由 `tool/check_repo_rules.dart` 校验，输出英文由 `tool/check_language.dart` 校验；以下为自动化无法判定的双向契约：必须记什么，以及绝不能记什么。

## 单一事实来源

会话状态机、协议执行、频道切换与底层网络错误的日志归 Rust `core/session` 独占（`backend.YYYY-MM-DD.log`）；前端不得越权重复记录后端领域状态。`SessionController` 被机械禁止写日志，因此后端命令失败的唯一落盘点就是 `core/session`，漏记即意味着前后端两侧都没有证据。

## 后端必记契约

- **命令出口**：每个 `SessionCommand` 处理器在状态成功变更后记 `INFO`；向 FFI 返回 `Err(SessionError)`（或经 oneshot 回送失败）之前必记一条 `WARN`，携带操作名、关联 id 与稳定错误码。
- **状态跃迁里程碑**：开始连接、握手完成、主动或被动断开、重连计划与熔断、频道切换、身份升级、传输起止、屏幕共享起停与观看起止、设备切换等主链路动作记 `INFO`（Release 默认等级为 Info，`DEBUG` 不可作为里程碑载体）。
- **降级与吞错**：把失败降级为默认值、回退路径或忽略结果（`let _ =`、`Err(_) =>`）前，预期内的降级（如权限不足 `2568`）记 `DEBUG`，其余协议或 IO 异常记 `WARN`。
- **高频路径**：音量电平、网络采样轮询、自适应 FEC 等周期性逻辑只在开启、熔断或档位变化时记一次，禁止逐周期刷屏。
- **字段**：用结构化字段（`transfer_id`、`channel_id`、`client_id`、`code`、`error`），不把整段错误链拼进消息文本。

## 后端日志宏约定

`core/session` 与 `plugins/flspeak_ffi` 的诊断统一用 `tracing::{debug,info,warn,error}!`，`core/session` 固定 `target: "session"`，FFI 常驻与无头生命周期固定 `target: "headless"`。`SessionEvent::Log` 仅用于确需跨 FFI 推送到前端调试控制台的事件，不再作为落盘手段新增调用点。`core/audio` 保持非实时线程内静态字面量 `crate::log_*!`，严禁进入 cpal 实时回调。

## 前端日志允许范围

前端日志（`frontend.YYYY-MM-DD.log`）仅记录表现层与宿主侧故障，`target` 严格限于四类，且必须显式传入：

- `app`：应用启动与版本、无头引擎挂载与卸载、显式退出，以及原生宿主桥接异常与降级（窗口、目录打开、文件拖拽、文件导出对话框、剪贴板读图、图片选择）。
- `preferences`：本地偏好读写、损坏回退、字段裁剪与旧字段迁移降级。
- `hotkey`：全局快捷键原生通道异常与未知回调。
- `stream`：WebRTC 推流、观看拉流、SDP/ICE 协商，以及屏幕共享的原生音视频采集通道。

前端不得在 `lib/core/providers.dart` 写日志，也不重复记录后端已落盘的业务状态；原生通道抛出的 `PlatformException` 不得静默吞掉，至少记 `WARN` 并附 `error` 与操作名。

## 敏感信息红线

任何等级的日志都不得输出：服务器与频道密码、权限密钥（Privilege Key）、图床 Bearer Token、S3 预签名 URL 与任何含查询串的完整 URL、身份私钥与主密钥、完整 WebRTC SDP（只记 `sdp.length`）、聊天与戳一戳正文、踢人理由原文、频道文件密码。外链只记主机名与失败原因。

## 诊断与 UI 文案边界

详细诊断只写后端日志，UI 绝不直接展示 Rust 内部错误或 `message` 原文；跨 FFI 提示统一传递稳定 notice code（`voice.*`、`session.*`），由 Dart 在 `assets/arb/` 映射本地化文案。昵称、频道名、服务器消息与上游原文保持原语言。

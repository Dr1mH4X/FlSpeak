# Agent Note: 多身份管理与 TS3 .ini 身份导入

Status: implemented

## Problem

单份本机身份架构仅在 `<data_dir>/identity.json` 保存一套密钥、在 `UiSettings.nickname` 维护一份昵称、在 `<data_dir>/identity-avatar.bin` 维护单槽离线自头像，且无法导入 TeamSpeak 3 官方客户端导出的 `.ini` 身份文件。拥有多台服务器独立身份或从 TS3 迁移的用户无法在不覆盖本地密钥的情况下复用既有服务器权限组，也无法按服务器分别指定身份。若将身份私钥并入 `SecretStore`，凭据库锁定重置时会连带归档清空不可再生的服务器权限密钥。

## Decision

- **独立身份目录与单槽隔离**：在 `<data_dir>/identities/` 下存储元数据索引 `index.json`（含 `schemaVersion`、`activeIdentityId` 与各身份的 `id`、`nickname`、`createdAt`）及每份身份独立的 `<id>.key`（内容为 `base64(d):offset`，经 `AtomicWriteOptions::SENSITIVE` 以 `fsync` + Unix `0600` 原子写入并读回校验）。派生属性（TS3 SHA-1 UID、TS6 SHA-256 UID 与安全等级）始终由 `<id>.key` 实时推导而不重复写入 `index.json`，避免密钥升级后元数据漂移。所有写盘与读回校验均在 Rust `core/session` 串行执行，Dart 侧不持有私钥；写入 `index.json` 失败时回滚删除新建 `<id>.key` 并对非 `NotFound` 错误记 `WARN`；单份 `<id>.key` 损坏时保留原文件与索引记录并仅隔离该槽位，其余健康身份正常使用（延续[保存失败时保留持久化数据](../bug-fix/2026-10-29-preserve-persistent-data.md)的保留语义）。
- **幂等且崩溃安全的旧数据迁移**：当 `<data_dir>/identities/index.json` 尚不存在且旧版 `<data_dir>/identity.json` 存在时，严格校验旧文件有效后迁移为 `id = "default"` 的初始[激活身份](../../../../docs/GLOSSARY.md)（初始昵称取 `UiSettings.nickname`，旧自头像 `<data_dir>/identity-avatar.bin` 迁移至 `<data_dir>/identity-avatars/default.bin`）。仅在 `identities/default.key` 与 `identities/index.json` 均原子写盘并读回核验公钥与 offset 一致后才删除旧 `identity.json`；任一阶段崩溃中断后，下次启动可幂等续跑。旧 `identity.json` 或 `identities/index.json` 损坏时绝不覆盖或重新生成，Actor 仍启动并置身份库锁定态（返回 `IdentityStoreLocked` 阻断写入、推送稳定通知码并保留原文件供手工恢复）。全新安装生成默认安全等级 8 的首份身份。
- **独立昵称、空值回退与原子激活**：每份身份拥有独立[昵称](../../../../docs/GLOSSARY.md)（非空按 Unicode 标量字符数校验 `3..=30`，`create_identity` 与 `rename_identity` 对空串或全空白统一回退占位昵称 `FlSpeakUser`）。`create_identity(nickname, set_active: bool)` 与 `import_ts3_identity(path, nickname: Option<String>, set_active: bool)` 在单次 `index.json` 写盘中原子完成新增与可选激活，并在 `set_active == true` 时同步镜像 `UiSettings.nickname`；修改激活身份昵称或切换激活身份同样镜像至 `UiSettings.nickname` 保持偏好快照兼容。前端 `activeIdentityProvider` 以 `SessionView` 的权威身份列表为准，仅在列表为空时回退偏好设置。
- **两步式只读预览与不覆盖 TS3 `.ini` 导入**：在 `core/session` 内以零新增 crate 复用 `base64`、`sha1`、`zeroize` 与 `tsclient-rs` 解析 TS3 `[Identity]` 段（兼容 CRLF/LF、UTF-8 BOM、键值有无引号与缺失可选字段，强制单文件上限 64 KiB、仅接受常规文件，按文件长度预分配 `Zeroizing<Vec<u8>>` 避免堆扩容遗留未清零缓冲，且所有错误与日志绝不输出文件内容片段）。反混淆严格按标准 Base64 解码 → 依 C `strlen` 语义截断至 `buf[20..]` 首个 `0x00` 计算 SHA-1 并 XOR 回 `buf[0..20]` → 前 `min(100, len)` 字节 XOR 固定 128 字节静态表 → 去尾零并 Base64 解码 LibTomCrypt 私有 DER → 构造 `Identity` 并核验派生公钥与 DER 中 `(x, y)` 逐字节一致。FFI 仅接收本地文件路径 `path: String`：`preview_ts3_identity_import` 只返回非敏感公开摘要（SHA-1 UID、SHA-256 UID、安全等级、`suggestedNickname` 与 `duplicateIdentityId`）；`import_ts3_identity(path, nickname, set_active)` 明确区分 `Some(raw)`（空串尊重显式清空并回退 `FlSpeakUser`）与 `None`（回退有效 `suggested_nickname`，否则 `FlSpeakUser`），在 Rust 侧二次校验落盘，确保私钥绝不进入 Dart 业务状态；若公钥与本地已有身份重复则显式返回 `IdentityAlreadyExists` 拒绝覆盖。Android 端 `file_selector` 会将 SAF 文档复制到应用缓存目录并返回路径，导入完成、取消或弹窗关闭时仅在 Android 平台且确认位于应用临时目录内后主动删除该临时副本，避免私钥滞留缓存；且 `XTypeGroup` 在 Android 不限定 `mimeTypes` 以免 `.ini` 被系统选择器灰置。
- **服务器档案绑定、删除四重门禁与会话身份钉死**：`ServerProfile` 带有可选字段 `identity_id: Option<String>`（`None` 跟随激活身份）；建连优先使用档案绑定身份，绑定缺失时告警回退激活身份。删除身份按顺序执行四重门禁：锁定或缺失（`IdentityStoreLocked` / `IdentityNotFound`）→ 唯一身份（`IdentityIsLast`）→ 安全等级提升中（`IdentityUpgrading`，先于使用中检查以避免 `upgrade_retry_target` 误判为 `IdentityInUse`）→ 活跃/连接中/重连中会话使用（`IdentityInUse`）。通过门禁后先提交身份删除（写 `identities/index.json` 并删除 `<id>.key`），成功后再解除关联服务器档案的 `identity_id` 绑定（`secret_mutated = false`，凭据库锁定时仍放行；若保存档案失败仅记 `WARN`，不阻塞已提交的身份删除），随后入队清理自头像快照并广播 `Servers`（有变动时）与 `Identities`、镜像同步 `UiSettings.nickname`。`ConnectTarget`、`ReconnectState`、活跃连接态与 `SessionHydrationSnapshot` 记录 `connected_identity_id` 与 `identity_upgrade_identity_id`，保证自动重连与安全等级提升后重试始终钉死建连发起时的身份，不随途中切换激活身份或修改档案绑定而变更。安全等级提升线程只负责 PoW 计算并将结果回交 Actor，由 Actor 校验代次与身份存在性后串行原子写盘至目标 `<id>.key`，杜绝后台线程与删改操作的写竞争；切换激活身份不影响既有在线会话；修改在线会话所用身份的昵称时先发 `clientupdate`（空串先归一化为 `FlSpeakUser`），失败不落盘。
- **按身份隔离的离线自头像与备份安全**：离线[自头像](../../../../docs/GLOSSARY.md)快照存放于 `<data_dir>/identity-avatars/<id>.bin`（见[自头像离线快照](../feature/2026-11-22-identity-avatar-snapshot.md)），经 `AvatarDiskQueue` 单一 FIFO 阻塞线程串行读写，读写与清空严格绑定 `connected_identity_id`，删除身份时同步入队清理对应槽位，`clear_media_cache` 绝不触碰 `identities/` 与 `identity-avatars/`。Android `backup_rules.xml` 与 `data_extraction_rules.xml` 排除 `identities/` 与 `identity.json`；日志导出持续仅打包匹配命名规则的常规日志文件并排除 `identities/`。
- **功能边界**：聚焦多身份管理与 TS3 `.ini` 导入，不实现 `.ini` 导出与整库备份迁移；底层 `.ini` 编码逻辑仅限于 Rust 测试模块用于往返验证。

## Alternatives considered

- **把身份私钥并入 `SecretStore`（`secrets.enc` / `secrets.json`）**：可以复用意图一致的加密容器，但 `SecretStore` 在系统钥匙串变更或损坏时提供显式「重置凭据库」恢复入口，重置会归档清空全部密文；服务器密码可重新输入，而身份私钥承载不可再生的服务器权限组，混存会放大误清风险，且单文件密文无法提供单身份槽位故障隔离。因此身份密钥独立存放在 `<data_dir>/identities/<id>.key`。
- **FFI 导入接口直接接收 `bytes: Vec<u8>`**：看似能屏蔽 Android SAF 路径差异，但在桌面端会把完整 `.ini` 私钥文件提前读入 Dart GC 堆并跨越 FFI 缓冲复制，扩大敏感内存暴露面。仓库锁定的 `file_selector_android` 已将 SAF 文档复制为应用缓存内的真实路径并返回在 `XFile.path`，统一传递 `path: String` 可让桌面端零敏感字节经过 Dart，并在 Android 端通过作用域受限的即用即删保障缓存不滞留副本。
- **前端分两次 FFI 调用完成新建/导入并设为激活**：实现上少一个布尔参数，但两次独立写盘之间存在竞态与半完成态，若第二步失败会留下非预期的激活状态。由 `create_identity` 与 `import_ts3_identity` 直接接收 `set_active: bool` 在单次 `index.json` 写盘中原子提交可消除该中间态。
- **导入重复公钥时自动覆盖或合并已有身份**：虽然省去冲突提示，但会把用户在原身份上的自定义昵称或更高安全等级 offset 静默覆盖，存在不可逆回退风险。显式返回 `IdentityAlreadyExists` 既防止重复槽位又守住既有数据。
- **在 `identities/index.json` 中缓存 `sha1Uid`、`sha256Uid` 与 `securityLevel`**：可避免启动时读取 `.key` 派生公开字段，但安全等级升级或手工修复 `.key` 后容易与索引脱节。本地身份数量有限，启动时从 `<id>.key` 直接派生开销仅亚毫秒级，能够保证单一事实来源。
- **同步提供 TS3 `.ini` 导出与整套配置备份**：导出私钥需要引入 Android SAF 写文件、明文风险确认与外部目录清理等额外攻击面与交互成本，超出当前核心诉求；按最小边界原则暂不接入，保留独立扩展空间。

## Consequences

- 用户可维护多份独立身份、为特定服务器绑定专用身份，并无损导入 TS3 `.ini` 身份文件，同时保留从单身份旧版升级的无缝迁移与按身份隔离的离线自头像展示。
- 切换激活身份、并发连接与身份安全等级升级之间通过 Actor 串行所有权（见[会话 Actor 边界](2026-10-08-session-actor.md)）和连接身份钉死消除跨身份串线与写竞争；离线自头像按身份分槽的细节同步维护在[自头像离线快照](../feature/2026-11-22-identity-avatar-snapshot.md)与[后端核心链路与生命周期](../../../../docs/backend.md)。
- 残余风险一：Android 上 `file_selector_android` 在选择文件阶段仍会经由插件内部缓冲区读取字节并先写入应用 `cacheDir` 再回调 Dart，若进程在弹窗尚未关闭前被系统强杀，缓存目录内可能短时残留临时文件直至下次系统清缓存；通过在确认、取消与弹窗释放时立即删除并限制 `XFile` 引用生命周期将暴露窗口降至最短。
- 残余风险二：`<id>.key` 沿用明文 `0600` 文件存储（未叠加 OS 钥匙串加密），在多用户共用同一系统环境或已 root 设备上安全性取决于文件系统权限与磁盘加密，但换取了跨平台（含 macOS ad-hoc 与 Linux 无钥匙串环境）零锁死风险与可手工备份恢复能力。
- 残余风险三：TS3 官方未来若变更 `.ini` 混淆表或 DER 封装结构会导致解析失败，客户端通过严格公钥一致性校验显式报错拒绝导入，绝不落盘损坏密钥。

## Testing

- Rust `core/session` 单元测试覆盖 TS3 `.ini` 往返编解码、CRLF/LF/BOM/引号变体、超 64 KiB 拒收、DER 畸形与公钥不匹配拒收、错误文本无敏感泄漏、单份与多份身份 CRUD、原子 `set_active` 激活、显式空昵称回退 `FlSpeakUser`、重复公钥拒收、旧 `identity.json` 与 `identity-avatar.bin` 幂等迁移、损坏旧文件不覆盖、单槽 `.key` 损坏隔离与 `clear_media_cache` 保留 `identities/` 和 `identity-avatars/`。
- Rust `core/server` 与 Actor 集成测试覆盖服务器档案 `identity_id` 持久化、绑定缺失回退激活身份、重连钉死原身份、删除四重门禁顺序（含带 `upgrade_retry_target` 的真实升级态返回 `IdentityUpgrading`）与先提交身份删除再解绑服务器的写盘顺序、安全等级升级精准更新目标 `<id>.key` 且不改动 `default.key`、在线/离线修改昵称与空串回退、以及非默认 `connected_identity_id` 的自头像上传/拉取/删除槽位隔离。
- FFI 与 Flutter 单元测试/组件测试覆盖新增 `CoreError` / `CoreEvent` / `SessionHydrationView` 映射、多身份列表切换/新建/改名/删身份确认、TS3 `.ini` 预览与重复冲突拦截、服务器编辑页身份绑定选择、侧栏建连使用有效身份昵称、`log_export_test.dart` 排除 `identities/`，以及全量 `just check` 与 `just codegen-check`。

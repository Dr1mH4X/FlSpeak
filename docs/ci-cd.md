# CI 与发布

各 workflow 定义直接见 `.github/workflows/*.yml`，本地对应命令见根 `justfile`（`just ci`、`just codegen-check`）。`FLUTTER_VERSION`、`FRB_CODEGEN_VERSION`、`rust-toolchain.toml` 位置、全仓 App 版本与中英文 README 下载直链一致性由 `tool/check_repo_rules.dart` 校验，Markdown 正文单物理行格式由 `website/scripts/verify-md-wrap.mjs` 校验。

## 关键设计约束

- **纯文档跳过 CI**：`ci.yml` 通过 `paths-ignore` 跳过仅改 `**/*.md`、`LICENSE` 或 `website/**` 的触发；修改 `website/**` 的任意分支 PR 由 `deploy-website.yml` 校验（仅 `main`、发版后与手动触发才部署 Pages）。若未来在分支保护中把 CI 设为合并必需检查，必须同步调整该过滤规则，否则纯文档 PR 会永久缺少状态。
- **升级 Flutter 或 FRB**：升级 `FLUTTER_VERSION` 后须在同一提交重跑 `dart format`（补丁版本也会改变格式化结果）；升级 `flutter_rust_bridge` 须同步更新 `FRB_CODEGEN_VERSION` 与 `FRB_CODEGEN_SHA256`。
- **Android Gradle 镜像**：GitHub Actions 共享出口 IP 易触发 Maven Central 限流，且 Flutter included build 不继承工程仓库配置，因此 `ci.yml` 与 `release.yml` 均将 `.github/gradle/maven-central-mirror.init.gradle.kts` 注入 `$GRADLE_USER_HOME/init.d`，优先走 Google 镜像并保留官方源兜底。
- **版本号单一来源与发版前置门禁**：发版前经 `just bump <version>`（`tool/bump_version.dart`）同步 `pubspec.yaml`、`plugins/flspeak_ffi/pubspec.yaml`、`Cargo.toml`、`Cargo.lock`（继承工作区版本的本地 crate）、`pubspec.lock`（`flspeak_ffi` 路径依赖）与中英文 README 下载直链；CI 发版由 `release.yml` 的 `meta` 作业从 tag 推导版本号并在多平台编译前校验 `docs/release/<tag>.md` 存在及首行格式，再通过 `--version` 传入 `tool/setup.dart`。Android 未显式指定 `+N` 构建号时，由 `tool/setup.dart` 按语义化版本号推导跨版本严格单调递增且无跨 ABI 碰撞的 `versionCode`。

## Android 签名与 Secrets

`android/app/build.gradle.kts` 区分 debug 与 release 两套签名（支持本地 `android/key.properties` 或 CI 环境变量）。CI 调试构建缺少 `ANDROID_DEBUG_KEYSTORE_BASE64` 时回退 runner 默认调试密钥，避免阻塞外部 PR；正式发版开启 `REQUIRE_RELEASE_SIGNING=true`，缺失任一 release secret 直接失败，杜绝正式包静默降级为调试签名。

GitHub Secrets 键名：`ANDROID_{DEBUG,RELEASE}_KEYSTORE_BASE64`（单行 base64）、`ANDROID_{DEBUG,RELEASE}_KEYSTORE_PASSWORD`、`ANDROID_{DEBUG,RELEASE}_KEY_ALIAS`、`ANDROID_{DEBUG,RELEASE}_KEY_PASSWORD`。更换 release 密钥会导致旧包无法原地升级，必须在对应发版日志的 `## 升级注意` 注明卸载重装。

## `tool/setup.dart` 已知简化

`tool/setup.dart` 只为当前宿主机可构建的目标打包（跨平台打包由 `release.yml` 矩阵承担），当前刻意不包含：macOS 开发者签名与 Apple 公证、Linux deb/rpm/AppImage、Windows Authenticode 代码签名与 F-Droid 元数据。

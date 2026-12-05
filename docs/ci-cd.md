# CI 与发布

## 工作流划分

| 文件 | 触发 | 内容 |
| --- | --- | --- |
| `checks.yml` | `workflow_call` | 可复用的客户端快速检查作业：`rust`、`dart`、`bindings`（~40 秒内完成） |
| `tests.yml` | `workflow_call` | 可复用的单测作业：`rust-test`、`dart-test` |
| `ci.yml` | main push、PR、手动 | 调用 `checks.yml` 与 `tests.yml`，`desktop` 与 `android` 仅依赖 `checks.yml`，不等待耗时的 `tests.yml`；纯文档与 website 改动不触发 |
| `release.yml` | `v*` tag、手动输入版本号 | `meta`、`checks`、`tests`、5 平台 `build` 矩阵、`publish` |
| `deploy-website.yml` | main push/PR（`website/**`、自身）、release 成功、手动 | 独立完成官网的类型检查、构建与 GitHub Pages 自动部署 |

tag 推送只启动 `release.yml`，平台打包因此只发生一次；main 与 PR 仍由 `ci.yml` 覆盖桌面与 Android 的编译。`ci.yml` 用 `paths-ignore` 跳过只改 `**/*.md` 或 `LICENSE` 的推送与 PR：文档没有独立的 CI 检查，这类改动不跑 Rust、Flutter 与平台构建。若将来把检查设为合并必需，纯文档 PR 不会产生状态，需要同时调整这项配置。`release.yml` 的 `build` 通过 `needs: [meta, checks, tests]` 等待检查与测试，任一失败时打包矩阵不会启动，手动输入版本号的发版路径也走同一套检查。

## `checks.yml` 与 `tests.yml`

| 工作流 | 作业 | 内容 |
| --- | --- | --- |
| `checks.yml` | `rust` | `cargo fmt --check`、`clippy -D warnings` |
| `checks.yml` | `dart` | `dart format --output=none --set-exit-if-changed lib test setup.dart`、`flutter analyze` |
| `checks.yml` | `bindings` | 重跑 `flutter_rust_bridge_codegen generate` 并用 `git diff` 校验生成物，再分析插件 |
| `tests.yml` | `rust-test` | `cargo test`（`--all-features`，含音频） |
| `tests.yml` | `dart-test` | `flutter test`（针对 `test/` 目录） |

codegen 用官方 release 的 x86_64 linux 预编译附件（版本与 sha256 固定在 `checks.yml` 顶部）；升级 `flutter_rust_bridge` 时把 `plugins/flspeak_ffi/pubspec.yaml`、`FRB_CODEGEN_VERSION` 与 `FRB_CODEGEN_SHA256` 一起改。

环境细节约束：
- **`rust-toolchain.toml` 放在 `plugins/flspeak_ffi/rust/`**：native assets 钩子只在 crate 目录里找它，找不到就直接失败。因此 cargo 也从那个目录跑（`defaults.run.working-directory`），这样锁定的工具链与 10 个 target 才会生效。同目录的 `rustfmt.toml`（`style_edition = "2024"`）让 rustfmt 的导入排序与 frb 生成代码一致，否则「生成物最新」与「格式干净」两个闸门会互相改写同一个文件。

`FLUTTER_VERSION` 在 `checks.yml`、`tests.yml`、`ci.yml`、`release.yml` 各有一份，升级时四处一起改。Flutter 的补丁版本也可能改变 `dart format` 的输出，升级后要在同一个提交里重跑 `dart format lib test setup.dart`，否则格式闸门会拦下与本次升级无关的文件。

## `ci.yml`

调用 `checks.yml`，另有两个平台作业：

| 作业 | 内容 |
| --- | --- |
| `desktop` | linux / windows / macos 各跑一次 `flutter build <platform> --debug`，打包完整 bundle 并上传 artifact，包含 Rust 动态库与 Flutter 资源 |
| `android` | 装 NDK（链接进 SDK，避免构建时重复下载）后按 `pubspec.yaml` 基础版本、`github.run_number` 与来源（main/PR/dev + 短 SHA）注入 `--build-name`/`--build-number` 与编译期 `APP_DISPLAY_VERSION` 执行 `flutter build apk --debug`，并上传带版本号命名的 APK；Gradle 依赖与构建状态由 `gradle/actions/setup-gradle` 缓存 |

`android` 作业把 `.github/gradle/maven-central-mirror.init.gradle.kts` 拷进 `$GRADLE_USER_HOME/init.d`：GitHub Actions 共享出口 IP 容易触发 Maven Central（`repo.maven.apache.org`）的 HTTP 429/403 限流，且 Flutter 的 Gradle 插件工程以 included build 参与构建，不继承本工程 `pluginManagement` 的仓库，默认只走 Gradle Plugin Portal（对非托管的 Kotlin 等传递依赖会 303 重定向回 Maven Central）。该 init script 会把所有 build（含 included build）的 Maven Central 仓库原地改写为 Google 镜像（`https://maven-central.storage-download.googleapis.com/maven2/`），并在仓库列表末尾保留原始 Maven Central 兜底（应对镜像约 1 天的同步延迟），同时为未声明 `pluginManagement` 仓库的 included build 补上镜像优先的解析顺序。`release.yml` 的 android 条目同样这样做。

构建成功后，在 Actions 对应运行页的 Artifacts 区域下载。桌面产物名为 `flspeak-<platform>-<runner.arch>-debug`，Android 为 `flspeak-android-debug`，保留 14 天。Linux 包为 tar.gz，Windows 包为完整目录 zip，macOS 包保留 `.app` 目录结构；桌面包需要整体解压运行。Debug 产物用于测试，macOS 包未做分发签名与公证。

## `release.yml`

打 `v*` tag（或手动给版本号）后：

1. `meta` 从 tag 推导版本号；
2. `checks` 调用可复用工作流，覆盖 Rust、Dart、插件与 FFI 生成物；
3. `build` 等待 `meta` 与 `checks`，在 5 个构建作业条目上跑 `dart setup.dart <platform> <arch> --version <version>`，产物上传为 artifact：

   | 平台 | runner | 架构 |
   | --- | --- | --- |
   | android | ubuntu-latest | arm64-v8a / armeabi-v7a / x86_64（分包 APK） |
   | windows | windows-latest | amd64 |
   | linux | ubuntu-latest | amd64 |
   | macos | macos-15-intel | amd64 |
   | macos | macos-latest | arm64 |

4. `publish`（仅 tag 推送时运行）校验 `docs/release/<tag>.md` 的存在性与首行格式，汇总产物，生成 `SHA256SUMS.txt`，以该日志为正文公开发布 GitHub Release（若带 `-beta`、`-rc`、`-dev` 自动标记为预发布）。

版本号只在 `meta` 作业里从 tag 推导，并通过 `--version` 传给 `setup.dart`；产物名和 Flutter build name 使用这个值。

## Android 签名

`android/app/build.gradle.kts` 从 `android/key.properties` 或环境变量读取两套签名，debug 与 release 分开配置，四项齐全才启用：

| 用途 | key.properties 键 | 环境变量 |
| --- | --- | --- |
| debug | `debugStoreFile`、`debugStorePassword`、`debugKeyAlias`、`debugKeyPassword` | `ANDROID_DEBUG_KEYSTORE_PATH`、`ANDROID_DEBUG_KEYSTORE_PASSWORD`、`ANDROID_DEBUG_KEY_ALIAS`、`ANDROID_DEBUG_KEY_PASSWORD` |
| release | `releaseStoreFile`、`releaseStorePassword`、`releaseKeyAlias`、`releaseKeyPassword` | `ANDROID_RELEASE_KEYSTORE_PATH`、`ANDROID_RELEASE_KEYSTORE_PASSWORD`、`ANDROID_RELEASE_KEY_ALIAS`、`ANDROID_RELEASE_KEY_PASSWORD` |

debug 缺省时退回平台默认 debug keystore；release 缺省时退回 debug 配置，方便本地 `flutter run --release`。CI 的 release 打包步骤设置 `REQUIRE_RELEASE_SIGNING=true`，release 配置不完整时 Gradle 直接失败，release 产物不会在无提示的情况下使用调试密钥。

GitHub secrets 的八个键：

| secret | 内容 |
| --- | --- |
| `ANDROID_DEBUG_KEYSTORE_BASE64` | debug keystore 经 `base64`（单行）编码后的文本 |
| `ANDROID_DEBUG_KEYSTORE_PASSWORD` | debug keystore 密码 |
| `ANDROID_DEBUG_KEY_ALIAS` | debug key alias |
| `ANDROID_DEBUG_KEY_PASSWORD` | debug key 密码 |
| `ANDROID_RELEASE_KEYSTORE_BASE64` | release keystore 经 `base64`（单行）编码后的文本 |
| `ANDROID_RELEASE_KEYSTORE_PASSWORD` | release keystore 密码 |
| `ANDROID_RELEASE_KEY_ALIAS` | release key alias |
| `ANDROID_RELEASE_KEY_PASSWORD` | release key 密码 |

`ci.yml` 的 Android 作业把 debug keystore 还原到 `android/app/debug-upload.jks`；未配置 `ANDROID_DEBUG_KEYSTORE_BASE64` 时使用 runner 默认 debug keystore，外部 PR 不会因缺 secret 失败。`release.yml` 把 release keystore 还原到 `android/app/release.jks`，四个 release secret 缺一即失败。keystore 文件与 `android/key.properties` 都在 `.gitignore` 里。

本地 `android/key.properties` 示例（路径相对 `android/app/`）：

```properties
debugStoreFile=debug.keystore
debugStorePassword=<密码>
debugKeyAlias=<alias>
debugKeyPassword=<密码>
releaseStoreFile=release.jks
releaseStorePassword=<密码>
releaseKeyAlias=<alias>
releaseKeyPassword=<密码>
```

切换 release 密钥后，已装旧签名的 Android 包无法原地升级，Release 正文要写明需要卸载重装。

## `setup.dart` 做了与没做什么

做：读版本号 → `flutter build <platform> --release --build-name/--build-number` → 按平台归拢或打包产物进 `dist/`：macOS 通过 `appdmg` 与 [macos/packaging/dmg/make_config.json](../macos/packaging/dmg/make_config.json) 生成 `flspeak-<version>-macos-<arch>.dmg`；Windows 通过 Inno Setup (`ISCC.exe`) 与 [windows/packaging/exe/inno_setup.iss](../windows/packaging/exe/inno_setup.iss) 生成 `flspeak-<version>-windows-<arch>-setup.exe` 安装包以及绿色便携版 `flspeak-<version>-windows-<arch>.zip`；Linux 生成 `flspeak-<version>-linux-<arch>.tar.gz`；Android 生成分 ABI `.apk`。

没做（**已知简化**，需要各自的打包工具或签名凭据）：
- macOS 开发者签名与 Apple 公证（`dmg` 与 `.app` 为未公证产物）；
- deb / rpm / AppImage；
- Windows Authenticode 代码签名（`.exe` 安装包与绿色 `.zip` 为未签名产物）；
- F-Droid 元数据。

`setup.dart` 还只会给**当前主机**能构建的平台打包：在 macOS 上请求 `windows` 会直接报错退出，交叉平台打包交给 release 矩阵。

## 本地复现 CI

```sh
# Rust（从 crate 目录跑，吃锁定工具链）
cd plugins/flspeak_ffi/rust
cargo fmt --all -- --check
cargo clippy --workspace --all-targets --all-features -- -D warnings
cargo test --workspace --all-features

# Dart
cd ../../..
flutter pub get && flutter analyze --no-fatal-infos
flutter test              # 会先编 native assets（Rust），故需要上面那组音频依赖
```

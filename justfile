# FlSpeak 开发入口。`just` 列出全部任务；各命令的平台细节见 docs/development.md。

# ── 格式化（cargo 从 plugins/flspeak_ffi/rust 跑，吃锁定工具链）──

# 格式化 Rust + Dart
[group('fmt')]
fmt:
    cd plugins/flspeak_ffi/rust && cargo fmt --all
    dart format lib setup.dart

# 只检查格式，不落盘（CI 同款）
[group('fmt')]
fmt-check:
    cd plugins/flspeak_ffi/rust && cargo fmt --all -- --check
    dart format --output=none --set-exit-if-changed lib setup.dart

# ── Rust（从 plugins/flspeak_ffi/rust 跑，吃锁定工具链）──

[group('rust')]
[working-directory: 'plugins/flspeak_ffi/rust']
rust-clippy:
    cargo clippy --workspace --all-targets --all-features -- -D warnings

[group('rust')]
[working-directory: 'plugins/flspeak_ffi/rust']
rust-test:
    cargo test --workspace --all-features
    cargo test -p audio --no-default-features

# 只跑档案/协议测试，不碰音频（Opus）依赖
[group('rust')]
[working-directory: 'plugins/flspeak_ffi/rust']
rust-test-proto:
    cargo test -p server -p proto

# 真实服务器协议探测（手动）：just probe ts.example.com [--json] [--raw]
[group('manual')]
[positional-arguments]
[working-directory: 'plugins/flspeak_ffi/rust']
probe *args:
    cargo run -p proto --example server_probe -- "$@"

# 真实服务器连接测试（手动）：just live-test ts.example.com [昵称]
[group('manual')]
[working-directory: 'plugins/flspeak_ffi/rust']
live-test server nickname='flspeak-probe':
    FLSPEAK_TEST_SERVER={{server}} FLSPEAK_TEST_NICKNAME={{nickname}} cargo test -p session --test live_connect -- --ignored --nocapture

# 真机屏幕共享联调（手动）：本机推流，等官方客户端点击观看；target 是频道里那位客户端的昵称
[group('manual')]
live-share target='x414':
    flutter test integration_test/live_publish_test.dart -d macos --timeout none --dart-define=LIVE_TARGET={{target}}

# ── FFI 绑定 ────────────────────────────────────────────────────────────────

# 改了 plugins/flspeak_ffi/rust/src/api/** 之后重跑
[group('ffi')]
[working-directory: 'plugins/flspeak_ffi']
codegen: pub-get
    flutter_rust_bridge_codegen generate

# 校验生成物与提交一致（CI plugins job 同款，需已装 flutter_rust_bridge_codegen 2.13.0）
[group('ffi')]
[working-directory: 'plugins/flspeak_ffi']
codegen-check: pub-get
    flutter_rust_bridge_codegen generate
    git diff --exit-code --stat -- .

# ── Flutter ─────────────────────────────────────────────────────────────────

[group('flutter')]
pub-get:
    flutter pub get

# 改了 arb/ 之后重新生成本地化（pub get 也会触发）
[group('flutter')]
l10n:
    flutter gen-l10n

# 更新 Rust 与内嵌源码/权重的开源软件声明（assets/THIRD_PARTY_NOTICES.txt）
[group('flutter')]
notices:
    dart tool/generate_notices.dart

[group('flutter')]
analyze:
    flutter analyze --no-fatal-infos

# Dart 单测（统一放在 test/ 目录）
[group('flutter')]
test:
    flutter test

[group('flutter')]
[working-directory: 'plugins/flspeak_ffi']
analyze-plugin:
    flutter analyze

# 检查日志、错误、测试输出与工具输出中的中文
[group('lint')]
language-check:
    dart tool/check_language.dart

[group('lint')]
language-test:
    flutter test tool/check_language_test.dart

# 检查仓库架构边界、平台安全、版本同步与文档格式
[group('lint')]
rules-check:
    dart tool/check_repo_rules.dart

[group('lint')]
rules-test:
    flutter test tool/check_repo_rules_test.dart

[group('lint')]
bump-version-test:
    flutter test tool/bump_version_test.dart

# 检查全仓 Markdown 正文段落单物理行格式
[group('lint')]
md-wrap-check:
    bun install --cwd website --frozen-lockfile
    bun run --cwd website verify-md-wrap

# 桌面运行，按当前平台自动选设备；显式传 -d 会覆盖（flutter 取最后一个 -d）
[group('flutter')]
run *args:
    flutter run -d {{os()}} {{args}}

# ── 发版 ────────────────────────────────────────────────────────────────────

# 同步全仓版本号与中英文 README 下载直链，例：just bump 0.2.0
[group('release')]
bump version:
    dart tool/bump_version.dart {{version}}

# 内置 flutter build + 归拢产物到 dist/，例：just setup macos arm64 0.2.0
[group('release')]
setup platform arch version:
    dart setup.dart {{platform}} {{arch}} --version {{version}}

# ── 官网 (website/) ──────────────────────────────────────────────────────────

# 启动官网本地开发服务器
[group('website')]
website-dev:
    bun install --cwd website --frozen-lockfile
    bun run --cwd website dev

[group('website')]
website-check:
    bun install --cwd website --frozen-lockfile
    bun run --cwd website typecheck
    bun run --cwd website build
    bun run --cwd website test

# ── 聚合 ────────────────────────────────────────────────────────────────────

# 提交前全量验证（AGENTS.md「验证」一节）
check: fmt rust-clippy rust-test analyze test language-check language-test rules-check rules-test bump-version-test website-check md-wrap-check

# 对齐 CI 的静态检查，只读不落盘；生成物一致性另跑 just codegen-check
ci: fmt-check rust-clippy rust-test analyze analyze-plugin test language-check language-test rules-check rules-test bump-version-test website-check md-wrap-check

# 清理构建产物
clean:
    flutter clean
    cd plugins/flspeak_ffi && flutter clean
    cd plugins/flspeak_ffi/rust && cargo clean
    rm -rf .dart_tool/hooks_runner plugins/flspeak_ffi/.dart_tool/hooks_runner


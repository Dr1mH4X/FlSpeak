# Contributing to FlSpeak

[English](CONTRIBUTING.md) | [中文](CONTRIBUTING.zh.md)

Thanks for your interest in contributing to FlSpeak! Please read this guide before opening a Pull Request.

## Branching & Pull Request Workflow

This repository uses two main branches:

- `main`: Stable releases only. Do **not** open Pull Requests directly against `main`.
- `dev`: Active development branch. **All Pull Requests must target `dev`.**

Recommended workflow:

```sh
git clone https://github.com/Dr1mH4X/FlSpeak.git
cd FlSpeak
git checkout dev
git pull origin dev
git checkout -b feat/your-feature-name
```

When opening your PR on GitHub, make sure the **base branch** is set to `dev`.

## Build and Run from Source

### Prerequisites

- **Flutter**: `>= 3.29.0`
- **Rust**: `>= 1.85.0`
- **just**: command runner (`cargo install just` or `brew install just`)
- **Platform Dependencies**:
  - macOS: `pkg-config` (recommended: `brew install pkgconf`)
  - Linux: `libsecret-1-dev`, `libasound2-dev`

### Development Commands

Install Dart/Flutter dependencies:

```sh
flutter pub get
```

Run the desktop client on your current platform:

```sh
just run
```

Run formatting, clippy, analysis, and tests across Dart, Rust, and website:

```sh
just check
```

Run read-only CI-equivalent checks (without modifying files):

```sh
just ci
```

If you modify FFI APIs under `plugins/flspeak_ffi/rust/src/api/**`, regenerate and verify the bindings:

```sh
just codegen
just codegen-check
```

For more details on Rust toolchains, FFI codegen, testing conventions, and release builds, see [docs/development.md](docs/development.md).

## Commit & PR Guidelines

- **Commit messages**: Follow [Conventional Commits](https://www.conventionalcommits.org/) in English, `<= 100` characters, lowercase description without a trailing period:
  ```text
  feat(session): add a channel switch command
  fix(proto): reject look-alike official domains
  docs(contributing): document dev branch workflow
  ```
- **Pull Request template**: Fill out `.github/pull_request_template.md`.

# AGENTS.md — Windows 平台工程

快捷键钩子、托盘与窗口可见性结构由 `test/core/platform/*_runner_structure_test.dart` 锁定。

- 保持 Visual Studio 2022 / MSVC 兼容，不引入 POSIX 独占 API。
- 平台通道处理器必须在 `SetChildContent` 与 COM 任务栏初始化前注册。
- 显式退出与 `WM_QUERYENDSESSION` / `WM_ENDSESSION` 必须绕过关闭至托盘拦截。

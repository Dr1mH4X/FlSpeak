# AGENTS.md — Windows 平台工程

本目录管理 Windows 平台 Win32 / CMake 原生宿主工程。

## 规则与约束

- **全局快捷键钩子**：`runner/keyboard_hook.cpp` 按当前绑定内容按需安装只观察不吞输入的低级钩子——存在键盘绑定时安装 `WH_KEYBOARD_LL`，存在鼠标侧键（`VK_XBUTTON1` / `VK_XBUTTON2`）绑定时安装 `WH_MOUSE_LL`（首行快速放行非 `WM_XBUTTONDOWN` / `WM_XBUTTONUP` 事件，未绑侧键不装鼠标钩子），任一钩子失败时回滚已装钩子并返回系统错误码。
- **系统托盘与关闭至托盘**：`runner/tray_manager.cpp` 基于 `Shell_NotifyIconW` 与原生弹出菜单提供系统托盘，读取 `SystemUsesLightTheme` 与 `GetSystemMetricsForDpi(SM_CXSMICON, dpi)` 绘制 32 位单色五态 `HICON`（随 `iconState`、`ImmersiveColorSet` 与 `WM_DPICHANGED` 实时重绘），在 Windows 10 1903+ 经 `uxtheme.dll` ordinal 135/136 同步应用与系统暗色菜单主题，并监听 `TaskbarCreated` 与 `WM_POWERBROADCAST` 配合 2 秒定时重试（先 `NIM_MODIFY` 后 `NIM_ADD`）恢复图标；`FlutterWindow::MessageHandler` 在托盘可用且开启关闭至托盘时先于 `HandleTopLevelWindowProc` 拦截 `WM_CLOSE`（全屏态先同步退场再隐藏与跳过任务栏），显式退出与 `WM_QUERYENDSESSION` / `WM_ENDSESSION` 绕过拦截，恢复窗口与单实例激活统一经 `ShowFromTray()` 先同步 `RestoreAndShow()`（最小化态 `SW_RESTORE`）再调用 `SetSkipTaskbar(false)` 恢复任务栏按钮与焦点。
- **原生音频与动态库**：音频由 Windows WASAPI 后端驱动，Rust 编译产物以 `.dll` 随主程序同目录打包发布。
- **打包与安装**：Release 生成 Inno Setup 安装程序（`-setup.exe`）与绿色便携 `.zip` 压缩包，并随包携带 MSVC 运行库；安装包脚本、语言文件与原生图标在 `windows/packaging/exe/` 及 `windows/runner/resources/` 中维护。
- **构建适配**：保持 Visual Studio 2022 / MSVC 构建工具链兼容，不引入 POSIX 独占 API。

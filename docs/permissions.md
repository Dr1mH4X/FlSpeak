# 平台权限与访问边界

本文定义 FlSpeak 在各操作系统宿主层的系统权限声明、运行时授权时机与最小权限原则。

## 权限清单与平台声明

客户端严格遵循最小权限原则（Principle of Least Privilege），仅在提供实时音频、网络通信、文件交互与桌面全局快捷键必需时声明并请求系统权限。

| 权限类别 | macOS | Android | Linux / Windows | 说明 |
| --- | --- | --- | --- | --- |
| **音频录制** | `NSMicrophoneUsageDescription`、`com.apple.security.device.audio-input` | `android.permission.RECORD_AUDIO` | 系统音频设备访问（PulseAudio/PipeWire/ALSA/WASAPI） | 仅在用户进入语音频道并启动麦克风推流时按需使用 |
| **网络通信** | `com.apple.security.network.client`、`com.apple.security.network.server`（App Sandbox，授权出站连接与本地 UDP 端口 `bind`） | `android.permission.INTERNET` | 标准系统套接字 | 用于连接自托管 TeamSpeak 服务器（UDP 语音/命令与 TCP 文件传输） |
| **文件读写** | `com.apple.security.files.user-selected.read-write` | Android 10+ 范围化存储（MediaStore API） | 操作系统标准文件选择器 | 导出频道文件或保存下载内容时通过用户主动选择的文件/目录进行交互 |
| **全局快捷键（输入监控）** | App Sandbox 下以 Listen-Only `CGEventTap` 按需监听物理键盘与鼠标侧键（Mouse 4 / Mouse 5），依赖「输入监控」（Input Monitoring）运行时授权 | 不提供热键功能（隐藏设置入口，不发起通道同步与应用内键鼠热键监听），仅保留触控语音操作 | 纯 X11 使用 XInput2 按需被动监听原始键盘与鼠标侧键（button 8 / 9）；Wayland / XWayland 通过 `org.freedesktop.portal.GlobalShortcuts` 请求桌面全局键盘快捷键（Portal 不可用及鼠标侧键返回 `unsupportedPlatform` 退回应用内监听）；Windows 按需使用低级键盘钩子 `WH_KEYBOARD_LL` 与低级鼠标钩子 `WH_MOUSE_LL`（未绑侧键不装鼠标钩子；无系统授权引导页，注册失败时直接提示并回退应用内） | 仅桌面三端启用；按动作分别观察已配置的键盘或鼠标侧键，未授权或受限动作用应用内监听兜底 |

## 运行时请求与访问边界

- **按需索取**：应用启动时不强制预先索取麦克风硬件权限；只有当用户触发需要麦克风输入的操作（如首次连接进入需要语音发送的频道或测试麦克风）时，才触发系统级权限弹框。
- **探针与无音频隔离**：自动化集成测试、网络探针以及真实图标渲染探测等无语音场景，必须通过 FFI 构造器显式关闭音频采集（`with_audio: false`），严禁触发系统麦克风权限请求。
- **存储权限降级**：Android 端避免声明全盘文件访问权限（如 `MANAGE_EXTERNAL_STORAGE`），一律使用 MediaStore API 导出文件至下载目录，保障用户隐私与合规性。
- **权限拒绝处理**：用户拒绝授予麦克风权限时，仅禁用音频采集发送，接收端播放与文字聊天、频道浏览功能保持正常可用，并通过应用内通知中心（`NoticeCenter`）提示权限缺失。
- **macOS 输入监控按需授权与探测**：`macos/Runner/MainFlutterWindow.swift` 在保留 `com.apple.security.app-sandbox` 的前提下通过 `CGEvent.tapCreate(..., options: .listenOnly, ...)` 注册全局键鼠观察，仅在绑定含鼠标侧键（Mouse 4 / Mouse 5）时并入 `otherMouseDown` / `otherMouseUp` 事件掩码，不吞掉其他应用的输入；注册及切回前台或打开设置页重试时直接试探 `CGEvent.tapCreate`（仅在返回 `nil` 后用 `CGPreflightListenEventAccess()` 区分 `permissionDenied` 与其他失败，避免进程内 TCC 缓存短路导致用户在系统设置授权后无法立即生效）。系统不会在应用启动时主动弹窗请求输入监控权限，仅在用户主动开启按住说话或点击设置页授权按钮时调用 `CGRequestListenEventAccess()`，并支持通过 `x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent` 跳转系统设置「输入监控」面板；未授权期间已配置的全局快捷键自动降级为应用内键鼠兜底，并在状态展示区与 `NoticeCenter` 提示授权状态。
- **Linux GlobalShortcuts Portal 授权重试边界**：Wayland 与 XWayland 下 `BindShortcuts` 会弹出桌面授权确认框；用户取消拒绝后返回 `permissionDenied` 并提示重置指引，应用恢复前台或打开设置页时不会自动重弹，仅由用户手动点击设置页授权按钮重新发起绑定（若桌面 `org.freedesktop.impl.portal.PermissionStore` 已持久记忆拒绝而不再弹窗，则继续通过 `NoticeCenter` 提示前往系统设置的“应用权限 / 全局快捷键”中重置）。Portal 协议不支持鼠标按键，鼠标侧键绑定在 Wayland / XWayland 下返回 `unsupportedPlatform` 并在应用内指针路由兜底，不触发授权按钮或重试循环。

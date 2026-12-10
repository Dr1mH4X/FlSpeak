# 平台权限与访问边界

macOS App Sandbox entitlements、禁 `NSEvent.addGlobalMonitorForEvents` 与 Android 最小权限清单由 `tool/check_repo_rules.dart` 校验；本文件只记录运行时授权时机与跨平台系统怪癖。

## 最小权限与运行时按需索取

- **麦克风按需申请**：绝不在应用启动时预先索取麦克风权限，仅在用户首次进入语音频道推流或启动麦克风测试时触发系统授权；用户拒绝时只禁用采集发送，接收播放、聊天与文件浏览继续可用，并通过 `NoticeCenter` 提示。
- **探针与无音频隔离**：自动化集成测试、网络探针与图标探测等无语音场景必须显式传 `with_audio: false`，严禁触发系统麦克风权限弹窗。
- **Android 范围化存储**：Android 10+ 经 MediaStore 导出文件至下载目录的 FlSpeak 子目录，旧版写入应用外部下载目录，不申请全盘存储权限。

## 桌面全局快捷键授权边界

- **Android**：不提供热键功能（隐藏入口、不注册通道与应用内热键监听）。
- **macOS 输入监控探测顺序**：启动时不主动请求权限，仅在用户开启按住说话或点击设置页授权按钮时调用 `CGRequestListenEventAccess()`。注册或回前台重试时必须先直接试探 `CGEvent.tapCreate(..., .listenOnly, ...)`，仅在返回 `nil` 后再读 `CGPreflightListenEventAccess()` 区分 `permissionDenied` 与其他失败，避免进程内 TCC 缓存短路导致用户在系统设置授权后无法立即生效。
- **Linux GlobalShortcuts Portal**：Wayland / XWayland 下 `BindShortcuts` 会弹系统授权框；用户拒绝后返回 `permissionDenied`，应用回前台或打开设置页时不得自动重弹，只能由用户手动点击授权按钮重试。Portal 不支持鼠标按键，鼠标侧键绑定返回 `unsupportedPlatform` 并回退应用内监听，不触发授权提示或重试循环。

# Agent Note: Windows HDR 屏幕共享零分叉 WGC 采集与 SDR 归一化

Status: implemented

## Problem

在 Windows 10/11 开启系统 HDR 后进行整屏共享，观看方看到的画面会整体泛白过曝（Issue #22）。锁定版本 `flutter_webrtc: 1.7.0` 配套的 `libwebrtc m150.7871.09` 未提供 `allow_wgc_screen_capturer`，整屏捕获固定走 `ScreenCapturerWinDirectx` 与旧版 `IDXGIOutput1::DuplicateOutput`。开启 HDR 时 DWM 以线性 scRGB（`DXGI_FORMAT_R16G16B16A16_FLOAT`）合成桌面，SDR 白点位于用户配置的 `DISPLAYCONFIG_SDR_WHITE_LEVEL`（例如 240 nits 对应线性值 `3.0`，而非 `1.0`）；旧版 `DuplicateOutput` 强制降为 `DXGI_FORMAT_B8G8R8A8_UNORM` 时直接裁切高于 `1.0` 的线性亮度，造成桌面文字与白底大面积过曝。同时，Flutter 桌面外接纹理与 `flutter_webrtc` 渲染链路仅支持 8-bit SDR，且 FlSpeak 须兼容官方 TeamSpeak 6 原生客户端，无法强制协商 10-bit PQ/HLG 端到端透传。

## Decision

延续零分叉宿主覆写约束（不分叉 `flutter_webrtc`、不重编 `libwebrtc`、不改 `flutter_screen_capture.h` 类布局 ABI），在 Windows 宿主侧 `windows/runner/screen_audio/` 实现按需启用的 `Windows.Graphics.Capture`（WGC）+ D3D11 HDR 整屏采集器并接入 `flutter_webrtc_plugin` 覆写目标：

- **按需路由与三级回退**：`FlutterScreenCapture::GetDisplayMedia` 仅在捕获目标为整屏（`DesktopType::kScreen`）且目标显示器经 `IDXGIOutput6::GetDesc1().ColorSpace` 判定为真 HDR（`DXGI_COLOR_SPACE_RGB_FULL_G2084_NONE_P2020`）时，才实例化 `WindowsHdrScreenCapturer` 并挂接 `RTCPeerConnectionFactory::CreateCustomVideoSource`。普通 SDR 显示器与 Windows 11 自动色彩管理（ACM/WCG SDR，`DXGI_COLOR_SPACE_RGB_FULL_G10_NONE_P709`，其 FP16 `1.0` 已是显示参考白）直接沿用上游 `CreateDesktopCapturer` 路径。HDR 路径首选 WGC `DirectXPixelFormat_R16G16B16A16Float` + D3D11 着色器归一化；若 `d3dcompiler_47.dll`、着色器编译或旧版系统 FP16 帧池不可用，先降级到 WGC `DirectXPixelFormat_B8G8R8A8UIntNormalized`（由 DWM 执行 SDR 输出）；仅当 WGC 本身不可用时才原地回退上游 `CreateDesktopCapturer`，避免阻断共享启动。
- **纯 WinRT ABI WGC 采集与 SDR 白点归一化**：采集器在独立 MTA 线程（`RoInitialize(RO_INIT_MULTITHREADED)`）内经 `ResolveDxgiOutput` 解析目标显示器 `HMONITOR` 与所属 `IDXGIAdapter1`，创建开启 `ID3D11Multithread::SetMultithreadProtected(TRUE)`（并以临界区包裹每帧 GPU Pass）的 `ID3D11Device`（适配单/双显卡并回退默认硬件适配器），通过系统 `d3d11.dll` 动态解析 `CreateDirect3D11DeviceFromDXGIDevice` 与纯 WinRT COM ABI（零 C++ 异常，兼容 `/W4 /WX` 与 `_HAS_EXCEPTIONS=0`）调用 `IGraphicsCaptureItemInterop::CreateForMonitor` 与 `IDirect3D11CaptureFramePoolStatics2::CreateFreeThreaded`（无需 `DispatcherQueue`）。DWM 原生处理屏幕旋转与硬件光标（`IGraphicsCaptureSession2::put_IsCursorCaptureEnabled`），在 Windows 11 上发起一次可被停止事件中断的 `GraphicsCaptureAccess::RequestAccessAsync(Borderless)` 并调用 `IGraphicsCaptureSession3::put_IsBorderRequired(false)` 隐藏黄色捕获边框。像素着色器（首次使用时通过 `LOAD_LIBRARY_SEARCH_SYSTEM32` 临时加载 `d3dcompiler_47.dll` 编译 SM 4.0，将 DXBC 字节码拷入进程级互斥保护缓存后，先释放全部 `ID3DBlob` 再 `FreeLibrary`，该 DLL 不常驻进程）将线性 scRGB 乘以 `1000 / SDRWhiteLevel`、钳位至 `[0, 1]` 并编码 IEC 61966-2-1 sRGB；每秒节流刷新 `IDXGIFactory1::IsCurrent()`、`IDXGIOutput6::GetDesc1()` 与 `DISPLAYCONFIG_SDR_WHITE_LEVEL`，在亮度滑块变更或运行中切换 `HDR <-> SDR` 时调用 `Recreate` 立即刷新静态桌面，并处理分辨率变更、`Closed` 事件与 GPU 设备丢失（TDR）恢复。
- **零中转缓冲的 BT.601 有限范围 I420**：`RTCVideoFrame::Create` 生成的 `I420Buffer` 不携带 BT.709 VUI，上游 `libyuv::ARGBToI420`、`FlutterVideoRenderer`（`libyuv::I420ToABGR`）与默认编码器均按 BT.601 有限范围解释。由于 WGC 已由 DWM 合成正立画面与光标，采集器直接从映射的 `staging` 纹理（按 `RowPitch` 步长）一步转为 BT.601 有限范围 I420，免去整帧 CPU BGRA 拷贝；静态桌面无新帧时复用缓存的 `RTCVideoFrame`（`RTCVideoSource::OnCapturedFrame` 自动填入最新微秒时间戳）。
- **零侵入生命周期回收、音频联动与落盘诊断**：`WindowsHdrScreenCapturer` 继承 `libwebrtc::RTCVideoCapturer`（经 `RefCountedObject` 管理）并注册至 `FlutterWebRTCBase::video_capturers_`，由上游 `MediaStreamTrackDispose` 与 `MediaStreamDispose` 自动触发 `StopCapture()`。停机时在 MTA 线程内撤销敏捷事件回调（回调仅持有 `std::shared_ptr<WgcSharedSignals>`，杜绝竞态悬垂）、关闭 `IClosable` 会话与帧池并释放全部 COM 对象后再 `RoUninitialize()`；`StopCapture` 将线程 `join` 与 `scoped_refptr` 释放置于互斥锁外，并通过 `std::weak_ptr<LoopbackSessionState>` 联动停止音频环回。`flutter_screen_capture_override.cc` 将捕获路径、色彩空间、`SDRWhiteLevel`、无边框状态与降级/回退错误写入 `videoTrack` 的 `settings`，由 `lib/core/stream_publisher.dart` 在共享启动时写入 `frontend.YYYY-MM-DD.log`（`target: 'stream'`）。
- **可移植纯逻辑与行为验证**：色彩空间分类、白点系数换算、WGC 帧尺寸钳位、多屏 `ScreenId` 解析与 BT.601 I420 转换抽离至无 Win32 依赖的 `hdr_screen_capture_math.h`，由 `test/core/platform/windows_hdr_screen_capture_test.dart` 在 POSIX 宿主机与 Linux CI 上以 C++17 `-Werror -fno-exceptions` 编译验证；Dart 侧在 `test/core/stream_publisher_test.dart` 验证正常路径与降级回退的结构化日志契约。

## Alternatives considered

- **在 `WindowsHdrScreenCapturer` 中使用 `IDXGIOutput5::DuplicateOutput1`**：发起共享前 `BuildDesktopSourcesList` 必然调用 `RTCDesktopDeviceImpl::GetDesktopMediaList(kScreen)`，而锁定的 `libwebrtc` 会将 `RTCDesktopMediaListImpl(kScreen)` 永久缓存至进程退出，其内部的 `ScreenCapturerWinDirectx` 持有全局 `DxgiDuplicatorController::Instance()` 并已对每个活动显示器调用 `IDXGIOutput1::DuplicateOutput()` 且永不释放。Windows Desktop Duplication 限制同一进程对同一输出只能持有一个 `IDXGIOutputDuplication`，导致同进程 `DuplicateOutput1` 固定返回 `E_INVALIDARG`（`0x80070057`）并回退至原过曝路径；同时 `DuplicateOutput1` 在双显卡笔记本跨适配器场景易返回 `DXGI_ERROR_UNSUPPORTED`，并需手工维护屏幕旋转与硬件光标合成。因此采用 WGC 直接读取 DWM 合成树，消除同进程与跨进程冲突。
- **分叉 `flutter_webrtc` 或自行重编 `libwebrtc` 暴露 `allow_wgc_screen_capturer`**：既违背零分叉宿主覆写约束并带来持续上游同步与重编负担，且上游 WGC 整屏路径固定请求 `B8G8R8A8UIntNormalized`，缺少可控的 FP16 `DISPLAYCONFIG_SDR_WHITE_LEVEL` 归一化管线。
- **端到端协商 10-bit PQ/HLG 真 HDR 视频流**：Flutter 桌面端外接纹理（`FlutterDesktopPixelBuffer`）与 `flutter_webrtc: 1.7.0` 仅支持 8-bit SDR，且改动编解码/信令协商会破坏与官方 TeamSpeak 6 客户端的互通性，必须在采集端转为标准 8-bit SDR。
- **使用全局 Reinhard 或 BT.2390 色调映射替代 SDR 白点归一化**：全局压缩虽然能保留超过 SDR 白点的 HDR 游戏/视频高光层次，但会将 `1.0` 处的 SDR 纸白压暗为灰色，损伤共享代码、浏览器与桌面 UI 的可读性；因此默认遵循 OBS `Force SDR` 与 RustDesk 策略，优先保证 SDR 内容亮度准确。
- **无条件用自研 WGC 采集器替换全部 Windows 整屏采集（含 SDR）**：上游 `ScreenCapturerWinDirectx` 具备完善的 GDI/RDP/无 `explorer.exe` 壳环境回退；仅在目标显示器处于 HDR 时接管，可保证非 HDR 环境零行为回归与零额外开销。

## Consequences

- Windows 整屏共享在开启 HDR 时与 `DxgiDuplicatorController` 及 OBS/Discord 等外部录制工具零冲突，支持双显卡笔记本、屏幕旋转、硬件光标、Win11 无黄框、动态 SDR 亮度滑块与中途关闭 HDR，且每次共享启动都会在 `frontend.YYYY-MM-DD.log` 留存实际命中的采集路径与诊断字段。
- 超出用户 `SDRWhiteLevel` 的极亮 HDR 游戏/视频高光会裁切至纯白；共享中途由 `SDR -> HDR` 切换时须重新开始共享才能切入 HDR 采集路径；窗口共享继续沿用上游 WGC 8-bit 路径；选择器缩略图维持上游默认路径。
- `windows/CMakeLists.txt` 对 `flutter_webrtc_plugin` 链入 `d3d11.lib`、`dxgi.lib`、`runtimeobject.lib`、`user32.lib`；升级 `flutter_webrtc` 时除 `flutter_screen_capture.h` ABI 外，还需核对 `RTCVideoCapturer`、`CreateCustomVideoSource`、`RTCVideoSource::OnCapturedFrame`、`RTCVideoFrame::Create`、`FlutterWebRTCBase::video_capturers_` 与 `MediaStreamNative` 对 `videoTracks[*].settings` 的透传契约。

## Related

- [屏幕共享跨平台音频透传与零分叉宿主覆写架构](2026-12-07-screen-share-audio-passthrough.md)
- [整体架构](../../../../docs/architecture.md)
- [音频架构](../../../../docs/audio.md)

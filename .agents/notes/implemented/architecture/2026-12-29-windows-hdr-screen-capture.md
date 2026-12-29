# Agent Note: Windows HDR 屏幕共享零分叉 DXGI 采集与 SDR 归一化

Status: implemented

## Problem

在 Windows 10/11 开启系统 HDR 后进行整屏共享，观看方看到的画面会整体泛白过曝（Issue #22）。锁定版本 `flutter_webrtc: 1.7.0` 配套的 `libwebrtc m150.7871.09` 未提供 `allow_wgc_screen_capturer`，整屏捕获固定走 `ScreenCapturerWinDirectx` 与旧版 `IDXGIOutput1::DuplicateOutput`。开启 HDR 时 DWM 以线性 scRGB（`DXGI_FORMAT_R16G16B16A16_FLOAT`）合成桌面，SDR 白点位于用户配置的 `DISPLAYCONFIG_SDR_WHITE_LEVEL`（例如 240 nits 对应线性值 `3.0`，而非 `1.0`）；旧版 `DuplicateOutput` 强制降为 `DXGI_FORMAT_B8G8R8A8_UNORM` 时直接裁切高于 `1.0` 的线性亮度，造成桌面文字与白底大面积过曝。同时，Flutter 桌面外接纹理与 `flutter_webrtc` 渲染链路仅支持 8-bit SDR，且 FlSpeak 须兼容官方 TeamSpeak 6 原生客户端，无法强制协商 10-bit PQ/HLG 端到端透传。

## Decision

延续零分叉宿主覆写约束（不分叉 `flutter_webrtc`、不重编 `libwebrtc`、不改 `flutter_screen_capture.h` 类布局 ABI），在 Windows 宿主侧 `windows/runner/screen_audio/` 新增按需启用的 DXGI 1.5 / D3D11 HDR 整屏采集器并接入 `flutter_webrtc_plugin` 覆写目标：

- **按需路由与无损回退**：`FlutterScreenCapture::GetDisplayMedia` 仅在捕获目标为整屏（`DesktopType::kScreen`）且目标显示器经 `IDXGIOutput6::GetDesc1().ColorSpace` 判定为真 HDR（`DXGI_COLOR_SPACE_RGB_FULL_G2084_NONE_P2020`）时，才实例化 `WindowsHdrScreenCapturer` 并挂接 `RTCPeerConnectionFactory::CreateCustomVideoSource`。普通 SDR 显示器与 Windows 11 自动色彩管理（ACM/WCG SDR，`DXGI_COLOR_SPACE_RGB_FULL_G10_NONE_P709`，其 FP16 `1.0` 已是显示参考白）直接沿用上游 `CreateDesktopCapturer` 路径；若 `IDXGIOutput5`、`d3dcompiler_47.dll`、D3D11 设备或 `DuplicateOutput1` 任一初始化环节失败，则记录诊断日志并原地回退上游默认采集器，避免阻断共享启动。
- **DXGI 1.5 FP16 采集与 SDR 白点归一化**：采集器在独立 MTA 线程内按目标 `IDXGIOutput` 所属 `IDXGIAdapter1` 创建 `ID3D11Device`（兼容多显卡与混合显卡笔记本），动态通过 `LoadLibraryExW(..., LOAD_LIBRARY_SEARCH_SYSTEM32)` 加载系统 `d3dcompiler_47.dll` 编译 SM 4.0 全屏三角形着色器，并调用 `IDXGIOutput5::DuplicateOutput1` 请求 `{DXGI_FORMAT_R16G16B16A16_FLOAT, DXGI_FORMAT_B8G8R8A8_UNORM}`。像素着色器在单次 Pass 内完成面板旋转（`0°/90°/180°/270°`）与线性 scRGB 归一化（乘以 `1000 / SDRWhiteLevel` 后钳位至 `[0, 1]` 并编码 IEC 61966-2-1 sRGB）；每秒节流刷新 `IDXGIFactory1::IsCurrent()`、`IDXGIOutput6::GetDesc1()` 与 `DISPLAYCONFIG_SDR_WHITE_LEVEL`，支持运行中拖动 SDR 亮度滑块、中途关闭 HDR（`HDR -> SDR`）以及锁屏、UAC、分辨率变更与 GPU 设备丢失（TDR）自动恢复。
- **BT.601 有限范围 I420 与增量光标合成**：`RTCVideoFrame::Create` 生成的 `I420Buffer` 不携带 BT.709 VUI，上游 `libyuv::ARGBToI420`、`FlutterVideoRenderer`（`libyuv::I420ToABGR`）与默认编码器均按 BT.601 有限范围解释，因此采集器将正立 `BGRA8` 转为匹配 `libyuv` 系数的 BT.601 有限范围 I420。硬件光标（Monochrome、Color、MaskedColor）在 `BGRA8` 上局部备份、合成并恢复，静态桌面仅光标移动时通过 `BgraToI420Rect` 增量重转旧/新光标外接 2x2 块，画面与光标均静止时直接复用缓存的 `RTCVideoFrame`（`RTCVideoSource::OnCapturedFrame` 自动填入最新微秒时间戳）。
- **零侵入生命周期回收与音频联动**：`WindowsHdrScreenCapturer` 继承 `libwebrtc::RTCVideoCapturer`（经 `RefCountedObject` 管理）并注册至 `FlutterWebRTCBase::video_capturers_`，由上游 `MediaStreamTrackDispose` 与 `MediaStreamDispose` 自动触发 `StopCapture()`。停机回调通过 `std::weak_ptr<LoopbackSessionState>` 与原 `LoopbackCapturer` 音频环回联动，且线程 `join` 与 `scoped_refptr` 释放一律置于互斥锁外，避免重入死锁与循环引用；`~FlutterScreenCapture` 兜底停止所有残留自定义采集器。
- **可移植纯逻辑与行为验证**：将色彩空间分类、白点系数换算、旋转映射、多屏 `ScreenId` 解析、光标合成与边界校验、BT.601 全帧及局部增量 I420 转换抽离至无 Win32 头文件依赖的 `hdr_screen_capture_math.h`，由 `test/core/platform/windows_hdr_screen_capture_test.dart` 在 POSIX 宿主机与 Linux CI 上以 C++17 `-Werror -fno-exceptions` 编译执行行为回归测试。

## Alternatives considered

- **分叉 `flutter_webrtc` 或自行重编 `libwebrtc` 暴露 `allow_wgc_screen_capturer`**：既违背零分叉宿主覆写约束并带来持续上游同步与重编负担，且上游 WGC 整屏路径固定请求 `B8G8R8A8UIntNormalized`，面对不同 Windows 版本 DWM 合成差异缺少自主可控的 FP16 归一化管线。
- **端到端协商 10-bit PQ/HLG 真 HDR 视频流**：Flutter 桌面端外接纹理（`FlutterDesktopPixelBuffer`）与 `flutter_webrtc: 1.7.0` 仅支持 8-bit SDR，且改动编解码/信令协商会破坏与官方 TeamSpeak 6 客户端的互通性，因此必须在采集端转为标准 8-bit SDR。
- **使用全局 Reinhard 或 BT.2390 色调映射替代 SDR 白点归一化**：全局压缩虽然能保留超过 SDR 白点的 HDR 游戏/视频高光层次，但必然将 `1.0` 处的 SDR 纸白压暗为灰色，损伤共享代码、浏览器与桌面 UI 的可读性；因此默认遵循 RustDesk 与 OBS `Force SDR` 策略，优先保证 SDR 内容亮度准确。
- **无条件用自研 DXGI 采集器替换全部 Windows 整屏采集（含 SDR）**：上游 `ScreenCapturerWinDirectx` 具备完善的 GDI/RDP/虚拟显示回退与长期兼容验证；仅在目标显示器处于 HDR 时接管，可保证非 HDR 环境零行为回归与零额外资源占用。

## Consequences

- Windows 整屏共享在开启 HDR 时恢复正常亮度并支持动态亮度滑块调节、屏幕旋转、光标合成与中途关闭 HDR；非 HDR 显示器与窗口共享保持零侵入。
- 超出用户 `SDRWhiteLevel` 的极亮 HDR 游戏/视频高光会裁切至纯白，共享中途由 `SDR -> HDR` 切换时须重新开始共享才能切入 HDR 采集路径，窗口共享继续沿用 WGC 8-bit 路径，选择器缩略图维持上游默认路径。
- `windows/CMakeLists.txt` 对 `flutter_webrtc_plugin` 增链 `d3d11.lib`、`dxgi.lib`、`user32.lib`；升级 `flutter_webrtc` 时除原有 `flutter_screen_capture.h` ABI 外，还需核对 `RTCVideoCapturer`、`CreateCustomVideoSource`、`RTCVideoSource::OnCapturedFrame`、`RTCVideoFrame::Create` 与 `FlutterWebRTCBase::video_capturers_` 契约。

## Related

- [屏幕共享跨平台音频透传与零分叉宿主覆写架构](2026-12-07-screen-share-audio-passthrough.md)
- [整体架构](../../../../docs/architecture.md)
- [音频架构](../../../../docs/audio.md)

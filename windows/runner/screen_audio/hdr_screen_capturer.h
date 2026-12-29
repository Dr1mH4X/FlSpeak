#ifndef FLSPEAK_WINDOWS_RUNNER_SCREEN_AUDIO_HDR_SCREEN_CAPTURER_H_
#define FLSPEAK_WINDOWS_RUNNER_SCREEN_AUDIO_HDR_SCREEN_CAPTURER_H_

#ifdef _WIN32

#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <functional>
#include <mutex>
#include <string>
#include <thread>

#include "hdr_screen_capture_math.h"
#include "rtc_video_device.h"
#include "rtc_video_frame.h"
#include "rtc_video_source.h"

namespace flutter_webrtc_plugin {

// Windows DXGI 1.5 / D3D11 screen capturer for HDR displays.
//
// Activated only when the selected screen output reports HDR color space
// (DXGI_COLOR_SPACE_RGB_FULL_G2084_NONE_P2020). Captures linear scRGB FP16
// frames via IDXGIOutput5::DuplicateOutput1, normalizes SDR white using
// DISPLAYCONFIG_SDR_WHITE_LEVEL in a D3D11 pixel shader (handling display
// rotation), composites the hardware cursor, and feeds BT.601 I420 frames into
// a custom libwebrtc RTCVideoSource.
//
// Inherits libwebrtc::RTCVideoCapturer so upstream flutter_webrtc's
// MediaStreamDispose / MediaStreamTrackDispose stop it automatically when
// stored in FlutterWebRTCBase::video_capturers_.
class WindowsHdrScreenCapturer : public libwebrtc::RTCVideoCapturer {
 public:
  // Returns true iff `source_id` resolves to an active Windows monitor whose
  // IDXGIOutput6 reports HDR (DXGI_COLOR_SPACE_RGB_FULL_G2084_NONE_P2020).
  static bool IsScreenSourceHdr(const std::string& source_id);

  // Creates and eagerly initializes D3D11, shaders, and DXGI duplication on
  // the capturer's own MTA thread. Returns nullptr on any failure so the caller
  // can fall back to libwebrtc's default desktop capturer without side effects.
  static libwebrtc::scoped_refptr<WindowsHdrScreenCapturer> Create(
      const std::string& source_id,
      double fps,
      bool show_cursor);

  WindowsHdrScreenCapturer(int64_t screen_id, double fps, bool show_cursor);
  ~WindowsHdrScreenCapturer() override;

  // Must be called before StartCapture().
  void SetVideoSource(
      libwebrtc::scoped_refptr<libwebrtc::RTCVideoSource> video_source);

  // Invoked at most once when StopCapture() runs.
  void SetOnStopCallback(std::function<void()> on_stop);

  // libwebrtc::RTCVideoCapturer overrides.
  bool StartCapture() override;
  bool CaptureStarted() override;
  void StopCapture() override;

 private:
  bool Initialize();
  void ThreadMain();

  const int64_t screen_id_;
  const double fps_;
  const bool show_cursor_;

  std::mutex state_mutex_;
  std::condition_variable state_cv_;
  bool init_done_ = false;
  bool init_succeeded_ = false;
  bool start_requested_ = false;
  bool stop_requested_ = false;
  bool thread_exited_ = false;
  std::atomic<bool> capture_started_{false};

  libwebrtc::scoped_refptr<libwebrtc::RTCVideoSource> video_source_;
  std::function<void()> on_stop_;
  std::thread capture_thread_;
  std::thread::id capture_thread_id_;
};

}  // namespace flutter_webrtc_plugin

#endif  // _WIN32
#endif  // FLSPEAK_WINDOWS_RUNNER_SCREEN_AUDIO_HDR_SCREEN_CAPTURER_H_

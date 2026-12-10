#ifndef FLSPEAK_WINDOWS_RUNNER_SCREEN_AUDIO_APPLICATION_LOOPBACK_CAPTURER_H_
#define FLSPEAK_WINDOWS_RUNNER_SCREEN_AUDIO_APPLICATION_LOOPBACK_CAPTURER_H_

#ifdef _WIN32

#include <atomic>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <mutex>
#include <thread>
#include <vector>

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <audioclient.h>
#include <windows.h>

#include "loopback_capturer.h"

namespace flutter_webrtc_plugin {

// Windows WASAPI implementation of LoopbackCapturer.
//
// - Win10 Build 19041+ (20H1+): uses Application Process Loopback.
//   * target_pid_ == 0: EXCLUDE self PID -> captures system audio without
//     FlSpeak's own playback.
//   * target_pid_ != 0: INCLUDE target PID tree -> isolates window audio.
//     Never falls back to system-wide audio.
// - Win10 < Build 19041 (screen mode only): falls back to standard WASAPI
//   default render endpoint loopback (does not exclude self).
class ApplicationLoopbackCapturer : public LoopbackCapturer {
 public:
  ApplicationLoopbackCapturer();
  ~ApplicationLoopbackCapturer() override;

  // Returns true when running on Windows 10 Build 19041 (20H1) or newer.
  static bool IsProcessLoopbackSupported();

  // Call before Start() to isolate audio from a specific process tree.
  // Pass 0 (default) to capture system audio (excluding self when supported).
  void SetTargetProcessId(DWORD pid) { target_pid_ = pid; }

  // Controls whether screen-mode capture may fall back to standard WASAPI
  // default render loopback when Process Loopback is unavailable.
  // Ignored when target_pid_ != 0 (window mode never falls back).
  void SetAllowSystemFallback(bool allow) { allow_system_fallback_ = allow; }

  bool Start(scoped_refptr<RTCAudioSource> source) override;
  void Stop() override;

 private:
  // Activates VIRTUAL_AUDIO_DEVICE_PROCESS_LOOPBACK (Win10 19041+).
  // Populates mix_format_ and use_event_callback_.
  IAudioClient* TryInitApplicationLoopback();

  // Initializes standard WASAPI default render endpoint loopback (Win7/8/10).
  // Populates mix_format_ and use_event_callback_.
  IAudioClient* TryInitSystemRenderLoopback();

  void ReleaseAudioResources();
  void CaptureThread();
  void FeederThread();

  scoped_refptr<RTCAudioSource> source_;
  std::atomic<bool> running_{false};
  std::thread capture_thread_;
  std::thread feeder_thread_;

  IAudioClient* audio_client_ = nullptr;
  IAudioCaptureClient* capture_client_ = nullptr;
  WAVEFORMATEX* mix_format_ = nullptr;
  bool use_event_callback_ = true;

  // Event signalled by WASAPI (when event-driven) and by Stop() for wakeup.
  HANDLE buffer_ready_event_ = nullptr;

  // Ring buffer decoupling CaptureThread from FeederThread.
  // Always stores 48 kHz, 2-channel interleaved S16LE frames.
  std::mutex ring_mutex_;
  std::vector<int16_t> ring_buf_;
  size_t ring_capacity_frames_ = 0;
  size_t ring_write_frame_ = 0;
  size_t ring_read_frame_ = 0;
  size_t ring_frames_avail_ = 0;

  // 0 = system audio (EXCLUDE self when supported).
  // Non-zero = isolated application audio (INCLUDE mode, no fallback).
  DWORD target_pid_ = 0;
  bool allow_system_fallback_ = true;

  typedef int16_t (*SampleExtractor)(const BYTE*);

  static int16_t ExtractFloat32(const BYTE* ptr) {
    float v = 0.0f;
    std::memcpy(&v, ptr, sizeof(v));
    if (!(v >= -1.0f && v <= 1.0f)) {
      if (v > 1.0f) {
        v = 1.0f;
      } else if (v < -1.0f) {
        v = -1.0f;
      } else {
        // NaN
        return 0;
      }
    }
    const long scaled = std::lrintf(v * 32767.0f);
    if (scaled > 32767L) return 32767;
    if (scaled < -32768L) return -32768;
    return static_cast<int16_t>(scaled);
  }

  static int16_t ExtractInt32(const BYTE* ptr) {
    INT32 v = 0;
    std::memcpy(&v, ptr, sizeof(v));
    return static_cast<int16_t>(v >> 16);
  }

  static int16_t ExtractInt24(const BYTE* ptr) {
    uint32_t u = static_cast<uint32_t>(ptr[0]) |
                 (static_cast<uint32_t>(ptr[1]) << 8) |
                 (static_cast<uint32_t>(ptr[2]) << 16);
    if ((u & 0x00800000U) != 0U) {
      u |= 0xFF000000U;
    }
    return static_cast<int16_t>(static_cast<int32_t>(u) >> 8);
  }

  static int16_t ExtractInt16(const BYTE* ptr) {
    int16_t v = 0;
    std::memcpy(&v, ptr, sizeof(v));
    return v;
  }
};

}  // namespace flutter_webrtc_plugin

#endif  // _WIN32
#endif  // FLSPEAK_WINDOWS_RUNNER_SCREEN_AUDIO_APPLICATION_LOOPBACK_CAPTURER_H_

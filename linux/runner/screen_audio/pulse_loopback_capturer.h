#ifndef FLSPEAK_LINUX_RUNNER_SCREEN_AUDIO_PULSE_LOOPBACK_CAPTURER_H_
#define FLSPEAK_LINUX_RUNNER_SCREEN_AUDIO_PULSE_LOOPBACK_CAPTURER_H_

#ifdef __linux__

#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <mutex>
#include <string>
#include <vector>

#include "loopback_capturer.h"

struct pa_context;
struct pa_server_info;
struct pa_sink_info;
struct pa_stream;
struct pa_threaded_mainloop;

namespace flutter_webrtc_plugin {

// Linux PulseAudio asynchronous loopback capturer (fallback for systems
// without PipeWire).
//
// Uses pa_threaded_mainloop + pa_context + pa_stream instead of pa_simple so
// Stop() disconnects and exits immediately even when module-suspend-on-idle
// suspends the monitor source. Captures the default sink monitor at 48 kHz,
// 2-channel stereo S16LE (whole system audio, does not exclude self).
class PulseLoopbackCapturer : public LoopbackCapturer {
 public:
  explicit PulseLoopbackCapturer(const std::string& source_id);
  ~PulseLoopbackCapturer() override;

  // Returns true iff a PulseAudio daemon accepts a connection within timeout.
  static bool IsAvailable();

  bool Start(scoped_refptr<RTCAudioSource> source) override;
  void Stop() override;

 private:
  void Cleanup();
  void OnStreamRead(pa_stream* stream);

  scoped_refptr<RTCAudioSource> source_;
  std::atomic<bool> running_{false};

  pa_threaded_mainloop* mainloop_ = nullptr;
  bool mainloop_started_ = false;
  pa_context* context_ = nullptr;
  bool context_connected_ = false;
  pa_stream* stream_ = nullptr;

  std::mutex state_mutex_;
  std::condition_variable state_cv_;
  bool context_ready_ = false;
  bool context_failed_ = false;
  bool monitor_resolved_ = false;
  bool stream_ready_ = false;
  bool stream_failed_ = false;
  std::string default_sink_name_;
  std::string monitor_source_name_;

  // Accumulates incoming PCM bytes on the PulseAudio mainloop thread and
  // flushes exact 10 ms stereo S16LE frames to CaptureFrame.
  std::vector<uint8_t> pcm_accum_;

  static void ContextStateCallback(pa_context* c, void* userdata);
  static void ServerInfoCallback(pa_context* c,
                                 const pa_server_info* info,
                                 void* userdata);
  static void SinkInfoCallback(pa_context* c,
                               const pa_sink_info* info,
                               int eol,
                               void* userdata);
  static void StreamStateCallback(pa_stream* s, void* userdata);
  static void StreamReadCallback(pa_stream* s, size_t nbytes, void* userdata);
};

}  // namespace flutter_webrtc_plugin

#endif  // __linux__
#endif  // FLSPEAK_LINUX_RUNNER_SCREEN_AUDIO_PULSE_LOOPBACK_CAPTURER_H_

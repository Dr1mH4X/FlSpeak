#ifndef FLSPEAK_LINUX_RUNNER_SCREEN_AUDIO_PIPEWIRE_LOOPBACK_CAPTURER_H_
#define FLSPEAK_LINUX_RUNNER_SCREEN_AUDIO_PIPEWIRE_LOOPBACK_CAPTURER_H_

#ifdef __linux__

#include <sys/types.h>

#include <atomic>
#include <cstdint>
#include <map>
#include <memory>
#include <string>
#include <utility>
#include <vector>

#include "loopback_capturer.h"

struct pw_context;
struct pw_core;
struct pw_proxy;
struct pw_registry;
struct pw_stream;
struct pw_thread_loop;

namespace flutter_webrtc_plugin {

// Linux PipeWire loopback capturer loaded dynamically via dlopen so builds do
// not take a hard DT_NEEDED dependency on libpipewire-0.3.so.0.
//
// - target_pid > 0 (window mode): dynamically links only Stream/Output/Audio
//   nodes whose application.process.id equals target_pid or is a descendant of
//   target_pid.
// - target_pid == 0 (screen mode): dynamically links all Stream/Output/Audio
//   nodes except this process and its descendants.
//
// Outputs 48 kHz, 2-channel stereo S16LE in 10 ms frames (480 frames).
class PipeWireLoopbackCapturer : public LoopbackCapturer {
 public:
  explicit PipeWireLoopbackCapturer(pid_t target_pid);
  ~PipeWireLoopbackCapturer() override;

  // Returns true iff libpipewire-0.3.so.0 loads at runtime and a PipeWire
  // daemon accepts a connection.
  static bool IsAvailable();

  bool Start(scoped_refptr<RTCAudioSource> source) override;
  void Stop() override;

 private:
  struct Impl;

  void Cleanup();

  pid_t target_pid_ = 0;
  pid_t self_pid_ = 0;
  scoped_refptr<RTCAudioSource> source_;
  std::atomic<bool> running_{false};
  std::unique_ptr<Impl> impl_;
};

}  // namespace flutter_webrtc_plugin

#endif  // __linux__
#endif  // FLSPEAK_LINUX_RUNNER_SCREEN_AUDIO_PIPEWIRE_LOOPBACK_CAPTURER_H_

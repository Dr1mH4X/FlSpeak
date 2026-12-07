#ifndef FLSPEAK_LINUX_RUNNER_SCREEN_AUDIO_SCREEN_AUDIO_CAPABILITIES_H_
#define FLSPEAK_LINUX_RUNNER_SCREEN_AUDIO_SCREEN_AUDIO_CAPABILITIES_H_

#include <string>

namespace flspeak {

struct ScreenAudioCapabilities {
  bool screen_audio_supported = false;
  bool screen_audio_excludes_self = false;
  bool window_audio_supported = false;
  bool window_audio_excludes_self = false;
  std::string unsupported_reason;
  std::string window_unsupported_reason;
  bool has_app_capture_restriction = false;
  std::string backend = "none";
};

// Returns true when the current desktop session runs under Wayland.
bool IsLinuxWaylandSession();

// Returns true iff PipeWire support was compiled in, libpipewire-0.3 loads at
// runtime, and a PipeWire daemon accepts a connection.
bool IsPipeWireAvailable();

// Returns true iff PulseAudio support was compiled in and a PulseAudio daemon
// accepts a connection within timeout.
bool IsPulseAudioAvailable();

// Probes Linux screen-share audio loopback capabilities for the current host.
ScreenAudioCapabilities GetScreenAudioCapabilities();

}  // namespace flspeak

#endif  // FLSPEAK_LINUX_RUNNER_SCREEN_AUDIO_SCREEN_AUDIO_CAPABILITIES_H_

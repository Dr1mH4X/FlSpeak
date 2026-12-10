#ifndef FLSPEAK_WINDOWS_RUNNER_SCREEN_AUDIO_SCREEN_AUDIO_CAPABILITIES_H_
#define FLSPEAK_WINDOWS_RUNNER_SCREEN_AUDIO_SCREEN_AUDIO_CAPABILITIES_H_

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

// Returns true when running on Windows 10 Build 19041 (20H1) or newer.
bool IsWindowsProcessLoopbackSupported();

// Probes Windows screen-share audio loopback capabilities for the current host.
ScreenAudioCapabilities GetScreenAudioCapabilities();

}  // namespace flspeak

#endif  // FLSPEAK_WINDOWS_RUNNER_SCREEN_AUDIO_SCREEN_AUDIO_CAPABILITIES_H_

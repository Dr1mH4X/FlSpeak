#ifndef FLSPEAK_LINUX_RUNNER_SCREEN_AUDIO_SCREEN_AUDIO_LOOPBACK_H_
#define FLSPEAK_LINUX_RUNNER_SCREEN_AUDIO_SCREEN_AUDIO_LOOPBACK_H_

#include <memory>
#include <string>

#include "loopback_capturer.h"

namespace flutter_webrtc_plugin {

// Identifies whether display-media audio capture targets the whole screen or a
// specific window. Window capture never falls back to system-wide audio.
enum class ScreenAudioSourceType {
  kAuto,
  kScreen,
  kWindow,
};

// Creates the Linux PipeWire / PulseAudio loopback capturer without altering
// the upstream LoopbackCapturer base class ABI or header.
std::unique_ptr<LoopbackCapturer> CreateScreenAudioLoopbackCapturer(
    const std::string& source_id,
    ScreenAudioSourceType source_type = ScreenAudioSourceType::kAuto);

}  // namespace flutter_webrtc_plugin

#endif  // FLSPEAK_LINUX_RUNNER_SCREEN_AUDIO_SCREEN_AUDIO_LOOPBACK_H_

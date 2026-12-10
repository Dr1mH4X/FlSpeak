#include "screen_audio_capabilities.h"

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>

namespace flspeak {

bool IsWindowsProcessLoopbackSupported() {
  static const bool supported = []() {
    HMODULE ntdll = GetModuleHandleW(L"ntdll.dll");
    if (!ntdll) return false;
    using RtlGetVersionFn = LONG(WINAPI*)(OSVERSIONINFOW*);
    auto rtl_get_version = reinterpret_cast<RtlGetVersionFn>(
        GetProcAddress(ntdll, "RtlGetVersion"));
    if (!rtl_get_version) return false;
    OSVERSIONINFOW info = {};
    info.dwOSVersionInfoSize = sizeof(info);
    if (rtl_get_version(&info) != 0) return false;
    return info.dwMajorVersion > 10 ||
           (info.dwMajorVersion == 10 && info.dwBuildNumber >= 19041);
  }();
  return supported;
}

ScreenAudioCapabilities GetScreenAudioCapabilities() {
  ScreenAudioCapabilities caps;
  caps.has_app_capture_restriction = false;
  if (IsWindowsProcessLoopbackSupported()) {
    caps.screen_audio_supported = true;
    caps.screen_audio_excludes_self = true;
    caps.window_audio_supported = true;
    caps.window_audio_excludes_self = true;
    caps.backend = "wasapi_process_loopback";
  } else {
    caps.screen_audio_supported = true;
    caps.screen_audio_excludes_self = false;
    caps.window_audio_supported = false;
    caps.window_audio_excludes_self = false;
    caps.window_unsupported_reason = "os_version_too_old";
    caps.backend = "wasapi_system_loopback";
  }
  return caps;
}

}  // namespace flspeak

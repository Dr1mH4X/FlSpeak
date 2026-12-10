#ifdef _WIN32

#include "application_loopback_capturer.h"
#include "screen_audio_loopback.h"

#include <cerrno>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <cwchar>

namespace flutter_webrtc_plugin {

namespace {

// Parses a decimal HWND string without using C++ exceptions (_HAS_EXCEPTIONS=0).
bool ParseWindowHandle(const std::string& source_id, HWND* out_hwnd) {
  if (source_id.empty() || source_id == "0") return false;
  if (source_id[0] < '0' || source_id[0] > '9') return false;

  errno = 0;
  char* end = nullptr;
  const unsigned long long val = std::strtoull(source_id.c_str(), &end, 10);
  if (errno != 0 || end == source_id.c_str() || *end != '\0' || val == 0) {
    return false;
  }

  HWND hwnd = reinterpret_cast<HWND>(static_cast<uintptr_t>(val));
  if (!hwnd || !IsWindow(hwnd)) return false;

  *out_hwnd = hwnd;
  return true;
}

bool IsApplicationFrameHost(DWORD pid) {
  HANDLE proc = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
  if (!proc) return false;

  wchar_t path[MAX_PATH * 4] = {};
  DWORD size = static_cast<DWORD>(sizeof(path) / sizeof(path[0]));
  const BOOL ok = QueryFullProcessImageNameW(proc, 0, path, &size);
  CloseHandle(proc);
  if (!ok || size == 0) return false;

  const wchar_t* filename = std::wcsrchr(path, L'\\');
  filename = filename ? (filename + 1) : path;
  return _wcsicmp(filename, L"ApplicationFrameHost.exe") == 0;
}

struct UwpChildSearch {
  DWORD host_pid = 0;
  DWORD app_pid = 0;
};

BOOL CALLBACK FindCoreWindowChildProc(HWND child, LPARAM lparam) {
  auto* ctx = reinterpret_cast<UwpChildSearch*>(lparam);
  DWORD child_pid = 0;
  GetWindowThreadProcessId(child, &child_pid);
  if (child_pid == 0 || child_pid == ctx->host_pid) {
    return TRUE;
  }

  wchar_t class_name[64] = {};
  const int len = GetClassNameW(
      child, class_name,
      static_cast<int>(sizeof(class_name) / sizeof(class_name[0])));
  if (len > 0 &&
      std::wcscmp(class_name, L"Windows.UI.Core.CoreWindow") == 0) {
    ctx->app_pid = child_pid;
    return FALSE;
  }

  if (ctx->app_pid == 0) {
    ctx->app_pid = child_pid;
  }
  return TRUE;
}

DWORD ResolveWindowPid(HWND hwnd) {
  DWORD pid = 0;
  GetWindowThreadProcessId(hwnd, &pid);
  if (pid == 0) return 0;

  if (IsApplicationFrameHost(pid)) {
    UwpChildSearch search;
    search.host_pid = pid;
    EnumChildWindows(hwnd, FindCoreWindowChildProc,
                     reinterpret_cast<LPARAM>(&search));
    return search.app_pid;
  }

  return pid;
}

}  // namespace

std::unique_ptr<LoopbackCapturer> CreateScreenAudioLoopbackCapturer(
    const std::string& source_id,
    ScreenAudioSourceType source_type) {
  HWND hwnd = nullptr;
  bool is_window = false;
  if (source_type == ScreenAudioSourceType::kWindow) {
    is_window = true;
  } else if (source_type == ScreenAudioSourceType::kScreen) {
    is_window = false;
  } else {
    is_window = ParseWindowHandle(source_id, &hwnd);
  }

  if (is_window) {
    // Window audio strictly requires Process Loopback (Win10 19041+) and a
    // resolvable owning process; never fall back to capturing all system audio.
    if (!ApplicationLoopbackCapturer::IsProcessLoopbackSupported()) {
      return nullptr;
    }
    if (!hwnd && !ParseWindowHandle(source_id, &hwnd)) {
      return nullptr;
    }
    const DWORD pid = ResolveWindowPid(hwnd);
    if (pid == 0) {
      return nullptr;
    }
    auto cap = std::make_unique<ApplicationLoopbackCapturer>();
    cap->SetTargetProcessId(pid);
    cap->SetAllowSystemFallback(false);
    return cap;
  }

  auto cap = std::make_unique<ApplicationLoopbackCapturer>();
  cap->SetTargetProcessId(0);
  cap->SetAllowSystemFallback(true);
  return cap;
}

std::unique_ptr<LoopbackCapturer> CreateLoopbackCapturer(
    const std::string& source_id) {
  return CreateScreenAudioLoopbackCapturer(source_id,
                                           ScreenAudioSourceType::kAuto);
}

}  // namespace flutter_webrtc_plugin

#endif  // _WIN32

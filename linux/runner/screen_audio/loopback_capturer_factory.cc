#include "screen_audio_loopback.h"

#include <cctype>
#include <cerrno>
#include <cstdlib>
#include <cstring>
#include <mutex>

#if defined(__linux__) && defined(HAVE_LIBPIPEWIRE)
#include "pipewire_loopback_capturer.h"
#endif

#if defined(__linux__) && defined(HAVE_LIBPULSE)
#include "pulse_loopback_capturer.h"
#endif

// Include X11 headers last so Xlib macros (None, Bool, Status, True, False)
// cannot interfere with C++ or WebRTC headers.
#if defined(__linux__) && defined(HAVE_X11)
#include <X11/Xatom.h>
#include <X11/Xlib.h>
#endif

namespace flutter_webrtc_plugin {

namespace {

#if defined(__linux__) && defined(HAVE_LIBPIPEWIRE)
bool AsciiEqualsIgnoreCase(const char* a, const char* b) {
  if (a == nullptr || b == nullptr) return false;
  while (*a != '\0' && *b != '\0') {
    if (std::tolower(static_cast<unsigned char>(*a)) !=
        std::tolower(static_cast<unsigned char>(*b))) {
      return false;
    }
    ++a;
    ++b;
  }
  return *a == '\0' && *b == '\0';
}

bool IsWaylandSession() {
  const char* wayland_display = std::getenv("WAYLAND_DISPLAY");
  if (wayland_display != nullptr && wayland_display[0] != '\0') {
    return true;
  }
  const char* session_type = std::getenv("XDG_SESSION_TYPE");
  if (AsciiEqualsIgnoreCase(session_type, "wayland")) {
    return true;
  }
  return false;
}

#if defined(HAVE_X11)
int IgnoreX11Error(Display* /*display*/, XErrorEvent* /*event*/) {
  return 0;
}

pid_t ResolveX11WindowPid(const std::string& source_id) {
  if (source_id.empty() || source_id == "0") return 0;

  errno = 0;
  char* end = nullptr;
  const unsigned long long win_val = std::strtoull(source_id.c_str(), &end, 0);
  if (errno != 0 || end == source_id.c_str() || *end != '\0' || win_val == 0) {
    return 0;
  }

  static std::mutex x11_mutex;
  std::lock_guard<std::mutex> lock(x11_mutex);

  Display* display = XOpenDisplay(nullptr);
  if (!display) return 0;

  auto prev_handler = XSetErrorHandler(IgnoreX11Error);

  pid_t pid = 0;
  Atom pid_atom = XInternAtom(display, "_NET_WM_PID", True);
  if (pid_atom != None) {
    Atom actual_type = None;
    int actual_format = 0;
    unsigned long nitems = 0;
    unsigned long bytes_after = 0;
    unsigned char* prop = nullptr;

    const int status = XGetWindowProperty(
        display, static_cast<Window>(win_val), pid_atom, 0, 1, False,
        XA_CARDINAL, &actual_type, &actual_format, &nitems, &bytes_after,
        &prop);
    if (status == Success && actual_type == XA_CARDINAL &&
        actual_format == 32 && nitems >= 1 && prop != nullptr) {
      const unsigned long raw_pid = *reinterpret_cast<unsigned long*>(prop);
      if (raw_pid > 0) {
        pid = static_cast<pid_t>(raw_pid);
      }
    }
    if (prop) {
      XFree(prop);
    }
  }

  XSync(display, False);
  XSetErrorHandler(prev_handler);
  XCloseDisplay(display);
  return pid;
}
#endif  // HAVE_X11
#endif  // __linux__ && HAVE_LIBPIPEWIRE

}  // namespace

std::unique_ptr<LoopbackCapturer> CreateScreenAudioLoopbackCapturer(
    const std::string& source_id,
    ScreenAudioSourceType source_type) {
#if defined(__linux__) && defined(HAVE_LIBPIPEWIRE)
  const bool pipewire_available = PipeWireLoopbackCapturer::IsAvailable();
  if (source_type == ScreenAudioSourceType::kWindow) {
    // Window audio strictly requires PipeWire + X11 _NET_WM_PID. Never fall
    // back to capturing all system audio.
    if (!pipewire_available || IsWaylandSession()) {
      return nullptr;
    }
#if defined(HAVE_X11)
    const pid_t pid = ResolveX11WindowPid(source_id);
    if (pid <= 0) {
      return nullptr;
    }
    return std::unique_ptr<LoopbackCapturer>(new PipeWireLoopbackCapturer(pid));
#else
    (void)source_id;
    return nullptr;
#endif
  }

  if (pipewire_available) {
    if (source_type == ScreenAudioSourceType::kAuto && !IsWaylandSession() &&
        source_id != "0") {
#if defined(HAVE_X11)
      const pid_t pid = ResolveX11WindowPid(source_id);
      if (pid > 0) {
        return std::unique_ptr<LoopbackCapturer>(
            new PipeWireLoopbackCapturer(pid));
      }
#endif
    }
    // Screen mode on PipeWire: capture all outputs except self PID tree.
    return std::unique_ptr<LoopbackCapturer>(new PipeWireLoopbackCapturer(0));
  }
#else
  if (source_type == ScreenAudioSourceType::kWindow) {
    (void)source_id;
    return nullptr;
  }
#endif

#if defined(__linux__) && defined(HAVE_LIBPULSE)
  if (source_type != ScreenAudioSourceType::kWindow &&
      PulseLoopbackCapturer::IsAvailable()) {
    return std::unique_ptr<LoopbackCapturer>(
        new PulseLoopbackCapturer(source_id));
  }
#else
  (void)source_id;
  (void)source_type;
#endif

  return nullptr;
}

std::unique_ptr<LoopbackCapturer> CreateLoopbackCapturer(
    const std::string& source_id) {
  return CreateScreenAudioLoopbackCapturer(source_id,
                                           ScreenAudioSourceType::kAuto);
}

}  // namespace flutter_webrtc_plugin

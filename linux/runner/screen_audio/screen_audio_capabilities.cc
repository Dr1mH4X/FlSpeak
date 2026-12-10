#include "screen_audio_capabilities.h"

#include <cctype>
#include <chrono>
#include <condition_variable>
#include <cstdlib>
#include <cstring>
#include <mutex>

#if defined(__linux__) && defined(HAVE_LIBPIPEWIRE)
#include <dlfcn.h>

#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Wmissing-field-initializers"
#include <pipewire/pipewire.h>
#pragma GCC diagnostic pop
#endif

#if defined(__linux__) && defined(HAVE_LIBPULSE)
#include <pulse/pulseaudio.h>
#endif

namespace flspeak {

namespace {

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

#if defined(__linux__) && defined(HAVE_LIBPIPEWIRE)
struct PipeWireProbeApi {
  void* handle = nullptr;
  bool loaded = false;

  void (*init)(int*, char***) = nullptr;
  pw_thread_loop* (*thread_loop_new)(const char*, const spa_dict*) = nullptr;
  void (*thread_loop_destroy)(pw_thread_loop*) = nullptr;
  pw_loop* (*thread_loop_get_loop)(pw_thread_loop*) = nullptr;
  pw_context* (*context_new)(pw_loop*, pw_properties*, size_t) = nullptr;
  void (*context_destroy)(pw_context*) = nullptr;
  pw_core* (*context_connect)(pw_context*, pw_properties*, size_t) = nullptr;
  int (*core_disconnect)(pw_core*) = nullptr;
};

template <typename Fn>
bool LoadPipeWireSymbol(void* handle, const char* name, Fn* out) {
  void* sym = dlsym(handle, name);
  if (!sym) return false;
  *out = reinterpret_cast<Fn>(sym);
  return true;
}

const PipeWireProbeApi* GetPipeWireProbeApi() {
  static PipeWireProbeApi api;
  static std::once_flag once;
  std::call_once(once, []() {
    api.handle = dlopen("libpipewire-0.3.so.0", RTLD_LAZY | RTLD_LOCAL);
    if (!api.handle) {
      api.handle = dlopen("libpipewire-0.3.so", RTLD_LAZY | RTLD_LOCAL);
    }
    if (!api.handle) return;

    const bool ok =
        LoadPipeWireSymbol(api.handle, "pw_init", &api.init) &&
        LoadPipeWireSymbol(api.handle, "pw_thread_loop_new",
                           &api.thread_loop_new) &&
        LoadPipeWireSymbol(api.handle, "pw_thread_loop_destroy",
                           &api.thread_loop_destroy) &&
        LoadPipeWireSymbol(api.handle, "pw_thread_loop_get_loop",
                           &api.thread_loop_get_loop) &&
        LoadPipeWireSymbol(api.handle, "pw_context_new", &api.context_new) &&
        LoadPipeWireSymbol(api.handle, "pw_context_destroy",
                           &api.context_destroy) &&
        LoadPipeWireSymbol(api.handle, "pw_context_connect",
                           &api.context_connect) &&
        LoadPipeWireSymbol(api.handle, "pw_core_disconnect",
                           &api.core_disconnect);

    if (!ok) {
      dlclose(api.handle);
      api.handle = nullptr;
      return;
    }

    api.init(nullptr, nullptr);
    api.loaded = true;
  });
  return api.loaded ? &api : nullptr;
}
#endif  // __linux__ && HAVE_LIBPIPEWIRE

#if defined(__linux__) && defined(HAVE_LIBPULSE)
struct PulseProbeState {
  std::mutex mutex;
  std::condition_variable cv;
  bool ready = false;
  bool failed = false;
};

void PulseProbeContextStateCallback(pa_context* c, void* userdata) {
  auto* st = static_cast<PulseProbeState*>(userdata);
  const pa_context_state_t state = pa_context_get_state(c);
  if (state == PA_CONTEXT_READY) {
    std::lock_guard<std::mutex> lock(st->mutex);
    st->ready = true;
    st->cv.notify_all();
  } else if (state == PA_CONTEXT_FAILED || state == PA_CONTEXT_TERMINATED) {
    std::lock_guard<std::mutex> lock(st->mutex);
    st->failed = true;
    st->cv.notify_all();
  }
}
#endif  // __linux__ && HAVE_LIBPULSE

}  // namespace

bool IsLinuxWaylandSession() {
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

bool IsPipeWireAvailable() {
#if defined(__linux__) && defined(HAVE_LIBPIPEWIRE)
  const PipeWireProbeApi* api = GetPipeWireProbeApi();
  if (!api) return false;

  pw_thread_loop* loop = api->thread_loop_new("flspeak_pw_probe", nullptr);
  if (!loop) return false;

  pw_context* ctx =
      api->context_new(api->thread_loop_get_loop(loop), nullptr, 0);
  if (!ctx) {
    api->thread_loop_destroy(loop);
    return false;
  }

  pw_core* core = api->context_connect(ctx, nullptr, 0);
  const bool available = (core != nullptr);

  if (core) api->core_disconnect(core);
  api->context_destroy(ctx);
  api->thread_loop_destroy(loop);
  return available;
#else
  return false;
#endif
}

bool IsPulseAudioAvailable() {
#if defined(__linux__) && defined(HAVE_LIBPULSE)
  pa_threaded_mainloop* ml = pa_threaded_mainloop_new();
  if (!ml) return false;

  pa_context* ctx =
      pa_context_new(pa_threaded_mainloop_get_api(ml), "flspeak_pulse_probe");
  if (!ctx) {
    pa_threaded_mainloop_free(ml);
    return false;
  }

  PulseProbeState state;
  pa_context_set_state_callback(ctx, PulseProbeContextStateCallback, &state);

  if (pa_context_connect(ctx, nullptr, PA_CONTEXT_NOAUTOSPAWN, nullptr) < 0) {
    pa_context_set_state_callback(ctx, nullptr, nullptr);
    pa_context_unref(ctx);
    pa_threaded_mainloop_free(ml);
    return false;
  }

  if (pa_threaded_mainloop_start(ml) < 0) {
    pa_context_set_state_callback(ctx, nullptr, nullptr);
    pa_context_disconnect(ctx);
    pa_context_unref(ctx);
    pa_threaded_mainloop_free(ml);
    return false;
  }

  {
    std::unique_lock<std::mutex> lock(state.mutex);
    state.cv.wait_for(lock, std::chrono::seconds(2),
                      [&state]() { return state.ready || state.failed; });
  }

  pa_threaded_mainloop_lock(ml);
  pa_context_set_state_callback(ctx, nullptr, nullptr);
  pa_context_disconnect(ctx);
  pa_context_unref(ctx);
  pa_threaded_mainloop_unlock(ml);
  pa_threaded_mainloop_stop(ml);
  pa_threaded_mainloop_free(ml);

  return state.ready && !state.failed;
#else
  return false;
#endif
}

ScreenAudioCapabilities GetScreenAudioCapabilities() {
  ScreenAudioCapabilities caps;
  caps.has_app_capture_restriction = false;

  if (IsPipeWireAvailable()) {
    caps.backend = "pipewire";
    caps.screen_audio_supported = true;
    caps.screen_audio_excludes_self = true;
    if (IsLinuxWaylandSession()) {
      caps.window_audio_supported = false;
      caps.window_audio_excludes_self = false;
      caps.window_unsupported_reason = "wayland_portal";
    } else {
#if defined(HAVE_X11)
      caps.window_audio_supported = true;
      caps.window_audio_excludes_self = true;
#else
      caps.window_audio_supported = false;
      caps.window_audio_excludes_self = false;
      caps.window_unsupported_reason = "no_x11";
#endif
    }
    return caps;
  }

  if (IsPulseAudioAvailable()) {
    caps.backend = "pulseaudio";
    caps.screen_audio_supported = true;
    caps.screen_audio_excludes_self = false;
    caps.window_audio_supported = false;
    caps.window_audio_excludes_self = false;
    caps.window_unsupported_reason = "no_pipewire";
    return caps;
  }

  caps.backend = "none";
  caps.screen_audio_supported = false;
  caps.screen_audio_excludes_self = false;
  caps.window_audio_supported = false;
  caps.window_audio_excludes_self = false;
  caps.unsupported_reason = "no_audio_backend";
  caps.window_unsupported_reason = "no_audio_backend";
  return caps;
}

}  // namespace flspeak

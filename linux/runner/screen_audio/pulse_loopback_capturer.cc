// Linux PulseAudio asynchronous loopback capturer.
//
// Fallback for systems where PipeWire is unavailable. Uses pa_threaded_mainloop
// + pa_stream instead of pa_simple so Stop() never blocks when
// module-suspend-on-idle suspends the monitor source.

#if defined(__linux__) && defined(HAVE_LIBPULSE)

#include "pulse_loopback_capturer.h"

#include <pulse/pulseaudio.h>

#include <chrono>
#include <cstddef>
#include <iostream>

namespace flutter_webrtc_plugin {

namespace {

constexpr int kBitsPerSample = 16;
constexpr int kSampleRate = 48000;
constexpr size_t kChannels = 2;
constexpr size_t kFramesPer10ms = kSampleRate / 100;  // 480
constexpr size_t kFrameBytes = kFramesPer10ms * kChannels * sizeof(int16_t);
constexpr auto kHandshakeTimeout = std::chrono::seconds(3);

struct ProbeState {
  std::mutex mutex;
  std::condition_variable cv;
  bool ready = false;
  bool failed = false;
};

void ProbeContextStateCallback(pa_context* c, void* userdata) {
  auto* st = static_cast<ProbeState*>(userdata);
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

}  // namespace

// ---------------------------------------------------------------------------
// PulseLoopbackCapturer
// ---------------------------------------------------------------------------

PulseLoopbackCapturer::PulseLoopbackCapturer(const std::string& /*source_id*/) {
}

PulseLoopbackCapturer::~PulseLoopbackCapturer() {
  Stop();
}

bool PulseLoopbackCapturer::IsAvailable() {
  pa_threaded_mainloop* ml = pa_threaded_mainloop_new();
  if (!ml) return false;

  pa_context* ctx =
      pa_context_new(pa_threaded_mainloop_get_api(ml), "flspeak_pulse_probe");
  if (!ctx) {
    pa_threaded_mainloop_free(ml);
    return false;
  }

  ProbeState state;
  pa_context_set_state_callback(ctx, ProbeContextStateCallback, &state);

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
}

void PulseLoopbackCapturer::ContextStateCallback(pa_context* c,
                                                 void* userdata) {
  auto* self = static_cast<PulseLoopbackCapturer*>(userdata);
  const pa_context_state_t state = pa_context_get_state(c);
  if (state == PA_CONTEXT_READY) {
    std::lock_guard<std::mutex> lock(self->state_mutex_);
    self->context_ready_ = true;
    self->state_cv_.notify_all();
  } else if (state == PA_CONTEXT_FAILED || state == PA_CONTEXT_TERMINATED) {
    std::lock_guard<std::mutex> lock(self->state_mutex_);
    self->context_failed_ = true;
    self->state_cv_.notify_all();
  }
}

void PulseLoopbackCapturer::SinkInfoCallback(pa_context* /*c*/,
                                             const pa_sink_info* info,
                                             int eol,
                                             void* userdata) {
  auto* self = static_cast<PulseLoopbackCapturer*>(userdata);
  if (eol != 0) {
    std::lock_guard<std::mutex> lock(self->state_mutex_);
    self->monitor_resolved_ = true;
    self->state_cv_.notify_all();
    return;
  }
  if (info && info->monitor_source_name) {
    std::lock_guard<std::mutex> lock(self->state_mutex_);
    self->monitor_source_name_ = info->monitor_source_name;
  }
}

void PulseLoopbackCapturer::ServerInfoCallback(pa_context* c,
                                               const pa_server_info* info,
                                               void* userdata) {
  auto* self = static_cast<PulseLoopbackCapturer*>(userdata);
  if (!info || !info->default_sink_name) {
    std::lock_guard<std::mutex> lock(self->state_mutex_);
    self->monitor_resolved_ = true;
    self->state_cv_.notify_all();
    return;
  }

  {
    std::lock_guard<std::mutex> lock(self->state_mutex_);
    self->default_sink_name_ = info->default_sink_name;
  }

  pa_operation* op = pa_context_get_sink_info_by_name(
      c, info->default_sink_name, SinkInfoCallback, self);
  if (op) {
    pa_operation_unref(op);
  } else {
    std::lock_guard<std::mutex> lock(self->state_mutex_);
    self->monitor_resolved_ = true;
    self->state_cv_.notify_all();
  }
}

void PulseLoopbackCapturer::StreamStateCallback(pa_stream* s, void* userdata) {
  auto* self = static_cast<PulseLoopbackCapturer*>(userdata);
  const pa_stream_state_t state = pa_stream_get_state(s);
  if (state == PA_STREAM_READY) {
    std::lock_guard<std::mutex> lock(self->state_mutex_);
    self->stream_ready_ = true;
    self->state_cv_.notify_all();
  } else if (state == PA_STREAM_FAILED || state == PA_STREAM_TERMINATED) {
    std::lock_guard<std::mutex> lock(self->state_mutex_);
    self->stream_failed_ = true;
    self->state_cv_.notify_all();
  }
}

void PulseLoopbackCapturer::StreamReadCallback(pa_stream* s,
                                               size_t /*nbytes*/,
                                               void* userdata) {
  auto* self = static_cast<PulseLoopbackCapturer*>(userdata);
  self->OnStreamRead(s);
}

void PulseLoopbackCapturer::OnStreamRead(pa_stream* stream) {
  for (;;) {
    const void* data = nullptr;
    size_t nbytes = 0;
    if (pa_stream_peek(stream, &data, &nbytes) < 0) {
      break;
    }
    if (nbytes == 0) {
      break;
    }

    if (running_.load() && source_) {
      if (data != nullptr) {
        const auto* bytes = static_cast<const uint8_t*>(data);
        pcm_accum_.insert(pcm_accum_.end(), bytes, bytes + nbytes);
      } else {
        // Hole in the recording stream: fill with silence.
        pcm_accum_.insert(pcm_accum_.end(), nbytes, uint8_t{0});
      }

      size_t offset = 0;
      while (pcm_accum_.size() - offset >= kFrameBytes) {
        if (!running_.load()) break;
        source_->CaptureFrame(pcm_accum_.data() + offset, kBitsPerSample,
                              kSampleRate, kChannels, kFramesPer10ms);
        offset += kFrameBytes;
      }
      if (offset > 0) {
        pcm_accum_.erase(
            pcm_accum_.begin(),
            pcm_accum_.begin() + static_cast<std::ptrdiff_t>(offset));
      }
    }

    pa_stream_drop(stream);
  }
}

bool PulseLoopbackCapturer::Start(scoped_refptr<RTCAudioSource> source) {
  if (running_.load()) return true;

  source_ = source;
  {
    std::lock_guard<std::mutex> lock(state_mutex_);
    context_ready_ = false;
    context_failed_ = false;
    monitor_resolved_ = false;
    stream_ready_ = false;
    stream_failed_ = false;
    default_sink_name_.clear();
    monitor_source_name_.clear();
  }
  pcm_accum_.clear();

  mainloop_ = pa_threaded_mainloop_new();
  if (!mainloop_) {
    Cleanup();
    return false;
  }

  context_ = pa_context_new(pa_threaded_mainloop_get_api(mainloop_),
                            "flutter_webrtc");
  if (!context_) {
    Cleanup();
    return false;
  }

  pa_context_set_state_callback(context_, ContextStateCallback, this);

  if (pa_context_connect(context_, nullptr, PA_CONTEXT_NOFLAGS, nullptr) < 0) {
    std::cerr << "[LoopbackCapturer] pa_context_connect failed: "
              << pa_strerror(pa_context_errno(context_)) << "\n";
    Cleanup();
    return false;
  }
  context_connected_ = true;

  if (pa_threaded_mainloop_start(mainloop_) < 0) {
    Cleanup();
    return false;
  }
  mainloop_started_ = true;

  // Wait for context ready.
  {
    std::unique_lock<std::mutex> lock(state_mutex_);
    state_cv_.wait_for(lock, kHandshakeTimeout, [this]() {
      return context_ready_ || context_failed_;
    });
    if (!context_ready_ || context_failed_) {
      std::cerr << "[LoopbackCapturer] PulseAudio context failed to connect.\n";
      lock.unlock();
      Cleanup();
      return false;
    }
  }

  // Resolve default sink monitor source.
  pa_threaded_mainloop_lock(mainloop_);
  pa_operation* info_op =
      pa_context_get_server_info(context_, ServerInfoCallback, this);
  if (info_op) {
    pa_operation_unref(info_op);
  }
  pa_threaded_mainloop_unlock(mainloop_);

  if (!info_op) {
    Cleanup();
    return false;
  }

  std::string monitor_name;
  {
    std::unique_lock<std::mutex> lock(state_mutex_);
    state_cv_.wait_for(lock, kHandshakeTimeout, [this]() {
      return monitor_resolved_ || context_failed_;
    });
    if (!monitor_source_name_.empty()) {
      monitor_name = monitor_source_name_;
    } else if (!default_sink_name_.empty()) {
      monitor_name = default_sink_name_ + ".monitor";
    }
  }

  if (monitor_name.empty()) {
    std::cerr << "[LoopbackCapturer] Could not resolve default sink monitor.\n";
    Cleanup();
    return false;
  }

  const pa_sample_spec ss = {
      PA_SAMPLE_S16LE,
      static_cast<uint32_t>(kSampleRate),
      static_cast<uint8_t>(kChannels),
  };

  pa_buffer_attr attr;
  attr.maxlength = static_cast<uint32_t>(-1);
  attr.tlength = static_cast<uint32_t>(-1);
  attr.prebuf = static_cast<uint32_t>(-1);
  attr.minreq = static_cast<uint32_t>(-1);
  attr.fragsize = static_cast<uint32_t>(kFrameBytes);

  running_.store(true);

  pa_threaded_mainloop_lock(mainloop_);
  stream_ = pa_stream_new(context_, "System audio loopback", &ss, nullptr);
  if (!stream_) {
    pa_threaded_mainloop_unlock(mainloop_);
    running_.store(false);
    Cleanup();
    return false;
  }

  pa_stream_set_state_callback(stream_, StreamStateCallback, this);
  pa_stream_set_read_callback(stream_, StreamReadCallback, this);

  const int connect_rc = pa_stream_connect_record(
      stream_, monitor_name.c_str(), &attr, PA_STREAM_ADJUST_LATENCY);
  pa_threaded_mainloop_unlock(mainloop_);

  if (connect_rc < 0) {
    std::cerr << "[LoopbackCapturer] pa_stream_connect_record failed on '"
              << monitor_name << "'.\n";
    running_.store(false);
    Cleanup();
    return false;
  }

  {
    std::unique_lock<std::mutex> lock(state_mutex_);
    state_cv_.wait_for(lock, kHandshakeTimeout, [this]() {
      return stream_ready_ || stream_failed_ || context_failed_;
    });
    if (!stream_ready_ || stream_failed_ || context_failed_) {
      std::cerr << "[LoopbackCapturer] PulseAudio record stream failed.\n";
      lock.unlock();
      running_.store(false);
      Cleanup();
      return false;
    }
  }

  return true;
}

void PulseLoopbackCapturer::Stop() {
  if (!running_.exchange(false)) return;
  Cleanup();
}

void PulseLoopbackCapturer::Cleanup() {
  if (mainloop_) {
    if (mainloop_started_) {
      pa_threaded_mainloop_lock(mainloop_);
    }
    if (stream_) {
      pa_stream_set_read_callback(stream_, nullptr, nullptr);
      pa_stream_set_state_callback(stream_, nullptr, nullptr);
      pa_stream_disconnect(stream_);
      pa_stream_unref(stream_);
      stream_ = nullptr;
    }
    if (context_) {
      pa_context_set_state_callback(context_, nullptr, nullptr);
      if (context_connected_) {
        pa_context_disconnect(context_);
        context_connected_ = false;
      }
      pa_context_unref(context_);
      context_ = nullptr;
    }
    if (mainloop_started_) {
      pa_threaded_mainloop_unlock(mainloop_);
      pa_threaded_mainloop_stop(mainloop_);
      mainloop_started_ = false;
    }
    pa_threaded_mainloop_free(mainloop_);
    mainloop_ = nullptr;
  }
  pcm_accum_.clear();
  source_ = nullptr;
}

}  // namespace flutter_webrtc_plugin

#endif  // __linux__ && HAVE_LIBPULSE

#include "flutter_screen_capture.h"
#include "flutter_utf8_sanitize.h"
#include "screen_audio_loopback.h"

#include "task_runner.h"

#include <chrono>
#include <iostream>
#include <unordered_map>

#ifdef _WIN32
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>

#include "hdr_screen_capturer.h"
#endif

namespace flutter_webrtc_plugin {

namespace {

// Per-instance loopback audio and custom HDR screen-capturer state kept
// outside FlutterScreenCapture's class layout so this translation unit
// preserves exact ABI compatibility with upstream flutter_screen_capture.h.
struct LoopbackSessionState {
  std::mutex mutex;
  scoped_refptr<RTCDesktopCapturer> video_capturer;
  scoped_refptr<RTCVideoCapturer> custom_video_capturer;
  std::vector<scoped_refptr<RTCVideoCapturer>> active_custom_capturers;
  std::unique_ptr<LoopbackCapturer> capturer;
  scoped_refptr<RTCAudioSource> audio_source;
};

std::mutex& LoopbackStateMapMutex() {
  static auto* m = new std::mutex();
  return *m;
}

std::unordered_map<const FlutterScreenCapture*,
                   std::shared_ptr<LoopbackSessionState>>&
LoopbackStateMap() {
  static auto* map =
      new std::unordered_map<const FlutterScreenCapture*,
                             std::shared_ptr<LoopbackSessionState>>();
  return *map;
}

std::shared_ptr<LoopbackSessionState> GetOrCreateLoopbackState(
    const FlutterScreenCapture* instance) {
  std::lock_guard<std::mutex> lock(LoopbackStateMapMutex());
  auto& map = LoopbackStateMap();
  auto it = map.find(instance);
  if (it != map.end()) {
    return it->second;
  }
  auto state = std::make_shared<LoopbackSessionState>();
  map.emplace(instance, state);
  return state;
}

std::shared_ptr<LoopbackSessionState> FindLoopbackState(
    const FlutterScreenCapture* instance) {
  std::lock_guard<std::mutex> lock(LoopbackStateMapMutex());
  auto& map = LoopbackStateMap();
  auto it = map.find(instance);
  return (it != map.end()) ? it->second : nullptr;
}

void StopLoopbackState(const std::shared_ptr<LoopbackSessionState>& state,
                       const RTCDesktopCapturer* expected_video_capturer,
                       const RTCVideoCapturer* expected_custom_capturer = nullptr) {
  if (!state) return;
  std::unique_ptr<LoopbackCapturer> capturer;
  scoped_refptr<RTCAudioSource> source;
  scoped_refptr<RTCDesktopCapturer> dropped_video_capturer;
  scoped_refptr<RTCVideoCapturer> dropped_custom_capturer;
  scoped_refptr<RTCVideoCapturer> dropped_active_custom;
  {
    std::lock_guard<std::mutex> lock(state->mutex);
    if (expected_custom_capturer != nullptr) {
      for (auto it = state->active_custom_capturers.begin();
           it != state->active_custom_capturers.end(); ++it) {
        if (it->get() == expected_custom_capturer) {
          dropped_active_custom = std::move(*it);
          state->active_custom_capturers.erase(it);
          break;
        }
      }
      if (state->custom_video_capturer.get() != expected_custom_capturer) {
        return;
      }
    } else if (expected_video_capturer != nullptr &&
               state->video_capturer.get() != expected_video_capturer) {
      return;
    }
    capturer = std::move(state->capturer);
    source = std::move(state->audio_source);
    dropped_video_capturer = std::move(state->video_capturer);
    dropped_custom_capturer = std::move(state->custom_video_capturer);
  }
  if (capturer) {
    capturer->Stop();
    capturer.reset();
  }
  source = nullptr;
  dropped_video_capturer = nullptr;
  dropped_custom_capturer = nullptr;
  dropped_active_custom = nullptr;
}

void StopAndRemoveLoopbackState(const FlutterScreenCapture* instance) {
  std::shared_ptr<LoopbackSessionState> state;
  {
    std::lock_guard<std::mutex> lock(LoopbackStateMapMutex());
    auto& map = LoopbackStateMap();
    auto it = map.find(instance);
    if (it != map.end()) {
      state = std::move(it->second);
      map.erase(it);
    }
  }
  StopLoopbackState(state, nullptr);
  if (state) {
    std::vector<scoped_refptr<RTCVideoCapturer>> custom_capturers;
    {
      std::lock_guard<std::mutex> lock(state->mutex);
      custom_capturers.swap(state->active_custom_capturers);
    }
    for (auto& capturer : custom_capturers) {
      if (capturer.get()) {
        capturer->StopCapture();
      }
    }
  }
}

// Waits, for a bounded time, until `capturer` holds the only reference left,
// so that the capturer is destroyed on the calling thread when this returns
// rather than on whichever thread happens to let go of it last. Callers move
// their reference in, so that `capturer` is the caller's only one.
void ReleaseOnCurrentThread(scoped_refptr<RTCDesktopCapturer> capturer) {
  const auto deadline =
      std::chrono::steady_clock::now() + std::chrono::seconds(2);
  while (std::chrono::steady_clock::now() < deadline) {
    // AddRef returns the new count, so 2 means `capturer` is the only owner.
    const int count = capturer->AddRef();
    capturer->Release();
    if (count <= 2) {
      break;
    }
    std::this_thread::sleep_for(std::chrono::milliseconds(5));
  }
}

}  // namespace

// libwebrtc keeps raw pointers to its media list and capturer observers. It
// checks them on one thread and calls them on the signaling thread, without
// synchronization, and it can still call them while the plugin is torn down
// (for example, a thumbnail finishing, or a capturer stopping when the
// factory is released). Clearing the pointer with DeRegister...Observer() is
// not safe for the same reason. So libwebrtc is given this proxy instead of
// the FlutterScreenCapture itself. Detach() turns every later call into a
// no-op, and the proxy is intentionally never freed.
class FlutterScreenCapture::ObserverProxy : public MediaListObserver,
                                            public DesktopCapturerObserver {
 public:
  explicit ObserverProxy(FlutterScreenCapture* target) : target_(target) {}

  // Waits for a call in progress to return.
  void Detach() {
    std::lock_guard<std::mutex> lock(mutex_);
    target_ = nullptr;
  }

  void OnMediaSourceAdded(scoped_refptr<MediaSource> source) override {
    std::lock_guard<std::mutex> lock(mutex_);
    if (target_) {
      target_->OnMediaSourceAdded(source);
    }
  }

  void OnMediaSourceRemoved(scoped_refptr<MediaSource> source) override {
    std::lock_guard<std::mutex> lock(mutex_);
    if (target_) {
      target_->OnMediaSourceRemoved(source);
    }
  }

  void OnMediaSourceNameChanged(scoped_refptr<MediaSource> source) override {
    std::lock_guard<std::mutex> lock(mutex_);
    if (target_) {
      target_->OnMediaSourceNameChanged(source);
    }
  }

  void OnMediaSourceThumbnailChanged(
      scoped_refptr<MediaSource> source) override {
    std::lock_guard<std::mutex> lock(mutex_);
    if (target_) {
      target_->OnMediaSourceThumbnailChanged(source);
    }
  }

  void OnStart(scoped_refptr<RTCDesktopCapturer> capturer) override {
    std::lock_guard<std::mutex> lock(mutex_);
    if (target_) {
      target_->OnStart(capturer);
    }
  }

  void OnPaused(scoped_refptr<RTCDesktopCapturer> capturer) override {
    std::lock_guard<std::mutex> lock(mutex_);
    if (target_) {
      target_->OnPaused(capturer);
    }
  }

  void OnStop(scoped_refptr<RTCDesktopCapturer> capturer) override {
    std::lock_guard<std::mutex> lock(mutex_);
    if (target_) {
      target_->OnStop(capturer);
    }
  }

  void OnError(scoped_refptr<RTCDesktopCapturer> capturer) override {
    std::lock_guard<std::mutex> lock(mutex_);
    if (target_) {
      target_->OnError(capturer);
    }
  }

 private:
  std::mutex mutex_;
  FlutterScreenCapture* target_;
};

FlutterScreenCapture::FlutterScreenCapture(FlutterWebRTCBase* base)
    : base_(base), observer_proxy_(new ObserverProxy(this)) {
  // Started here rather than in the initializer list, so that every member
  // the loop uses is constructed first.
  worker_thread_ = std::thread([this] { WorkerLoop(); });
}

FlutterScreenCapture::~FlutterScreenCapture() {
  closing_ = true;

  // From here on libwebrtc callbacks no longer reach this object.
  observer_proxy_->Detach();

  // Stop any active loopback audio capturer before releasing video capturers
  // and worker threads.
  StopAndRemoveLoopbackState(this);

  // Stop the capturers that are still running, so that their capture loops
  // end now. They are destroyed later, when the factory is released, and
  // that joins each capture thread.
  std::vector<scoped_refptr<RTCDesktopCapturer>> capturers;
  {
    std::lock_guard<std::mutex> lock(capturers_mutex_);
    capturers.swap(active_capturers_);
  }
  for (auto& capturer : capturers) {
    capturer->Stop();
  }

  StopWorker();
}

void FlutterScreenCapture::StopWorker() {
  {
    std::lock_guard<std::mutex> lock(worker_mutex_);
    worker_stopping_ = true;
  }
  worker_cv_.notify_all();
#ifdef _WIN32
  // The task in progress may be enumerating or capturing windows of this
  // process, which sends messages to this thread and waits for the answer.
  // Keep answering sent messages until the worker is done. Posted messages
  // are left in the queue.
  while (!worker_exited_) {
    MsgWaitForMultipleObjects(0, nullptr, FALSE, 10, QS_SENDMESSAGE);
    MSG msg;
    PeekMessage(&msg, nullptr, 0, 0, PM_NOREMOVE | PM_QS_SENDMESSAGE);
  }
#endif
  if (worker_thread_.joinable()) {
    worker_thread_.join();
  }
}

void FlutterScreenCapture::PostToWorker(std::function<void()> task) {
  {
    std::lock_guard<std::mutex> lock(worker_mutex_);
    if (worker_stopping_) {
      return;
    }
    worker_tasks_.push_back(std::move(task));
  }
  worker_cv_.notify_one();
}

void FlutterScreenCapture::WorkerLoop() {
  for (;;) {
    std::function<void()> task;
    {
      std::unique_lock<std::mutex> lock(worker_mutex_);
      worker_cv_.wait(
          lock, [this] { return worker_stopping_ || !worker_tasks_.empty(); });
      if (worker_stopping_) {
        break;
      }
      task = std::move(worker_tasks_.front());
      worker_tasks_.pop_front();
    }
    task();
  }
  // Drop the tasks still queued on this thread rather than the destructor's.
  // A queued task may hold the last reference to a stopped capturer, and
  // releasing that reference joins the capturer's thread.
  std::deque<std::function<void()>> dropped;
  {
    std::lock_guard<std::mutex> lock(worker_mutex_);
    dropped.swap(worker_tasks_);
  }
  dropped.clear();
  worker_exited_ = true;
}

void FlutterScreenCapture::PostResult(std::function<void()> reply) {
  if (closing_) {
    return;
  }
  if (base_->task_runner_) {
    base_->task_runner_->EnqueueTask(std::move(reply));
  } else {
    reply();
  }
}

std::vector<scoped_refptr<MediaSource>>
FlutterScreenCapture::SourcesSnapshot() {
  std::lock_guard<std::mutex> lock(sources_mutex_);
  return sources_;
}

scoped_refptr<MediaSource> FlutterScreenCapture::FindSource(
    const std::string& source_id) {
  std::lock_guard<std::mutex> lock(sources_mutex_);
  scoped_refptr<MediaSource> source;
  for (auto src : sources_) {
    if (src->id().std_string() == source_id) {
      source = src;
    }
  }
  return source;
}

bool FlutterScreenCapture::BuildDesktopSourcesList(const EncodableList& types,
                                                   bool force_reload) {
  std::lock_guard<std::mutex> build_lock(build_mutex_);
  size_t size = types.size();
  std::vector<scoped_refptr<MediaSource>> sources;
  // Publishes whatever was built so far, also when an unknown type stops the
  // build early, as the list was always left that way before.
  auto publish = [this, &sources]() {
    std::lock_guard<std::mutex> lock(sources_mutex_);
    sources_ = std::move(sources);
  };
  for (size_t i = 0; i < size; i++) {
    std::string type_str = GetValue<std::string>(types[i]);
    DesktopType desktop_type = DesktopType::kScreen;
    if (type_str == "screen") {
      desktop_type = DesktopType::kScreen;
    } else if (type_str == "window") {
      desktop_type = DesktopType::kWindow;
    } else {
      publish();
      return false;
    }
    scoped_refptr<RTCDesktopMediaList> source_list;
    auto it = medialist_.find(desktop_type);
    if (it != medialist_.end()) {
      source_list = (*it).second;
    } else {
      source_list = base_->desktop_device_->GetDesktopMediaList(desktop_type);
      source_list->RegisterMediaListObserver(observer_proxy_);
      medialist_[desktop_type] = source_list;
    }
    source_list->UpdateSourceList(force_reload, false);
    int count = source_list->GetSourceCount();
    for (int j = 0; j < count; j++) {
      sources.push_back(source_list->GetSource(j));
    }
  }
  publish();
  return true;
}

void FlutterScreenCapture::GetDesktopSources(
    const EncodableList& types,
    std::unique_ptr<MethodResultProxy> result) {
  std::shared_ptr<MethodResultProxy> shared_result(std::move(result));
  PostToWorker([this, types, shared_result]() {
    if (!BuildDesktopSourcesList(types, true)) {
      PostResult([shared_result]() {
        shared_result->Error("Bad Arguments", "Failed to get desktop sources");
      });
      return;
    }

    EncodableList sources;
    for (auto source : SourcesSnapshot()) {
      EncodableMap info;
      info[EncodableValue("id")] = EncodableValue(source->id().std_string());
      info[EncodableValue("name")] =
          EncodableValue(SanitizeUtf8ForFlutter(source->name().std_string()));
      info[EncodableValue("type")] =
          EncodableValue(source->type() == kWindow ? "window" : "screen");
      info[EncodableValue("thumbnailSize")] = EncodableMap{
          {EncodableValue("width"), EncodableValue(0)},
          {EncodableValue("height"), EncodableValue(0)},
      };
      sources.push_back(EncodableValue(info));
    }

    auto map = EncodableMap();
    map[EncodableValue("sources")] = sources;
    PostResult([shared_result, map]() {
      shared_result->Success(EncodableValue(map));
    });
  });
}

void FlutterScreenCapture::UpdateDesktopSources(
    const EncodableList& types,
    std::unique_ptr<MethodResultProxy> result) {
  std::shared_ptr<MethodResultProxy> shared_result(std::move(result));
  PostToWorker([this, types, shared_result]() {
    if (!BuildDesktopSourcesList(types, false)) {
      PostResult([shared_result]() {
        shared_result->Error("Bad Arguments",
                             "Failed to update desktop sources");
      });
      return;
    }
    auto map = EncodableMap();
    map[EncodableValue("result")] = true;
    PostResult([shared_result, map]() {
      shared_result->Success(EncodableValue(map));
    });
  });
}

void FlutterScreenCapture::OnMediaSourceAdded(
    scoped_refptr<MediaSource> source) {
  EncodableMap info;
  info[EncodableValue("event")] = "desktopSourceAdded";
  info[EncodableValue("id")] = EncodableValue(source->id().std_string());
  info[EncodableValue("name")] =
      EncodableValue(SanitizeUtf8ForFlutter(source->name().std_string()));
  info[EncodableValue("type")] =
      EncodableValue(source->type() == kWindow ? "window" : "screen");
  info[EncodableValue("thumbnailSize")] = EncodableMap{
      {EncodableValue("width"), EncodableValue(0)},
      {EncodableValue("height"), EncodableValue(0)},
  };
  base_->event_channel()->Success(EncodableValue(info));
}

void FlutterScreenCapture::OnMediaSourceRemoved(
    scoped_refptr<MediaSource> source) {
  EncodableMap info;
  info[EncodableValue("event")] = "desktopSourceRemoved";
  info[EncodableValue("id")] = EncodableValue(source->id().std_string());
  base_->event_channel()->Success(EncodableValue(info));
}

void FlutterScreenCapture::OnMediaSourceNameChanged(
    scoped_refptr<MediaSource> source) {
  EncodableMap info;
  info[EncodableValue("event")] = "desktopSourceNameChanged";
  info[EncodableValue("id")] = EncodableValue(source->id().std_string());
  info[EncodableValue("name")] =
      EncodableValue(SanitizeUtf8ForFlutter(source->name().std_string()));
  base_->event_channel()->Success(EncodableValue(info));
}

void FlutterScreenCapture::OnMediaSourceThumbnailChanged(
    scoped_refptr<MediaSource> source) {
  EncodableMap info;
  info[EncodableValue("event")] = "desktopSourceThumbnailChanged";
  info[EncodableValue("id")] = EncodableValue(source->id().std_string());
  info[EncodableValue("thumbnail")] =
      EncodableValue(source->thumbnail().std_vector());
  base_->event_channel()->Success(EncodableValue(info));
}

void FlutterScreenCapture::OnStart(
    scoped_refptr<RTCDesktopCapturer> /*capturer*/) {}

void FlutterScreenCapture::OnPaused(
    scoped_refptr<RTCDesktopCapturer> /*capturer*/) {}

void FlutterScreenCapture::OnStop(scoped_refptr<RTCDesktopCapturer> capturer) {
  StopLoopbackState(FindLoopbackState(this), capturer.get());

  // The capturer is stopping, typically from its track source's destructor,
  // which is about to drop its own reference. Hand ours to the worker thread
  // so the final release, which joins the capturer's thread, happens there.
  scoped_refptr<RTCDesktopCapturer> retired;
  {
    std::lock_guard<std::mutex> lock(capturers_mutex_);
    for (auto it = active_capturers_.begin(); it != active_capturers_.end();
         ++it) {
      if (it->get() == capturer.get()) {
        retired = *it;
        active_capturers_.erase(it);
        break;
      }
    }
  }
  if (retired.get()) {
    PostToWorker([retired]() mutable {
      ReleaseOnCurrentThread(std::move(retired));
    });
  }
}

void FlutterScreenCapture::OnError(
    scoped_refptr<RTCDesktopCapturer> /*capturer*/) {}

void FlutterScreenCapture::GetDesktopSourceThumbnail(
    std::string source_id,
    int width,
    int height,
    std::unique_ptr<MethodResultProxy> result) {
  (void)width;
  (void)height;
  std::shared_ptr<MethodResultProxy> shared_result(std::move(result));
  PostToWorker([this, source_id, shared_result]() {
    scoped_refptr<MediaSource> source = FindSource(source_id);
    if (source.get() == nullptr) {
      PostResult([shared_result]() {
        shared_result->Error("Bad Arguments",
                             "Failed to get desktop source thumbnail");
      });
      return;
    }
    source->UpdateThumbnail();
    EncodableValue thumbnail(source->thumbnail().std_vector());
    PostResult(
        [shared_result, thumbnail]() { shared_result->Success(thumbnail); });
  });
}

void FlutterScreenCapture::GetDisplayMedia(
    const EncodableMap& constraints,
    std::unique_ptr<MethodResultProxy> result) {
  std::string source_id = "0";
  double fps = 30.0;
  // Whether the OS cursor is composited into the captured frames, driven by the
  // getDisplayMedia "cursor" video constraint. Defaults to true so behaviour is
  // unchanged when the constraint is absent.
  bool show_cursor = true;

  const EncodableMap video = findMap(constraints, "video");
  if (video != EncodableMap()) {
    const EncodableMap deviceId = findMap(video, "deviceId");
    if (deviceId != EncodableMap()) {
      source_id = findString(deviceId, "exact");
      if (source_id.empty()) {
        result->Error("Bad Arguments", "Incorrect video->deviceId->exact");
        return;
      }
    }
    const EncodableMap mandatory = findMap(video, "mandatory");
    if (mandatory != EncodableMap()) {
      double frameRate = findDouble(mandatory, "frameRate");
      if (frameRate != 0.0) {
        fps = frameRate;
      }
    }
    // Accept both the spec's string form ("always"/"never") and a plain bool.
    const std::string cursor = findString(video, "cursor");
    if (!cursor.empty()) {
      show_cursor = (cursor == "always");
    } else if (video.find(EncodableValue("cursor")) != video.end()) {
      show_cursor = findBoolean(video, "cursor");
    }
  }

  std::string uuid = base_->GenerateUUID();

  scoped_refptr<RTCMediaStream> stream =
      base_->factory_->CreateStream(uuid.c_str());
  if (!stream.get()) {
    result->Error("Internal Error", "CreateStream failed!");
    return;
  }

  EncodableMap params;
  params[EncodableValue("streamId")] = EncodableValue(uuid);

  // Parse audio constraints up front, but start loopback capture only after
  // video source resolution and desktop capturer creation succeed so video
  // failures never leak a running audio capturer.
  bool capture_audio = false;
  ScreenAudioSourceType audio_source_type = ScreenAudioSourceType::kAuto;
  {
    auto audio_it = constraints.find(EncodableValue("audio"));
    if (audio_it != constraints.end()) {
      if (TypeIs<bool>(audio_it->second)) {
        capture_audio = GetValue<bool>(audio_it->second);
      } else if (TypeIs<EncodableMap>(audio_it->second)) {
        const EncodableMap audio_map = GetValue<EncodableMap>(audio_it->second);
        auto enabled_it = audio_map.find(EncodableValue("enabled"));
        if (enabled_it != audio_map.end() && TypeIs<bool>(enabled_it->second)) {
          capture_audio = GetValue<bool>(enabled_it->second);
        } else {
          capture_audio = true;
        }
        const std::string source_type_str = findString(audio_map, "sourceType");
        if (source_type_str == "window") {
          audio_source_type = ScreenAudioSourceType::kWindow;
        } else if (source_type_str == "screen") {
          audio_source_type = ScreenAudioSourceType::kScreen;
        }
      }
    }
  }

  // VIDEO

  EncodableMap video_constraints;
  auto it = constraints.find(EncodableValue("video"));
  if (it != constraints.end() && TypeIs<EncodableMap>(it->second)) {
    video_constraints = GetValue<EncodableMap>(it->second);
  }

  scoped_refptr<MediaSource> source = FindSource(source_id);

  if (!source.get()) {
    result->Error("Bad Arguments", "source not found!");
    return;
  }

  // Resolve explicit/inferred screen vs window mode from the resolved source.
  if (audio_source_type == ScreenAudioSourceType::kAuto) {
    audio_source_type = (source->type() == DesktopType::kWindow)
                            ? ScreenAudioSourceType::kWindow
                            : ScreenAudioSourceType::kScreen;
  }

  const char* video_source_label = "screen_capture_input";

  scoped_refptr<RTCDesktopCapturer> desktop_capturer;
#ifdef _WIN32
  scoped_refptr<WindowsHdrScreenCapturer> hdr_capturer;
  EncodableMap video_track_settings;
#endif
  scoped_refptr<RTCVideoSource> video_source;

#ifdef _WIN32
  // Route full-screen capture on HDR monitors through WGC FP16 + D3D11 SDR
  // normalization; SDR displays and any init failure fall back untouched to
  // libwebrtc's default desktop capturer.
  if (source->type() == DesktopType::kScreen) {
    const HdrScreenProbeResult probe =
        WindowsHdrScreenCapturer::ProbeScreenSource(source_id);
    int reported_color_space = probe.color_space;
    uint32_t reported_sdr_white = probe.sdr_white_level;

    if (probe.is_hdr()) {
      HdrCaptureInitDiagnostics hdr_diag;
      hdr_capturer = WindowsHdrScreenCapturer::Create(source_id, fps,
                                                      show_cursor, &hdr_diag);
      if (hdr_diag.color_space >= 0) {
        reported_color_space = hdr_diag.color_space;
      }
      if (hdr_diag.sdr_white_level > 0) {
        reported_sdr_white = hdr_diag.sdr_white_level;
      }
      if (hdr_capturer.get()) {
        video_source = base_->factory_->CreateCustomVideoSource(
            video_source_label, base_->ParseMediaConstraints(video_constraints));
        if (!video_source.get()) {
          std::cerr << "[HdrScreenCapturer] CreateCustomVideoSource returned "
                       "null; falling back to default desktop capturer.\n";
          hdr_capturer->StopCapture();
          hdr_capturer = nullptr;
          video_track_settings[EncodableValue("hdrCapturePath")] =
              EncodableValue(std::string("default_fallback"));
          video_track_settings[EncodableValue("hdrCaptureError")] =
              EncodableValue(std::string("CreateCustomVideoSource_null"));
        } else {
          video_track_settings[EncodableValue("hdrCapturePath")] =
              EncodableValue(hdr_diag.capture_path.empty()
                                 ? std::string("wgc_fp16")
                                 : hdr_diag.capture_path);
          video_track_settings[EncodableValue("hdrBorderless")] =
              EncodableValue(hdr_diag.borderless);
          if (!hdr_diag.error.empty()) {
            video_track_settings[EncodableValue("hdrCaptureError")] =
                EncodableValue(hdr_diag.error);
          }
        }
      } else {
        std::cerr << "[HdrScreenCapturer] Falling back to default desktop "
                     "capturer for screen source_id="
                  << source_id << " (" << hdr_diag.error << ").\n";
        video_track_settings[EncodableValue("hdrCapturePath")] =
            EncodableValue(std::string("default_fallback"));
        if (!hdr_diag.error.empty()) {
          video_track_settings[EncodableValue("hdrCaptureError")] =
              EncodableValue(hdr_diag.error);
        }
      }
    } else {
      std::string path = "default_probe_failed";
      if (probe.probe_succeeded) {
        path = (probe.color_mode == hdr_capture::DisplayColorMode::kWcgSdr)
                   ? "default_wcg_sdr"
                   : "default_sdr";
      }
      video_track_settings[EncodableValue("hdrCapturePath")] =
          EncodableValue(path);
      if (!probe.reason.empty() &&
          (!probe.probe_succeeded ||
           probe.color_mode != hdr_capture::DisplayColorMode::kSdr)) {
        video_track_settings[EncodableValue("hdrCaptureReason")] =
            EncodableValue(probe.reason);
      }
    }

    if (reported_color_space >= 0) {
      video_track_settings[EncodableValue("hdrColorSpace")] =
          EncodableValue(reported_color_space);
    }
    if (reported_sdr_white > 0) {
      video_track_settings[EncodableValue("hdrSdrWhiteLevel")] =
          EncodableValue(static_cast<int>(reported_sdr_white));
    }
  } else {
    video_track_settings[EncodableValue("hdrCapturePath")] =
        EncodableValue(std::string("default_window"));
  }
#endif

  if (!video_source.get()) {
    desktop_capturer =
        base_->desktop_device_->CreateDesktopCapturer(source, show_cursor);

    if (!desktop_capturer.get()) {
      result->Error("Bad Arguments", "CreateDesktopCapturer failed!");
      return;
    }

    desktop_capturer->RegisterDesktopCapturerObserver(observer_proxy_);
    video_source = base_->factory_->CreateDesktopSource(
        desktop_capturer, video_source_label,
        base_->ParseMediaConstraints(video_constraints));
    if (!video_source.get()) {
      desktop_capturer->Stop();
      result->Error("Internal Error", "CreateDesktopSource failed!");
      return;
    }
  }

  scoped_refptr<RTCVideoTrack> track =
      base_->factory_->CreateVideoTrack(video_source, uuid.c_str());
  if (!track.get()) {
#ifdef _WIN32
    if (hdr_capturer.get()) {
      hdr_capturer->StopCapture();
    }
#endif
    if (desktop_capturer.get()) {
      desktop_capturer->Stop();
    }
    result->Error("Internal Error", "CreateVideoTrack failed!");
    return;
  }

  if (desktop_capturer.get()) {
    std::lock_guard<std::mutex> lock(capturers_mutex_);
    active_capturers_.push_back(desktop_capturer);
  }

  const std::string video_track_id = track->id().std_string();

  EncodableList videoTracks;
  EncodableMap info;
  info[EncodableValue("id")] = EncodableValue(video_track_id);
  info[EncodableValue("label")] = EncodableValue(video_track_id);
  info[EncodableValue("kind")] = EncodableValue(track->kind().std_string());
  info[EncodableValue("enabled")] = EncodableValue(track->enabled());
#ifdef _WIN32
  if (!video_track_settings.empty()) {
    info[EncodableValue("settings")] = EncodableValue(video_track_settings);
  }
#endif
  videoTracks.push_back(EncodableValue(info));
  params[EncodableValue("videoTracks")] = EncodableValue(videoTracks);

  stream->AddTrack(track);

  base_->local_tracks_[video_track_id] = track;
  base_->video_sources_[video_track_id] = {video_source, {}};

#ifdef _WIN32
  if (hdr_capturer.get()) {
    hdr_capturer->SetVideoSource(video_source);
    // Register in video_capturers_ so upstream MediaStreamDispose and
    // MediaStreamTrackDispose stop the HDR capture thread automatically.
    base_->video_capturers_[video_track_id] = hdr_capturer;
    auto session_state = GetOrCreateLoopbackState(this);
    {
      std::lock_guard<std::mutex> lock(session_state->mutex);
      session_state->active_custom_capturers.push_back(hdr_capturer);
    }
    const std::weak_ptr<LoopbackSessionState> weak_state(session_state);
    const RTCVideoCapturer* raw_capturer = hdr_capturer.get();
    hdr_capturer->SetOnStopCallback([weak_state, raw_capturer]() {
      StopLoopbackState(weak_state.lock(), nullptr, raw_capturer);
    });
  }
#endif

  // AUDIO

  if (capture_audio) {
    // Stop any previous loopback session before starting a new one.
    auto state = GetOrCreateLoopbackState(this);
    StopLoopbackState(state, nullptr);

    std::unique_ptr<LoopbackCapturer> capturer =
        CreateScreenAudioLoopbackCapturer(source_id, audio_source_type);

    if (capturer) {
      // Disable all audio processing for loopback capture. Echo cancellation,
      // AGC, noise suppression, and high-pass filtering are designed for
      // microphone input and degrade captured desktop audio.
      RTCAudioOptions loopback_opts;
      loopback_opts.echo_cancellation = false;
      loopback_opts.auto_gain_control = false;
      loopback_opts.noise_suppression = false;
      loopback_opts.highpass_filter = false;
      const std::string loopback_source_label =
          "screen_loopback_input_" + base_->GenerateUUID();
      scoped_refptr<RTCAudioSource> audio_source =
          base_->factory_->CreateAudioSource(
              loopback_source_label.c_str(),
              RTCAudioSource::SourceType::kCustom, loopback_opts);

      std::string audio_uuid = base_->GenerateUUID();
      scoped_refptr<RTCAudioTrack> audio_track =
          audio_source.get()
              ? base_->factory_->CreateAudioTrack(audio_source,
                                                  audio_uuid.c_str())
              : nullptr;

      if (audio_source.get() && audio_track.get() &&
          capturer->Start(audio_source)) {
        const std::string audio_track_id = audio_track->id().std_string();
        {
          std::lock_guard<std::mutex> lock(state->mutex);
          state->capturer = std::move(capturer);
          state->audio_source = audio_source;
          state->video_capturer = desktop_capturer;
#ifdef _WIN32
          state->custom_video_capturer = hdr_capturer;
#else
          state->custom_video_capturer = nullptr;
#endif
        }

        EncodableMap audio_info;
        audio_info[EncodableValue("id")] = EncodableValue(audio_track_id);
        audio_info[EncodableValue("label")] = EncodableValue(audio_track_id);
        audio_info[EncodableValue("kind")] =
            EncodableValue(audio_track->kind().std_string());
        audio_info[EncodableValue("enabled")] =
            EncodableValue(audio_track->enabled());

        EncodableList audioTracks;
        audioTracks.push_back(EncodableValue(audio_info));
        params[EncodableValue("audioTracks")] = EncodableValue(audioTracks);

        stream->AddTrack(audio_track);
        base_->local_tracks_[audio_track_id] = audio_track;
      } else {
        // Loopback init failed — continue without audio.
        capturer.reset();
        params[EncodableValue("audioTracks")] =
            EncodableValue(EncodableList());
      }
    } else {
      // Loopback not supported for this source — continue without audio.
      params[EncodableValue("audioTracks")] = EncodableValue(EncodableList());
    }
  } else {
    params[EncodableValue("audioTracks")] = EncodableValue(EncodableList());
  }

  base_->local_streams_[uuid] = stream;

#ifdef _WIN32
  if (hdr_capturer.get()) {
    hdr_capturer->StartCapture();
  } else {
    desktop_capturer->Start(uint32_t(fps));
  }
#else
  desktop_capturer->Start(uint32_t(fps));
#endif

  result->Success(EncodableValue(params));
}

}  // namespace flutter_webrtc_plugin

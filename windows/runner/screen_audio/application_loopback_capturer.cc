#ifdef _WIN32

#include "application_loopback_capturer.h"

#include <avrt.h>
#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstring>
#include <iostream>
#include <mmdeviceapi.h>
#include <roapi.h>
#include <timeapi.h>
#include <type_traits>

// ---------------------------------------------------------------------------
// ApplicationLoopbackAudio API types
// Introduced in Windows SDK 10.0.20348.0. Defined here so the file builds
// against older SDKs; support is checked at runtime via RtlGetVersion.
// ---------------------------------------------------------------------------
#ifndef AUDIOCLIENT_ACTIVATION_TYPE_PROCESS_LOOPBACK

typedef enum AUDIOCLIENT_ACTIVATION_TYPE {
  AUDIOCLIENT_ACTIVATION_TYPE_DEFAULT = 0,
  AUDIOCLIENT_ACTIVATION_TYPE_PROCESS_LOOPBACK = 1,
} AUDIOCLIENT_ACTIVATION_TYPE;

typedef enum PROCESS_LOOPBACK_MODE {
  PROCESS_LOOPBACK_MODE_INCLUDE_TARGET_PROCESS_TREE = 0,
  PROCESS_LOOPBACK_MODE_EXCLUDE_TARGET_PROCESS_TREE = 1,
} PROCESS_LOOPBACK_MODE;

typedef struct AUDIOCLIENT_PROCESS_LOOPBACK_PARAMS {
  DWORD TargetProcessId;
  PROCESS_LOOPBACK_MODE ProcessLoopbackMode;
} AUDIOCLIENT_PROCESS_LOOPBACK_PARAMS;

typedef struct AUDIOCLIENT_ACTIVATION_PARAMS {
  AUDIOCLIENT_ACTIVATION_TYPE ActivationType;
  union {
    AUDIOCLIENT_PROCESS_LOOPBACK_PARAMS ProcessLoopbackParams;
  };
} AUDIOCLIENT_ACTIVATION_PARAMS;

#define VIRTUAL_AUDIO_DEVICE_PROCESS_LOOPBACK L"VAD\\Process_Loopback"

#endif  // AUDIOCLIENT_ACTIVATION_TYPE_PROCESS_LOOPBACK

namespace flutter_webrtc_plugin {

namespace {

// Output PCM contract pushed into WebRTC RTCAudioSource::CaptureFrame.
constexpr int kTargetSampleRate = 48000;
constexpr size_t kTargetChannels = 2;
constexpr size_t kTargetFramesPer10ms = kTargetSampleRate / 100;  // 480
constexpr int kTargetBitsPerSample = 16;

// Jitter-buffer sizing in 10 ms frames.
constexpr size_t kTargetPrebufFrames = 3 * kTargetFramesPer10ms;   // 30 ms
constexpr size_t kMaxBufferedFrames = 9 * kTargetFramesPer10ms;    // 90 ms
constexpr size_t kRingCapacityFrames = 25 * kTargetFramesPer10ms;  // 250 ms

inline int16_t ClampToInt16(int32_t sample) {
  if (sample > 32767) return 32767;
  if (sample < -32768) return -32768;
  return static_cast<int16_t>(sample);
}

inline int16_t LerpInt16(int16_t a, int16_t b, double frac) {
  const double v = static_cast<double>(a) +
                   (static_cast<double>(b) - static_cast<double>(a)) * frac;
  const int32_t rounded = static_cast<int32_t>(std::lround(v));
  return ClampToInt16(rounded);
}

struct HandleDeleter {
  void operator()(HANDLE h) const { CloseHandle(h); }
};
using UniqueHandle =
    std::unique_ptr<std::remove_pointer_t<HANDLE>, HandleDeleter>;

class ActivationCompletionHandler
    : public IActivateAudioInterfaceCompletionHandler {
 public:
  UniqueHandle event_{CreateEvent(nullptr, FALSE, FALSE, nullptr)};
  IAudioClient* client_ = nullptr;
  HRESULT activation_result_ = E_FAIL;

  // IActivateAudioInterfaceCompletionHandler
  HRESULT STDMETHODCALLTYPE ActivateCompleted(
      IActivateAudioInterfaceAsyncOperation* op) override {
    IUnknown* unk = nullptr;
    op->GetActivateResult(&activation_result_, &unk);
    if (SUCCEEDED(activation_result_) && unk) {
      unk->QueryInterface(IID_PPV_ARGS(&client_));
      unk->Release();
    }
    if (event_) SetEvent(event_.get());
    return S_OK;
  }

  // IUnknown
  ULONG STDMETHODCALLTYPE AddRef() override {
    return InterlockedIncrement(&ref_);
  }
  ULONG STDMETHODCALLTYPE Release() override {
    ULONG r = InterlockedDecrement(&ref_);
    if (r == 0) delete this;
    return r;
  }
  HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void** ppv) override {
    // IAgileObject = {94ea2b94-e9cc-49e0-c0ff-ee64ca8f5b90}
    // ActivateAudioInterfaceAsync queries IAgileObject and returns
    // RO_E_WRONG_THREAD if the handler is not agile.
    static const GUID kIAgileObject = {
        0x94ea2b94,
        0xe9cc,
        0x49e0,
        {0xc0, 0xff, 0xee, 0x64, 0xca, 0x8f, 0x5b, 0x90}};
    if (riid == IID_IUnknown ||
        riid == __uuidof(IActivateAudioInterfaceCompletionHandler) ||
        riid == kIAgileObject) {
      *ppv = static_cast<IActivateAudioInterfaceCompletionHandler*>(this);
      AddRef();
      return S_OK;
    }
    *ppv = nullptr;
    return E_NOINTERFACE;
  }

 private:
  volatile ULONG ref_ = 1;
};

}  // namespace

// ---------------------------------------------------------------------------
// ApplicationLoopbackCapturer
// ---------------------------------------------------------------------------

ApplicationLoopbackCapturer::ApplicationLoopbackCapturer() = default;

ApplicationLoopbackCapturer::~ApplicationLoopbackCapturer() {
  Stop();
}

bool ApplicationLoopbackCapturer::IsProcessLoopbackSupported() {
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

void ApplicationLoopbackCapturer::ReleaseAudioResources() {
  if (audio_client_) {
    audio_client_->Release();
    audio_client_ = nullptr;
  }
  if (capture_client_) {
    capture_client_->Release();
    capture_client_ = nullptr;
  }
  if (mix_format_) {
    CoTaskMemFree(mix_format_);
    mix_format_ = nullptr;
  }
  if (buffer_ready_event_ != nullptr) {
    CloseHandle(buffer_ready_event_);
    buffer_ready_event_ = nullptr;
  }
  use_event_callback_ = true;
}

bool ApplicationLoopbackCapturer::Start(scoped_refptr<RTCAudioSource> source) {
  if (running_) return true;

  source_ = source;
  use_event_callback_ = true;

  if (target_pid_ != 0) {
    // Strict window/process include mode: never fall back to system audio.
    if (!IsProcessLoopbackSupported()) {
      source_ = nullptr;
      return false;
    }
    audio_client_ = TryInitApplicationLoopback();
  } else {
    // Screen mode: prefer Process Loopback excluding self on Win10 19041+.
    if (IsProcessLoopbackSupported()) {
      audio_client_ = TryInitApplicationLoopback();
    }
    if (!audio_client_ && allow_system_fallback_) {
      audio_client_ = TryInitSystemRenderLoopback();
    }
  }

  if (!audio_client_ || !mix_format_) {
    std::cerr << "[LoopbackCapturer] WASAPI loopback init failed.\n";
    ReleaseAudioResources();
    source_ = nullptr;
    return false;
  }

  buffer_ready_event_ = CreateEvent(nullptr, FALSE, FALSE, nullptr);
  if (buffer_ready_event_ == nullptr) {
    ReleaseAudioResources();
    source_ = nullptr;
    return false;
  }

  if (use_event_callback_) {
    HRESULT hr = audio_client_->SetEventHandle(buffer_ready_event_);
    if (FAILED(hr)) {
      std::cerr << "[LoopbackCapturer] SetEventHandle failed: 0x" << std::hex
                << hr << std::dec << "\n";
      ReleaseAudioResources();
      source_ = nullptr;
      return false;
    }
  }

  HRESULT hr = audio_client_->GetService(IID_PPV_ARGS(&capture_client_));
  if (FAILED(hr)) {
    std::cerr << "[LoopbackCapturer] GetService(IAudioCaptureClient) failed: 0x"
              << std::hex << hr << std::dec << "\n";
    ReleaseAudioResources();
    source_ = nullptr;
    return false;
  }

  hr = audio_client_->Start();
  if (FAILED(hr)) {
    std::cerr << "[LoopbackCapturer] IAudioClient::Start failed: 0x" << std::hex
              << hr << std::dec << "\n";
    ReleaseAudioResources();
    source_ = nullptr;
    return false;
  }

  running_ = true;

  {
    std::lock_guard<std::mutex> lock(ring_mutex_);
    ring_capacity_frames_ = kRingCapacityFrames;
    ring_buf_.assign(ring_capacity_frames_ * kTargetChannels, int16_t{0});
    ring_write_frame_ = 0;
    ring_read_frame_ = 0;
    ring_frames_avail_ = 0;
  }

  capture_thread_ =
      std::thread(&ApplicationLoopbackCapturer::CaptureThread, this);
  feeder_thread_ =
      std::thread(&ApplicationLoopbackCapturer::FeederThread, this);
  return true;
}

void ApplicationLoopbackCapturer::Stop() {
  if (!running_) return;
  running_ = false;

  if (buffer_ready_event_ != nullptr) {
    SetEvent(buffer_ready_event_);
  }
  if (capture_thread_.joinable()) {
    capture_thread_.join();
  }
  if (feeder_thread_.joinable()) {
    feeder_thread_.join();
  }

  if (audio_client_) {
    audio_client_->Stop();
  }
  ReleaseAudioResources();
  source_ = nullptr;
}

// ---------------------------------------------------------------------------
// TryInitApplicationLoopback (Win10 Build 19041+)
// ---------------------------------------------------------------------------
IAudioClient* ApplicationLoopbackCapturer::TryInitApplicationLoopback() {
  struct Result {
    IAudioClient* client = nullptr;
    WAVEFORMATEX* fmt = nullptr;
  };
  Result result;

  std::thread worker([&result, this]() {
    HRESULT init_hr = RoInitialize(RO_INIT_MULTITHREADED);
    if (FAILED(init_hr)) {
      std::cerr << "[LoopbackCapturer] RoInitialize failed: 0x" << std::hex
                << init_hr << std::dec << "\n";
      return;
    }

    auto* handler = new ActivationCompletionHandler();

    AUDIOCLIENT_ACTIVATION_PARAMS ap = {};
    ap.ActivationType = AUDIOCLIENT_ACTIVATION_TYPE_PROCESS_LOOPBACK;
    if (target_pid_ != 0) {
      ap.ProcessLoopbackParams.TargetProcessId = target_pid_;
      ap.ProcessLoopbackParams.ProcessLoopbackMode =
          PROCESS_LOOPBACK_MODE_INCLUDE_TARGET_PROCESS_TREE;
    } else {
      ap.ProcessLoopbackParams.TargetProcessId = GetCurrentProcessId();
      ap.ProcessLoopbackParams.ProcessLoopbackMode =
          PROCESS_LOOPBACK_MODE_EXCLUDE_TARGET_PROCESS_TREE;
    }

    PROPVARIANT pv;
    PropVariantInit(&pv);
    pv.vt = VT_BLOB;
    pv.blob.cbSize = sizeof(ap);
    pv.blob.pBlobData = reinterpret_cast<BYTE*>(&ap);

    IActivateAudioInterfaceAsyncOperation* async_op = nullptr;
    HRESULT hr = ActivateAudioInterfaceAsync(
        VIRTUAL_AUDIO_DEVICE_PROCESS_LOOPBACK, __uuidof(IAudioClient), &pv,
        handler, &async_op);

    if (FAILED(hr)) {
      std::cerr << "[LoopbackCapturer] ActivateAudioInterfaceAsync failed: 0x"
                << std::hex << hr << std::dec << "\n";
      handler->Release();
      RoUninitialize();
      return;
    }

    if (!handler->event_) {
      std::cerr
          << "[LoopbackCapturer] CreateEvent failed for activation handler.\n";
      if (async_op) async_op->Release();
      handler->Release();
      RoUninitialize();
      return;
    }

    WaitForSingleObject(handler->event_.get(), 5000);
    if (async_op) async_op->Release();

    if (FAILED(handler->activation_result_) || !handler->client_) {
      std::cerr << "[LoopbackCapturer] Activation completed with error: 0x"
                << std::hex << handler->activation_result_ << std::dec << "\n";
      handler->Release();
      RoUninitialize();
      return;
    }

    IAudioClient* client = handler->client_;
    handler->Release();

    // GetMixFormat is not supported on the virtual process-loopback client;
    // query the default render endpoint format instead.
    WAVEFORMATEX* fmt = nullptr;
    {
      IMMDeviceEnumerator* enumerator = nullptr;
      IMMDevice* device = nullptr;
      IAudioClient* rc = nullptr;
      HRESULT fmt_hr = CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr,
                                        CLSCTX_ALL, IID_PPV_ARGS(&enumerator));
      if (SUCCEEDED(fmt_hr)) {
        fmt_hr = enumerator->GetDefaultAudioEndpoint(eRender, eConsole, &device);
      }
      if (SUCCEEDED(fmt_hr)) {
        fmt_hr = device->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr,
                                  reinterpret_cast<void**>(&rc));
      }
      if (SUCCEEDED(fmt_hr)) {
        fmt_hr = rc->GetMixFormat(&fmt);
      }
      if (rc) rc->Release();
      if (device) device->Release();
      if (enumerator) enumerator->Release();
      if (FAILED(fmt_hr) || !fmt) {
        std::cerr << "[LoopbackCapturer] GetMixFormat (render endpoint) "
                     "failed: 0x"
                  << std::hex << fmt_hr << std::dec << "\n";
        client->Release();
        RoUninitialize();
        return;
      }
    }

    REFERENCE_TIME buffer_duration = 0;
    {
      IAudioClient3* client3 = nullptr;
      if (SUCCEEDED(client->QueryInterface(IID_PPV_ARGS(&client3)))) {
        UINT32 default_period = 0;
        UINT32 fundamental_period = 0;
        UINT32 min_period = 0;
        UINT32 max_period = 0;
        if (SUCCEEDED(client3->GetSharedModeEnginePeriod(
                fmt, &default_period, &fundamental_period, &min_period,
                &max_period)) &&
            fmt->nSamplesPerSec > 0) {
          buffer_duration = static_cast<REFERENCE_TIME>(
              10000000LL * min_period / fmt->nSamplesPerSec);
        }
        client3->Release();
      }
    }

    hr = client->Initialize(
        AUDCLNT_SHAREMODE_SHARED,
        AUDCLNT_STREAMFLAGS_LOOPBACK | AUDCLNT_STREAMFLAGS_EVENTCALLBACK,
        buffer_duration, 0, fmt, nullptr);
    if (FAILED(hr)) {
      std::cerr << "[LoopbackCapturer] IAudioClient::Initialize failed: 0x"
                << std::hex << hr << std::dec << "\n";
      CoTaskMemFree(fmt);
      client->Release();
      RoUninitialize();
      return;
    }

    result.client = client;
    result.fmt = fmt;
    RoUninitialize();
  });

  worker.join();

  if (!result.client) return nullptr;
  mix_format_ = result.fmt;
  use_event_callback_ = true;
  return result.client;
}

// ---------------------------------------------------------------------------
// TryInitSystemRenderLoopback (Fallback for Win10 < Build 19041, screen only)
// ---------------------------------------------------------------------------
IAudioClient* ApplicationLoopbackCapturer::TryInitSystemRenderLoopback() {
  struct Result {
    IAudioClient* client = nullptr;
    WAVEFORMATEX* fmt = nullptr;
    bool event_driven = false;
  };
  Result result;

  std::thread worker([&result]() {
    HRESULT co_hr = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    const bool co_init = SUCCEEDED(co_hr);
    if (FAILED(co_hr) && co_hr != RPC_E_CHANGED_MODE) {
      return;
    }

    IMMDeviceEnumerator* enumerator = nullptr;
    IMMDevice* device = nullptr;
    IAudioClient* client = nullptr;
    WAVEFORMATEX* fmt = nullptr;

    HRESULT hr = CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr,
                                  CLSCTX_ALL, IID_PPV_ARGS(&enumerator));
    if (SUCCEEDED(hr)) {
      hr = enumerator->GetDefaultAudioEndpoint(eRender, eConsole, &device);
    }
    if (SUCCEEDED(hr)) {
      hr = device->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr,
                            reinterpret_cast<void**>(&client));
    }
    if (SUCCEEDED(hr)) {
      hr = client->GetMixFormat(&fmt);
    }

    if (SUCCEEDED(hr) && client && fmt) {
      // Try event-driven loopback first (Win10 1703+), then fall back to
      // polling loopback for older Windows builds.
      constexpr REFERENCE_TIME kFallbackBufferDuration = 200000;  // 20 ms
      hr = client->Initialize(
          AUDCLNT_SHAREMODE_SHARED,
          AUDCLNT_STREAMFLAGS_LOOPBACK | AUDCLNT_STREAMFLAGS_EVENTCALLBACK,
          kFallbackBufferDuration, 0, fmt, nullptr);
      if (SUCCEEDED(hr)) {
        result.client = client;
        result.fmt = fmt;
        result.event_driven = true;
        client = nullptr;
        fmt = nullptr;
      } else {
        // Re-activate a clean IAudioClient before retrying without EVENTCALLBACK.
        client->Release();
        client = nullptr;
        hr = device->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr,
                              reinterpret_cast<void**>(&client));
        if (SUCCEEDED(hr)) {
          hr = client->Initialize(AUDCLNT_SHAREMODE_SHARED,
                                  AUDCLNT_STREAMFLAGS_LOOPBACK,
                                  kFallbackBufferDuration, 0, fmt, nullptr);
          if (SUCCEEDED(hr)) {
            result.client = client;
            result.fmt = fmt;
            result.event_driven = false;
            client = nullptr;
            fmt = nullptr;
          }
        }
      }
    }

    if (fmt) CoTaskMemFree(fmt);
    if (client) client->Release();
    if (device) device->Release();
    if (enumerator) enumerator->Release();
    if (co_init) CoUninitialize();
  });

  worker.join();

  if (!result.client) return nullptr;
  mix_format_ = result.fmt;
  use_event_callback_ = result.event_driven;
  return result.client;
}

// ---------------------------------------------------------------------------
// CaptureThread
// Reads WASAPI packets, extracts stereo S16LE, resamples to 48 kHz if needed,
// and appends frames into the ring buffer.
// ---------------------------------------------------------------------------
void ApplicationLoopbackCapturer::CaptureThread() {
  HRESULT co_hr = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  const bool co_init = SUCCEEDED(co_hr);

  DWORD task_index = 0;
  HANDLE task = AvSetMmThreadCharacteristicsW(L"Audio", &task_index);

  const size_t in_channels = mix_format_->nChannels;
  const int in_sample_rate = static_cast<int>(mix_format_->nSamplesPerSec);
  const int bits = mix_format_->wBitsPerSample;

  bool is_float = (mix_format_->wFormatTag == WAVE_FORMAT_IEEE_FLOAT);
  if (mix_format_->wFormatTag == WAVE_FORMAT_EXTENSIBLE) {
    auto* ext = reinterpret_cast<WAVEFORMATEXTENSIBLE*>(mix_format_);
    static const GUID kSubtypeFloat = {
        0x00000003,
        0x0000,
        0x0010,
        {0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71}};
    is_float = (ext->SubFormat == kSubtypeFloat);
  }

  SampleExtractor extractor = ExtractInt16;
  if (is_float && bits == 32) {
    extractor = ExtractFloat32;
  } else if (!is_float && bits == 32) {
    extractor = ExtractInt32;
  } else if (!is_float && bits == 24) {
    extractor = ExtractInt24;
  }

  const size_t bytes_per_sample = static_cast<size_t>(bits / 8);
  const bool needs_resample =
      (in_sample_rate > 0 && in_sample_rate != kTargetSampleRate);
  const double resample_step =
      needs_resample ? (static_cast<double>(in_sample_rate) /
                        static_cast<double>(kTargetSampleRate))
                     : 1.0;

  double resample_pos = 0.0;
  int16_t prev_left = 0;
  int16_t prev_right = 0;

  std::vector<int16_t> in_stereo;
  std::vector<int16_t> out_stereo;

  const DWORD wait_timeout_ms = use_event_callback_ ? 200 : 10;

  while (running_) {
    DWORD wait_result =
        WaitForSingleObject(buffer_ready_event_, wait_timeout_ms);
    if (!running_) break;
    if (wait_result == WAIT_TIMEOUT && use_event_callback_) continue;
    if (wait_result != WAIT_OBJECT_0 && wait_result != WAIT_TIMEOUT) break;

    UINT32 packet_size = 0;
    while (SUCCEEDED(capture_client_->GetNextPacketSize(&packet_size)) &&
           packet_size > 0) {
      BYTE* data = nullptr;
      UINT32 num_frames = 0;
      DWORD flags = 0;

      HRESULT hr = capture_client_->GetBuffer(&data, &num_frames, &flags,
                                              nullptr, nullptr);
      if (FAILED(hr)) break;

      if (num_frames > 0 && in_channels > 0 && bytes_per_sample > 0) {
        const bool silent =
            (flags & AUDCLNT_BUFFERFLAGS_SILENT) != 0 || data == nullptr;

        in_stereo.resize(static_cast<size_t>(num_frames) * kTargetChannels);
        if (silent) {
          std::fill(in_stereo.begin(), in_stereo.end(), int16_t{0});
        } else {
          for (size_t f = 0; f < num_frames; ++f) {
            const BYTE* frame_ptr =
                data + (f * in_channels * bytes_per_sample);
            int16_t left = extractor(frame_ptr);
            int16_t right =
                (in_channels > 1)
                    ? extractor(frame_ptr + bytes_per_sample)
                    : left;
            if (in_channels >= 6) {
              // Standard 5.1/7.1 channel order: FL, FR, FC, LFE, BL, BR.
              const int32_t center =
                  extractor(frame_ptr + 2 * bytes_per_sample);
              const int32_t back_left =
                  extractor(frame_ptr + 4 * bytes_per_sample);
              const int32_t back_right =
                  extractor(frame_ptr + 5 * bytes_per_sample);
              const int32_t c_mix = (center * 707) / 1000;
              left = ClampToInt16(static_cast<int32_t>(left) + c_mix +
                                  (back_left / 2));
              right = ClampToInt16(static_cast<int32_t>(right) + c_mix +
                                   (back_right / 2));
            }
            in_stereo[f * kTargetChannels] = left;
            in_stereo[f * kTargetChannels + 1] = right;
          }
        }

        const int16_t* push_data = nullptr;
        size_t push_frames = 0;

        if (!needs_resample) {
          push_data = in_stereo.data();
          push_frames = num_frames;
        } else {
          out_stereo.clear();
          const double limit = static_cast<double>(num_frames) - 1.0;
          while (resample_pos < limit) {
            const int64_t i0 = static_cast<int64_t>(std::floor(resample_pos));
            const int64_t i1 = i0 + 1;
            const double frac = resample_pos - static_cast<double>(i0);

            int16_t l0 = prev_left;
            int16_t r0 = prev_right;
            if (i0 >= 0) {
              const size_t u0 = static_cast<size_t>(i0);
              l0 = in_stereo[u0 * kTargetChannels];
              r0 = in_stereo[u0 * kTargetChannels + 1];
            }
            const size_t u1 = static_cast<size_t>(i1);
            const int16_t l1 = in_stereo[u1 * kTargetChannels];
            const int16_t r1 = in_stereo[u1 * kTargetChannels + 1];

            out_stereo.push_back(LerpInt16(l0, l1, frac));
            out_stereo.push_back(LerpInt16(r0, r1, frac));
            resample_pos += resample_step;
          }
          const size_t last = static_cast<size_t>(num_frames - 1);
          prev_left = in_stereo[last * kTargetChannels];
          prev_right = in_stereo[last * kTargetChannels + 1];
          resample_pos -= static_cast<double>(num_frames);
          if (resample_pos < -1.0) resample_pos = -1.0;

          push_data = out_stereo.data();
          push_frames = out_stereo.size() / kTargetChannels;
        }

        if (push_frames > 0) {
          std::lock_guard<std::mutex> lock(ring_mutex_);
          for (size_t f = 0; f < push_frames; ++f) {
            if (ring_frames_avail_ >= ring_capacity_frames_) {
              ring_read_frame_ =
                  (ring_read_frame_ + 1) % ring_capacity_frames_;
              --ring_frames_avail_;
            }
            const size_t write_pos = ring_write_frame_ * kTargetChannels;
            ring_buf_[write_pos] = push_data[f * kTargetChannels];
            ring_buf_[write_pos + 1] = push_data[f * kTargetChannels + 1];
            ring_write_frame_ =
                (ring_write_frame_ + 1) % ring_capacity_frames_;
            ++ring_frames_avail_;
          }
        }
      }

      capture_client_->ReleaseBuffer(num_frames);
    }
  }

  if (task) AvRevertMmThreadCharacteristics(task);
  if (co_init) CoUninitialize();
}

// ---------------------------------------------------------------------------
// FeederThread
// Fires every 10 ms via a waitable timer and pushes 48 kHz stereo S16LE frames
// into RTCAudioSource::CaptureFrame with a low-latency jitter buffer
// (30 ms startup pre-buffer, 90 ms hard latency cap).
// ---------------------------------------------------------------------------
void ApplicationLoopbackCapturer::FeederThread() {
  HRESULT co_hr = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  const bool co_init = SUCCEEDED(co_hr);

  DWORD task_index = 0;
  HANDLE task = AvSetMmThreadCharacteristicsW(L"Audio", &task_index);

  std::vector<int16_t> feed(kTargetFramesPer10ms * kTargetChannels, int16_t{0});
  bool prebuffering = true;

  HANDLE timer =
      CreateWaitableTimerW(nullptr, /*bManualReset=*/FALSE, nullptr);
  if (timer == nullptr) {
    if (task) AvRevertMmThreadCharacteristics(task);
    if (co_init) CoUninitialize();
    return;
  }

  LARGE_INTEGER due = {};
  due.QuadPart = -100000LL;  // 10 ms in 100-ns units
  SetWaitableTimer(timer, &due, /*lPeriod_ms=*/10, nullptr, nullptr, FALSE);

  timeBeginPeriod(1);

  using FClock = std::chrono::steady_clock;
  const auto feeder_start = FClock::now();
  int64_t total_frames_del = 0;

  while (running_) {
    if (WaitForSingleObject(timer, /*timeout_ms=*/40) == WAIT_FAILED) break;
    if (!running_) break;

    // Drift compensation: never feed faster than nominal 48 kHz real-time.
    {
      const auto now_dc = FClock::now();
      const double elapsed_sec =
          std::chrono::duration<double>(now_dc - feeder_start).count();
      const int64_t expected_frm =
          static_cast<int64_t>(elapsed_sec * kTargetSampleRate);
      if (total_frames_del >
          expected_frm + static_cast<int64_t>(kTargetFramesPer10ms)) {
        continue;
      }
    }

    std::fill(feed.begin(), feed.end(), int16_t{0});

    {
      std::lock_guard<std::mutex> lock(ring_mutex_);

      // Hard cap: drop oldest frames if latency exceeds 90 ms.
      if (ring_frames_avail_ > kMaxBufferedFrames) {
        const size_t drop = ring_frames_avail_ - kMaxBufferedFrames;
        ring_read_frame_ = (ring_read_frame_ + drop) % ring_capacity_frames_;
        ring_frames_avail_ -= drop;
      }

      if (prebuffering) {
        if (ring_frames_avail_ >= kTargetPrebufFrames) {
          prebuffering = false;
        }
      }

      if (!prebuffering && ring_frames_avail_ > 0) {
        const size_t to_copy =
            (ring_frames_avail_ < kTargetFramesPer10ms) ? ring_frames_avail_
                                                        : kTargetFramesPer10ms;
        for (size_t f = 0; f < to_copy; ++f) {
          const size_t rp = ring_read_frame_ * kTargetChannels;
          feed[f * kTargetChannels] = ring_buf_[rp];
          feed[f * kTargetChannels + 1] = ring_buf_[rp + 1];
          ring_read_frame_ = (ring_read_frame_ + 1) % ring_capacity_frames_;
        }
        ring_frames_avail_ -= to_copy;
      }
    }

    if (source_) {
      source_->CaptureFrame(feed.data(), kTargetBitsPerSample,
                            kTargetSampleRate, kTargetChannels,
                            kTargetFramesPer10ms);
      total_frames_del += static_cast<int64_t>(kTargetFramesPer10ms);
    }
  }

  CancelWaitableTimer(timer);
  CloseHandle(timer);
  timeEndPeriod(1);
  if (task) AvRevertMmThreadCharacteristics(task);
  if (co_init) CoUninitialize();
}

}  // namespace flutter_webrtc_plugin

#endif  // _WIN32

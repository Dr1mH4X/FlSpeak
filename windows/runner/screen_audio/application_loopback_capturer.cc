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

#ifndef AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM
#define AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM 0x80000000U
#endif
#ifndef AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY
#define AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY 0x08000000U
#endif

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

// Standard WAVEFORMATEXTENSIBLE speaker-position bitmask constants.
constexpr DWORD kSpeakerFrontLeft = 0x00000001U;
constexpr DWORD kSpeakerFrontRight = 0x00000002U;
constexpr DWORD kSpeakerFrontCenter = 0x00000004U;
constexpr DWORD kSpeakerLowFrequency = 0x00000008U;
constexpr DWORD kSpeakerBackLeft = 0x00000010U;
constexpr DWORD kSpeakerBackRight = 0x00000020U;
constexpr DWORD kSpeakerFrontLeftOfCenter = 0x00000040U;
constexpr DWORD kSpeakerFrontRightOfCenter = 0x00000080U;
constexpr DWORD kSpeakerBackCenter = 0x00000100U;
constexpr DWORD kSpeakerSideLeft = 0x00000200U;
constexpr DWORD kSpeakerSideRight = 0x00000400U;
constexpr DWORD kSpeakerTopCenter = 0x00000800U;
constexpr DWORD kSpeakerTopFrontLeft = 0x00001000U;
constexpr DWORD kSpeakerTopFrontCenter = 0x00002000U;
constexpr DWORD kSpeakerTopFrontRight = 0x00004000U;
constexpr DWORD kSpeakerTopBackLeft = 0x00008000U;
constexpr DWORD kSpeakerTopBackCenter = 0x00010000U;
constexpr DWORD kSpeakerTopBackRight = 0x00020000U;
constexpr DWORD kSpeakerStereo = kSpeakerFrontLeft | kSpeakerFrontRight;

// KSDATAFORMAT_SUBTYPE_IEEE_FLOAT = {00000003-0000-0010-8000-00aa00389b71}
const GUID kSubtypeFloat = {
    0x00000003,
    0x0000,
    0x0010,
    {0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71}};

struct ChannelMixWeights {
  int32_t left_q10;
  int32_t right_q10;
};

bool IsFloatFormat(const WAVEFORMATEX* fmt) {
  if (!fmt) return false;
  if (fmt->wFormatTag == WAVE_FORMAT_IEEE_FLOAT) {
    return true;
  }
  if (fmt->wFormatTag == WAVE_FORMAT_EXTENSIBLE &&
      fmt->cbSize >= (sizeof(WAVEFORMATEXTENSIBLE) - sizeof(WAVEFORMATEX))) {
    const auto* ext = reinterpret_cast<const WAVEFORMATEXTENSIBLE*>(fmt);
    return ext->SubFormat == kSubtypeFloat;
  }
  return false;
}

DWORD ExtractChannelMask(const WAVEFORMATEX* fmt) {
  if (!fmt) return 0;
  if (fmt->wFormatTag == WAVE_FORMAT_EXTENSIBLE &&
      fmt->cbSize >= (sizeof(WAVEFORMATEXTENSIBLE) - sizeof(WAVEFORMATEX))) {
    const auto* ext = reinterpret_cast<const WAVEFORMATEXTENSIBLE*>(fmt);
    return ext->dwChannelMask;
  }
  return 0;
}

WAVEFORMATEX* AllocateStereoFloat32Format() {
  auto* ext = static_cast<WAVEFORMATEXTENSIBLE*>(
      CoTaskMemAlloc(sizeof(WAVEFORMATEXTENSIBLE)));
  if (!ext) return nullptr;
  std::memset(ext, 0, sizeof(WAVEFORMATEXTENSIBLE));

  constexpr WORD kBits = 32;
  constexpr WORD kChannels = static_cast<WORD>(kTargetChannels);
  constexpr WORD kBlockAlign = static_cast<WORD>(kChannels * (kBits / 8));

  ext->Format.wFormatTag = WAVE_FORMAT_EXTENSIBLE;
  ext->Format.nChannels = kChannels;
  ext->Format.nSamplesPerSec = static_cast<DWORD>(kTargetSampleRate);
  ext->Format.wBitsPerSample = kBits;
  ext->Format.nBlockAlign = kBlockAlign;
  ext->Format.nAvgBytesPerSec =
      static_cast<DWORD>(kTargetSampleRate) * kBlockAlign;
  ext->Format.cbSize =
      static_cast<WORD>(sizeof(WAVEFORMATEXTENSIBLE) - sizeof(WAVEFORMATEX));
  ext->Samples.wValidBitsPerSample = kBits;
  ext->dwChannelMask = kSpeakerStereo;
  ext->SubFormat = kSubtypeFloat;
  return &ext->Format;
}

WAVEFORMATEX* AllocateStereoPcm16Format() {
  auto* fmt =
      static_cast<WAVEFORMATEX*>(CoTaskMemAlloc(sizeof(WAVEFORMATEX)));
  if (!fmt) return nullptr;
  std::memset(fmt, 0, sizeof(WAVEFORMATEX));

  constexpr WORD kBits = static_cast<WORD>(kTargetBitsPerSample);
  constexpr WORD kChannels = static_cast<WORD>(kTargetChannels);
  constexpr WORD kBlockAlign = static_cast<WORD>(kChannels * (kBits / 8));

  fmt->wFormatTag = WAVE_FORMAT_PCM;
  fmt->nChannels = kChannels;
  fmt->nSamplesPerSec = static_cast<DWORD>(kTargetSampleRate);
  fmt->wBitsPerSample = kBits;
  fmt->nBlockAlign = kBlockAlign;
  fmt->nAvgBytesPerSec = static_cast<DWORD>(kTargetSampleRate) * kBlockAlign;
  fmt->cbSize = 0;
  return fmt;
}

WAVEFORMATEX* QueryDefaultRenderMixFormat() {
  IMMDeviceEnumerator* enumerator = nullptr;
  IMMDevice* device = nullptr;
  IAudioClient* rc = nullptr;
  WAVEFORMATEX* fmt = nullptr;

  HRESULT hr = CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr,
                                CLSCTX_ALL, IID_PPV_ARGS(&enumerator));
  if (SUCCEEDED(hr)) {
    hr = enumerator->GetDefaultAudioEndpoint(eRender, eConsole, &device);
  }
  if (SUCCEEDED(hr)) {
    hr = device->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr,
                          reinterpret_cast<void**>(&rc));
  }
  if (SUCCEEDED(hr)) {
    hr = rc->GetMixFormat(&fmt);
  }
  if (rc) rc->Release();
  if (device) device->Release();
  if (enumerator) enumerator->Release();
  if (FAILED(hr) || !fmt) {
    if (fmt) CoTaskMemFree(fmt);
    return nullptr;
  }
  return fmt;
}

ChannelMixWeights WeightsForSpeakerBit(DWORD speaker_bit) {
  switch (speaker_bit) {
    case kSpeakerFrontLeft:
      return {1024, 0};
    case kSpeakerFrontRight:
      return {0, 1024};
    case kSpeakerFrontCenter:
      return {724, 724};  // ~0.707 (-3 dB)
    case kSpeakerLowFrequency:
      return {0, 0};
    case kSpeakerBackLeft:
    case kSpeakerFrontLeftOfCenter:
    case kSpeakerSideLeft:
      return {724, 0};
    case kSpeakerBackRight:
    case kSpeakerFrontRightOfCenter:
    case kSpeakerSideRight:
      return {0, 724};
    case kSpeakerBackCenter:
      return {512, 512};
    case kSpeakerTopFrontLeft:
    case kSpeakerTopBackLeft:
      return {512, 0};
    case kSpeakerTopFrontRight:
    case kSpeakerTopBackRight:
      return {0, 512};
    case kSpeakerTopCenter:
    case kSpeakerTopFrontCenter:
    case kSpeakerTopBackCenter:
      return {362, 362};
    default:
      return {0, 0};
  }
}

std::vector<ChannelMixWeights> BuildDownmixTable(size_t in_channels,
                                                 DWORD channel_mask) {
  std::vector<ChannelMixWeights> weights;
  weights.reserve(in_channels);

  if (channel_mask != 0) {
    DWORD remaining = channel_mask;
    bool any_nonzero = false;
    for (int bit = 0; bit < 32 && weights.size() < in_channels; ++bit) {
      const DWORD mask = static_cast<DWORD>(1U) << bit;
      if ((remaining & mask) != 0) {
        const ChannelMixWeights w = WeightsForSpeakerBit(mask);
        if (w.left_q10 != 0 || w.right_q10 != 0) {
          any_nonzero = true;
        }
        weights.push_back(w);
        remaining &= ~mask;
      }
    }
    if (any_nonzero) {
      while (weights.size() < in_channels) {
        weights.push_back({0, 0});
      }
      return weights;
    }
    weights.clear();
  }

  // Fallback standard channel order when dwChannelMask is 0.
  for (size_t c = 0; c < in_channels; ++c) {
    if (in_channels == 1) {
      weights.push_back({1024, 1024});
    } else if (c == 0) {
      weights.push_back({1024, 0});  // FL
    } else if (c == 1) {
      weights.push_back({0, 1024});  // FR
    } else if (in_channels == 4) {
      // Quad: FL, FR, BL, BR
      weights.push_back(c == 2 ? ChannelMixWeights{724, 0}
                               : ChannelMixWeights{0, 724});
    } else if (in_channels >= 6) {
      // 5.1 / 7.1: FL, FR, FC, LFE, BL, BR [, SL, SR]
      switch (c) {
        case 2:
          weights.push_back({724, 724});  // FC
          break;
        case 4:
        case 6:
          weights.push_back({724, 0});  // BL, SL
          break;
        case 5:
        case 7:
          weights.push_back({0, 724});  // BR, SR
          break;
        default:
          weights.push_back({0, 0});  // LFE or unknown extra
          break;
      }
    } else {
      weights.push_back({0, 0});
    }
  }
  return weights;
}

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

  ~ActivationCompletionHandler() {
    if (client_) {
      client_->Release();
      client_ = nullptr;
    }
  }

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

IAudioClient* ActivateProcessLoopbackClient(DWORD target_pid,
                                            PROCESS_LOOPBACK_MODE mode) {
  auto* handler = new ActivationCompletionHandler();

  AUDIOCLIENT_ACTIVATION_PARAMS ap = {};
  ap.ActivationType = AUDIOCLIENT_ACTIVATION_TYPE_PROCESS_LOOPBACK;
  ap.ProcessLoopbackParams.TargetProcessId = target_pid;
  ap.ProcessLoopbackParams.ProcessLoopbackMode = mode;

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
    return nullptr;
  }

  if (!handler->event_) {
    std::cerr
        << "[LoopbackCapturer] CreateEvent failed for activation handler.\n";
    if (async_op) async_op->Release();
    handler->Release();
    return nullptr;
  }

  const DWORD wait_res = WaitForSingleObject(handler->event_.get(), 5000);
  if (async_op) async_op->Release();

  if (wait_res != WAIT_OBJECT_0 || FAILED(handler->activation_result_) ||
      !handler->client_) {
    std::cerr << "[LoopbackCapturer] Activation completed with error: wait="
              << wait_res << " hr=0x" << std::hex << handler->activation_result_
              << std::dec << "\n";
    if (wait_res == WAIT_OBJECT_0 && handler->client_) {
      handler->client_->Release();
      handler->client_ = nullptr;
    }
    handler->Release();
    return nullptr;
  }

  IAudioClient* client = handler->client_;
  handler->client_ = nullptr;
  handler->Release();
  return client;
}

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

  std::cerr << "[LoopbackCapturer] Started (rate=" << mix_format_->nSamplesPerSec
            << " ch=" << mix_format_->nChannels
            << " bits=" << mix_format_->wBitsPerSample
            << " float=" << (IsFloatFormat(mix_format_) ? 1 : 0)
            << " blockAlign=" << mix_format_->nBlockAlign << " mask=0x"
            << std::hex << ExtractChannelMask(mix_format_) << std::dec
            << " event=" << (use_event_callback_ ? 1 : 0) << ").\n";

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
//
// VIRTUAL_AUDIO_DEVICE_PROCESS_LOOPBACK does not belong to any hardware render
// endpoint and does not implement GetMixFormat(). Request an explicit 48 kHz
// 2-channel stereo format (FL|FR) with AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM so
// Windows' audio engine cleanly downmixes/resamples multi-channel, Spatial
// Audio, or non-48 kHz streams into canonical stereo before capture.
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

    const DWORD pid = (target_pid_ != 0) ? target_pid_ : GetCurrentProcessId();
    const PROCESS_LOOPBACK_MODE mode =
        (target_pid_ != 0)
            ? PROCESS_LOOPBACK_MODE_INCLUDE_TARGET_PROCESS_TREE
            : PROCESS_LOOPBACK_MODE_EXCLUDE_TARGET_PROCESS_TREE;

    constexpr DWORD kBaseFlags =
        AUDCLNT_STREAMFLAGS_LOOPBACK | AUDCLNT_STREAMFLAGS_EVENTCALLBACK;
    constexpr DWORD kAutoConvertFlags =
        kBaseFlags | AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM |
        AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY;

    struct InitAttempt {
      const char* label;
      WAVEFORMATEX* (*alloc_format)();
      DWORD flags;
    };
    const InitAttempt attempts[] = {
        {"stereo_f32_autoconvert", AllocateStereoFloat32Format,
         kAutoConvertFlags},
        {"stereo_f32", AllocateStereoFloat32Format, kBaseFlags},
        {"stereo_s16_autoconvert", AllocateStereoPcm16Format,
         kAutoConvertFlags},
        {"endpoint_mix_format", QueryDefaultRenderMixFormat, kBaseFlags},
    };

    for (const auto& attempt : attempts) {
      WAVEFORMATEX* fmt = attempt.alloc_format();
      if (!fmt) continue;

      IAudioClient* client = ActivateProcessLoopbackClient(pid, mode);
      if (!client) {
        CoTaskMemFree(fmt);
        break;
      }

      const HRESULT hr = client->Initialize(
          AUDCLNT_SHAREMODE_SHARED, attempt.flags, 0, 0, fmt, nullptr);
      if (SUCCEEDED(hr)) {
        result.client = client;
        result.fmt = fmt;
        break;
      }

      std::cerr << "[LoopbackCapturer] Process loopback Initialize("
                << attempt.label << ") failed: 0x" << std::hex << hr << std::dec
                << "\n";
      CoTaskMemFree(fmt);
      client->Release();
    }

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
  const bool is_float = IsFloatFormat(mix_format_);
  const DWORD channel_mask = ExtractChannelMask(mix_format_);

  SampleExtractor extractor = ExtractInt16;
  if (is_float && bits == 32) {
    extractor = ExtractFloat32;
  } else if (!is_float && bits == 32) {
    extractor = ExtractInt32;
  } else if (!is_float && bits == 24) {
    extractor = ExtractInt24;
  }

  const size_t bytes_per_sample = static_cast<size_t>(bits / 8);
  const size_t min_frame_bytes = in_channels * bytes_per_sample;
  const size_t frame_stride =
      (mix_format_->nBlockAlign >= min_frame_bytes)
          ? static_cast<size_t>(mix_format_->nBlockAlign)
          : min_frame_bytes;
  const size_t channel_stride =
      (in_channels > 0 && (frame_stride % in_channels) == 0)
          ? (frame_stride / in_channels)
          : bytes_per_sample;
  const bool direct_stereo =
      (in_channels == 2 &&
       (channel_mask == 0 || channel_mask == kSpeakerStereo));
  const std::vector<ChannelMixWeights> downmix_table =
      (in_channels > 1 && !direct_stereo)
          ? BuildDownmixTable(in_channels, channel_mask)
          : std::vector<ChannelMixWeights>();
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
        } else if (direct_stereo) {
          for (size_t f = 0; f < num_frames; ++f) {
            const BYTE* frame_ptr = data + (f * frame_stride);
            in_stereo[f * kTargetChannels] = extractor(frame_ptr);
            in_stereo[f * kTargetChannels + 1] =
                extractor(frame_ptr + channel_stride);
          }
        } else if (in_channels == 1) {
          for (size_t f = 0; f < num_frames; ++f) {
            const BYTE* frame_ptr = data + (f * frame_stride);
            const int16_t sample = extractor(frame_ptr);
            in_stereo[f * kTargetChannels] = sample;
            in_stereo[f * kTargetChannels + 1] = sample;
          }
        } else {
          for (size_t f = 0; f < num_frames; ++f) {
            const BYTE* frame_ptr = data + (f * frame_stride);
            int32_t acc_left = 0;
            int32_t acc_right = 0;
            for (size_t c = 0; c < in_channels; ++c) {
              const auto& w = downmix_table[c];
              if (w.left_q10 == 0 && w.right_q10 == 0) continue;
              const int32_t sample =
                  extractor(frame_ptr + (c * channel_stride));
              acc_left += (sample * w.left_q10) / 1024;
              acc_right += (sample * w.right_q10) / 1024;
            }
            in_stereo[f * kTargetChannels] = ClampToInt16(acc_left);
            in_stereo[f * kTargetChannels + 1] = ClampToInt16(acc_right);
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

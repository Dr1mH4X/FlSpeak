#ifdef _WIN32

#ifndef NOMINMAX
#define NOMINMAX
#endif

#include "hdr_screen_capturer.h"

#include <asyncinfo.h>
#include <d3d11.h>
#include <d3d11_4.h>
#include <d3dcommon.h>
#include <dxgi1_6.h>
#include <objbase.h>
#include <roapi.h>
#include <windows.foundation.h>
#include <windows.foundation.metadata.h>
#include <windows.graphics.capture.h>
#include <windows.graphics.capture.interop.h>
#include <windows.graphics.directx.direct3d11.h>
#include <windows.graphics.directx.direct3d11.interop.h>
#include <windows.graphics.directx.h>
#include <windows.graphics.h>
#include <windows.security.authorization.appcapabilityaccess.h>
#include <winstring.h>
#include <wrl/client.h>

#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <iostream>
#include <limits>
#include <memory>
#include <mutex>
#include <new>
#include <string>
#include <utility>
#include <vector>

#include "rtc_video_frame.h"

namespace flutter_webrtc_plugin {

namespace {

using Microsoft::WRL::ComPtr;
namespace WGC = ABI::Windows::Graphics::Capture;
namespace WGDX = ABI::Windows::Graphics::DirectX;
namespace WGD3D = ABI::Windows::Graphics::DirectX::Direct3D11;
namespace WF = ABI::Windows::Foundation;
namespace Access = ABI::Windows::Security::Authorization::AppCapabilityAccess;

// Local binary-compatible definition of DISPLAYCONFIG_SDR_WHITE_LEVEL so this
// file builds cleanly regardless of Windows SDK minor revision.
struct SdrWhiteLevelPacket {
  DISPLAYCONFIG_DEVICE_INFO_HEADER header;
  ULONG sdr_white_level;
};

constexpr DISPLAYCONFIG_DEVICE_INFO_TYPE kDisplayConfigGetSdrWhiteLevel =
    static_cast<DISPLAYCONFIG_DEVICE_INFO_TYPE>(11);

constexpr int32_t kWgcBufferCount = 2;
constexpr int kMaxDrainFramesPerTick = 4;
constexpr int kMaxCaptureDimension = 16384;
constexpr DWORD kFirstFrameWaitMs = 16;
constexpr DWORD kBorderlessAccessWaitMs = 500;
constexpr auto kOutputStateRefreshInterval = std::chrono::seconds(1);
constexpr auto kRecoveryRetryDelay = std::chrono::milliseconds(150);

// Fullscreen triangle vertex shader (no vertex buffer required).
const char kVertexShaderSource[] =
    "float4 main(uint id : SV_VertexID) : SV_Position {\n"
    "  float2 uv = float2((id << 1) & 2, id & 2);\n"
    "  return float4(uv * float2(2.0, -2.0) + float2(-1.0, 1.0), 0.0, 1.0);\n"
    "}\n";

// Normalizes linear scRGB FP16 desktop frames by inv_sdr_white and encodes
// IEC 61966-2-1 sRGB. WGC delivers upright frames with cursor embedded when
// enabled, so no rotation or cursor compositing pass is needed.
const char kPixelShaderSource[] =
    "Texture2D<float4> src : register(t0);\n"
    "cbuffer Params : register(b0) {\n"
    "  float inv_sdr_white;\n"
    "  int pad0;\n"
    "  int pad1;\n"
    "  int pad2;\n"
    "};\n"
    "float4 main(float4 pos : SV_Position) : SV_Target {\n"
    "  float3 rgb = src.Load(int3(int2(pos.xy), 0)).rgb;\n"
    "  float3 lin = saturate(rgb * inv_sdr_white);\n"
    "  float3 lo = lin * 12.92;\n"
    "  float3 hi = 1.055 * pow(max(lin, 0.0031308), 1.0 / 2.4) - 0.055;\n"
    "  return float4(lerp(hi, lo, step(lin, 0.0031308)), 1.0);\n"
    "}\n";

struct ShaderParams {
  float inv_sdr_white = 1.0f;
  int32_t pad0 = 0;
  int32_t pad1 = 0;
  int32_t pad2 = 0;
};
static_assert(sizeof(ShaderParams) == 16,
              "D3D11 constant buffer must be 16-byte aligned");

std::string FormatHresult(HRESULT hr) {
  char buf[16] = {};
  std::snprintf(buf, sizeof(buf), "0x%08lX", static_cast<unsigned long>(hr));
  return std::string(buf);
}

std::string FormatStageError(const char* stage, HRESULT hr) {
  return std::string(stage) + "=" + FormatHresult(hr);
}

void AppendError(std::string* dst, const std::string& item) {
  if (!dst || item.empty()) {
    return;
  }
  if (!dst->empty()) {
    dst->append("; ");
  }
  dst->append(item);
}

using D3DCompileFn = HRESULT(WINAPI*)(LPCVOID pSrcData,
                                      SIZE_T SrcDataSize,
                                      LPCSTR pSourceName,
                                      const D3D_SHADER_MACRO* pDefines,
                                      ID3DInclude* pInclude,
                                      LPCSTR pEntrypoint,
                                      LPCSTR pTarget,
                                      UINT Flags1,
                                      UINT Flags2,
                                      ID3DBlob** ppCode,
                                      ID3DBlob** ppErrorMsgs);

using CreateDirect3D11DeviceFromDXGIDeviceFn =
    HRESULT(WINAPI*)(IDXGIDevice* dxgiDevice, IInspectable** graphicsDevice);

// Owns a module reference and releases it with FreeLibrary on scope exit.
class ScopedModule {
 public:
  explicit ScopedModule(HMODULE module) : module_(module) {}
  ~ScopedModule() {
    if (module_) {
      FreeLibrary(module_);
    }
  }

  ScopedModule(const ScopedModule&) = delete;
  ScopedModule& operator=(const ScopedModule&) = delete;

  HMODULE get() const { return module_; }

 private:
  HMODULE module_;
};

// DXBC bytecode copied out of an ID3DBlob into nothrow-allocated memory so it
// outlives d3dcompiler_47.dll.
struct ShaderBytecode {
  std::unique_ptr<uint8_t[]> data;
  size_t size = 0;

  bool empty() const { return !data || size == 0; }
};

bool CopyBlobBytecode(ID3DBlob* blob, ShaderBytecode* out) {
  if (!blob || !out) {
    return false;
  }
  const void* src = blob->GetBufferPointer();
  const size_t size = blob->GetBufferSize();
  if (!src || size == 0) {
    return false;
  }
  std::unique_ptr<uint8_t[]> data(new (std::nothrow) uint8_t[size]);
  if (!data) {
    return false;
  }
  std::memcpy(data.get(), src, size);
  out->data = std::move(data);
  out->size = size;
  return true;
}

void LogCompilerErrorBlob(const char* target, ID3DBlob* error_blob) {
  if (!error_blob || !error_blob->GetBufferPointer() ||
      error_blob->GetBufferSize() == 0) {
    return;
  }
  constexpr size_t kMaxLoggedChars = 512;
  const size_t size = error_blob->GetBufferSize();
  const int len = static_cast<int>(size < kMaxLoggedChars ? size
                                                          : kMaxLoggedChars);
  std::fprintf(stderr, "[HdrScreenCapturer] D3DCompile(%s): %.*s\n", target,
               len, static_cast<const char*>(error_blob->GetBufferPointer()));
}

// Process-wide DXBC cache. Both entries are published together under `mutex`
// and never modified afterwards, so readers may use them without the lock.
// Intentionally leaked (like the other process-wide singletons in this plugin)
// to avoid static destruction order hazards at process exit.
struct CompiledShaderCache {
  std::mutex mutex;
  ShaderBytecode vertex;
  ShaderBytecode pixel;
};

CompiledShaderCache* GetCompiledShaderCache() {
  static CompiledShaderCache* const cache =
      new (std::nothrow) CompiledShaderCache();
  return cache;
}

// Loads d3dcompiler_47.dll from System32 only for the duration of this call,
// compiles both shaders, copies their DXBC out, and unloads the DLL before
// returning so it never stays resident in the process.
bool CompileShaderBytecodeUnlocked(ShaderBytecode* out_vertex,
                                   ShaderBytecode* out_pixel,
                                   std::string* out_error) {
  // Declared before every ID3DBlob below, so it is destroyed last: all blobs
  // returned by d3dcompiler_47.dll (code and error alike, on success and
  // failure paths) are released before FreeLibrary runs.
  ScopedModule compiler(LoadLibraryExW(L"d3dcompiler_47.dll", nullptr,
                                       LOAD_LIBRARY_SEARCH_SYSTEM32));
  if (!compiler.get()) {
    AppendError(out_error,
                FormatStageError("LoadLibrary_d3dcompiler_47",
                                 HRESULT_FROM_WIN32(GetLastError())));
    return false;
  }
  const auto compile = reinterpret_cast<D3DCompileFn>(
      GetProcAddress(compiler.get(), "D3DCompile"));
  if (!compile) {
    AppendError(out_error, "D3DCompile_export_missing");
    return false;
  }

  ComPtr<ID3DBlob> vertex_code;
  ComPtr<ID3DBlob> pixel_code;
  ComPtr<ID3DBlob> error_blob;

  HRESULT hr = compile(kVertexShaderSource, sizeof(kVertexShaderSource) - 1,
                       nullptr, nullptr, nullptr, "main", "vs_4_0", 0, 0,
                       vertex_code.ReleaseAndGetAddressOf(),
                       error_blob.ReleaseAndGetAddressOf());
  if (FAILED(hr) || !vertex_code) {
    LogCompilerErrorBlob("vs_4_0", error_blob.Get());
    AppendError(out_error,
                FormatStageError("vs_4_0", FAILED(hr) ? hr : E_FAIL));
    return false;
  }

  hr = compile(kPixelShaderSource, sizeof(kPixelShaderSource) - 1, nullptr,
               nullptr, nullptr, "main", "ps_4_0", 0, 0,
               pixel_code.ReleaseAndGetAddressOf(),
               error_blob.ReleaseAndGetAddressOf());
  if (FAILED(hr) || !pixel_code) {
    LogCompilerErrorBlob("ps_4_0", error_blob.Get());
    AppendError(out_error,
                FormatStageError("ps_4_0", FAILED(hr) ? hr : E_FAIL));
    return false;
  }

  ShaderBytecode vertex;
  ShaderBytecode pixel;
  if (!CopyBlobBytecode(vertex_code.Get(), &vertex) ||
      !CopyBlobBytecode(pixel_code.Get(), &pixel)) {
    AppendError(out_error, "shader_bytecode_out_of_memory");
    return false;
  }

  *out_vertex = std::move(vertex);
  *out_pixel = std::move(pixel);
  return true;
}

// Returns the cached DXBC bytecode, compiling it on first use. Failures are not
// cached, so a later session retries (e.g. after a transient OOM).
bool GetCompiledShaderBytecode(const ShaderBytecode** out_vertex,
                               const ShaderBytecode** out_pixel,
                               std::string* out_error) {
  CompiledShaderCache* cache = GetCompiledShaderCache();
  if (!cache) {
    AppendError(out_error, "shader_cache_out_of_memory");
    return false;
  }
  std::lock_guard<std::mutex> lock(cache->mutex);
  if (cache->vertex.empty() || cache->pixel.empty()) {
    ShaderBytecode vertex;
    ShaderBytecode pixel;
    if (!CompileShaderBytecodeUnlocked(&vertex, &pixel, out_error)) {
      return false;
    }
    cache->vertex = std::move(vertex);
    cache->pixel = std::move(pixel);
  }
  *out_vertex = &cache->vertex;
  *out_pixel = &cache->pixel;
  return true;
}

CreateDirect3D11DeviceFromDXGIDeviceFn LoadCreateDirect3D11Device() {
  static CreateDirect3D11DeviceFromDXGIDeviceFn fn =
      []() -> CreateDirect3D11DeviceFromDXGIDeviceFn {
    // d3d11.dll is statically linked into flutter_webrtc_plugin, so
    // GetModuleHandleW avoids taking an extra loader reference.
    HMODULE mod = GetModuleHandleW(L"d3d11.dll");
    bool loaded_here = false;
    if (!mod) {
      mod = LoadLibraryExW(L"d3d11.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
      loaded_here = (mod != nullptr);
    }
    if (!mod) {
      return nullptr;
    }
    auto proc = reinterpret_cast<CreateDirect3D11DeviceFromDXGIDeviceFn>(
        GetProcAddress(mod, "CreateDirect3D11DeviceFromDXGIDevice"));
    if (!proc && loaded_here) {
      FreeLibrary(mod);
    }
    return proc;
  }();
  return fn;
}

class ScopedHString {
 public:
  ScopedHString() = default;
  ~ScopedHString() { Reset(); }

  ScopedHString(const ScopedHString&) = delete;
  ScopedHString& operator=(const ScopedHString&) = delete;

  HRESULT Init(const wchar_t* text) {
    Reset();
    if (!text) {
      return E_INVALIDARG;
    }
    size_t len = 0;
    while (text[len] != L'\0') {
      ++len;
    }
    if (len > static_cast<size_t>((std::numeric_limits<UINT32>::max)())) {
      return E_INVALIDARG;
    }
    return WindowsCreateString(text, static_cast<UINT32>(len), &value_);
  }

  void Reset() {
    if (value_) {
      WindowsDeleteString(value_);
      value_ = nullptr;
    }
  }

  HSTRING get() const { return value_; }

 private:
  HSTRING value_ = nullptr;
};

template <typename Interface>
HRESULT GetWinRtActivationFactory(const wchar_t* runtime_class_id,
                                  Interface** out_factory) {
  if (!out_factory) {
    return E_POINTER;
  }
  *out_factory = nullptr;
  ScopedHString class_id;
  HRESULT hr = class_id.Init(runtime_class_id);
  if (FAILED(hr)) {
    return hr;
  }
  return RoGetActivationFactory(class_id.get(), IID_PPV_ARGS(out_factory));
}

void CloseWinRtObject(IUnknown* obj) {
  if (!obj) {
    return;
  }
  ComPtr<WF::IClosable> closable;
  if (SUCCEEDED(obj->QueryInterface(IID_PPV_ARGS(&closable))) && closable) {
    closable->Close();
  }
}

// Holds a reference and closes a WinRT IClosable object on scope exit unless
// dismissed, so early caller Resets can never leave a dangling raw pointer.
class ScopedWinRtClose {
 public:
  explicit ScopedWinRtClose(IUnknown* obj = nullptr) : obj_(obj) {}
  ~ScopedWinRtClose() {
    if (obj_) {
      CloseWinRtObject(obj_.Get());
      obj_.Reset();
    }
  }

  ScopedWinRtClose(const ScopedWinRtClose&) = delete;
  ScopedWinRtClose& operator=(const ScopedWinRtClose&) = delete;

  void Dismiss() { obj_.Reset(); }

 private:
  ComPtr<IUnknown> obj_;
};

class ScopedD3dMultithreadLock {
 public:
  explicit ScopedD3dMultithreadLock(ID3D11Multithread* mt) : mt_(mt) {
    if (mt_) {
      mt_->Enter();
    }
  }
  ~ScopedD3dMultithreadLock() {
    if (mt_) {
      mt_->Leave();
    }
  }

  ScopedD3dMultithreadLock(const ScopedD3dMultithreadLock&) = delete;
  ScopedD3dMultithreadLock& operator=(const ScopedD3dMultithreadLock&) = delete;

 private:
  ID3D11Multithread* mt_;
};

// Nothrow byte buffer for multi-MB I420 planes under _HAS_EXCEPTIONS=0.
// Releases old memory before allocating on resize to avoid old+new RAM peaks.
class NothrowByteBuffer {
 public:
  NothrowByteBuffer() = default;
  ~NothrowByteBuffer() = default;

  NothrowByteBuffer(const NothrowByteBuffer&) = delete;
  NothrowByteBuffer& operator=(const NothrowByteBuffer&) = delete;

  bool EnsureSize(size_t new_size) {
    if (new_size == 0) {
      Reset();
      return true;
    }
    if (data_ && new_size <= capacity_ && new_size >= capacity_ / 2u) {
      return true;
    }
    Reset();
    std::unique_ptr<uint8_t[]> next(new (std::nothrow) uint8_t[new_size]);
    if (!next) {
      return false;
    }
    data_ = std::move(next);
    capacity_ = new_size;
    return true;
  }

  void Reset() {
    data_.reset();
    capacity_ = 0;
  }

  uint8_t* data() const { return data_.get(); }

 private:
  std::unique_ptr<uint8_t[]> data_;
  size_t capacity_ = 0;
};

class OwnedWin32Event {
 public:
  OwnedWin32Event() = default;
  explicit OwnedWin32Event(bool manual_reset)
      : handle_(CreateEventW(nullptr, manual_reset ? TRUE : FALSE, FALSE,
                             nullptr)) {}
  ~OwnedWin32Event() {
    if (handle_) {
      CloseHandle(handle_);
      handle_ = nullptr;
    }
  }

  OwnedWin32Event(const OwnedWin32Event&) = delete;
  OwnedWin32Event& operator=(const OwnedWin32Event&) = delete;

  bool IsValid() const { return handle_ != nullptr; }
  HANDLE get() const { return handle_; }
  void Signal() const {
    if (handle_) {
      SetEvent(handle_);
    }
  }

 private:
  HANDLE handle_ = nullptr;
};

// Waits for `wait_handle` up to `timeout_ms`, aborting immediately if
// `stop_handle` is signaled. Returns true iff `wait_handle` became signaled.
bool WaitWithStop(HANDLE wait_handle, HANDLE stop_handle, DWORD timeout_ms) {
  if (!wait_handle) {
    return false;
  }
  if (!stop_handle) {
    return WaitForSingleObject(wait_handle, timeout_ms) == WAIT_OBJECT_0;
  }
  const HANDLE handles[2] = {stop_handle, wait_handle};
  return WaitForMultipleObjects(2, handles, FALSE, timeout_ms) ==
         (WAIT_OBJECT_0 + 1);
}

// Shared across WGC worker callbacks and the capture thread so late callbacks
// racing with teardown can never dereference a destroyed capture context.
struct WgcSharedSignals {
  OwnedWin32Event frame_event{false};
  std::atomic<bool> item_closed{false};
};

// Minimal agile COM base implementing IUnknown, Interface, IAgileObject, and
// aggregated Free-Threaded Marshaler (IMarshal) without throwing or WRL
// RuntimeClass boilerplate.
template <typename Interface>
class AgileComBase : public Interface, public IAgileObject {
 public:
  AgileComBase() {
    CoCreateFreeThreadedMarshaler(static_cast<Interface*>(this), &ftm_);
  }

  HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void** ppv) override {
    if (!ppv) {
      return E_POINTER;
    }
    if (riid == __uuidof(IUnknown) || riid == __uuidof(Interface)) {
      *ppv = static_cast<Interface*>(this);
      AddRef();
      return S_OK;
    }
    if (riid == __uuidof(IAgileObject)) {
      *ppv = static_cast<IAgileObject*>(this);
      AddRef();
      return S_OK;
    }
    if (riid == IID_IMarshal && ftm_) {
      return ftm_->QueryInterface(riid, ppv);
    }
    *ppv = nullptr;
    return E_NOINTERFACE;
  }

  ULONG STDMETHODCALLTYPE AddRef() override {
    return ref_count_.fetch_add(1, std::memory_order_relaxed) + 1;
  }

  ULONG STDMETHODCALLTYPE Release() override {
    const ULONG remaining =
        ref_count_.fetch_sub(1, std::memory_order_acq_rel) - 1;
    if (remaining == 0) {
      delete this;
    }
    return remaining;
  }

 protected:
  virtual ~AgileComBase() = default;

 private:
  std::atomic<ULONG> ref_count_{1};
  ComPtr<IUnknown> ftm_;
};

using FrameArrivedHandlerInterface =
    WF::ITypedEventHandler<WGC::Direct3D11CaptureFramePool*, IInspectable*>;

class AgileFrameArrivedHandler final
    : public AgileComBase<FrameArrivedHandlerInterface> {
 public:
  explicit AgileFrameArrivedHandler(std::shared_ptr<WgcSharedSignals> signals)
      : signals_(std::move(signals)) {}

  HRESULT STDMETHODCALLTYPE Invoke(WGC::IDirect3D11CaptureFramePool* /*sender*/,
                                   IInspectable* /*args*/) override {
    if (signals_) {
      signals_->frame_event.Signal();
    }
    return S_OK;
  }

 private:
  ~AgileFrameArrivedHandler() override = default;
  std::shared_ptr<WgcSharedSignals> signals_;
};

using ItemClosedHandlerInterface =
    WF::ITypedEventHandler<WGC::GraphicsCaptureItem*, IInspectable*>;

class AgileItemClosedHandler final
    : public AgileComBase<ItemClosedHandlerInterface> {
 public:
  explicit AgileItemClosedHandler(std::shared_ptr<WgcSharedSignals> signals)
      : signals_(std::move(signals)) {}

  HRESULT STDMETHODCALLTYPE Invoke(WGC::IGraphicsCaptureItem* /*sender*/,
                                   IInspectable* /*args*/) override {
    if (signals_) {
      signals_->item_closed.store(true, std::memory_order_release);
      signals_->frame_event.Signal();
    }
    return S_OK;
  }

 private:
  ~AgileItemClosedHandler() override = default;
  std::shared_ptr<WgcSharedSignals> signals_;
};

using BorderlessCompletedInterface =
    WF::IAsyncOperationCompletedHandler<Access::AppCapabilityAccessStatus>;

class AgileBorderlessCompletedHandler final
    : public AgileComBase<BorderlessCompletedInterface> {
 public:
  explicit AgileBorderlessCompletedHandler(
      std::shared_ptr<OwnedWin32Event> done_event)
      : done_event_(std::move(done_event)) {}

  HRESULT STDMETHODCALLTYPE Invoke(
      WF::IAsyncOperation<Access::AppCapabilityAccessStatus>* /*async_info*/,
      WF::AsyncStatus /*async_status*/) override {
    if (done_event_) {
      done_event_->Signal();
    }
    return S_OK;
  }

 private:
  ~AgileBorderlessCompletedHandler() override = default;
  std::shared_ptr<OwnedWin32Event> done_event_;
};

// Best-effort borderless capability request on Windows 11. Always interruptible
// by `stop_event` and never hard-blocks setting IsBorderRequired(false) on
// unpackaged Win32 apps where RequestAccessAsync is unnecessary or unsupported.
void RequestBorderlessCaptureAccess(HANDLE stop_event) {
  ComPtr<WF::Metadata::IApiInformationStatics> api_info;
  if (FAILED(GetWinRtActivationFactory(
          RuntimeClass_Windows_Foundation_Metadata_ApiInformation,
          api_info.ReleaseAndGetAddressOf())) ||
      !api_info) {
    return;
  }

  ScopedHString session_type;
  ScopedHString border_property;
  if (FAILED(session_type.Init(
          L"Windows.Graphics.Capture.GraphicsCaptureSession")) ||
      FAILED(border_property.Init(L"IsBorderRequired"))) {
    return;
  }

  boolean has_border_property = 0;
  if (FAILED(api_info->IsPropertyPresent(session_type.get(),
                                         border_property.get(),
                                         &has_border_property)) ||
      has_border_property == 0) {
    return;
  }

  ComPtr<WGC::IGraphicsCaptureAccessStatics> access;
  if (FAILED(GetWinRtActivationFactory(
          RuntimeClass_Windows_Graphics_Capture_GraphicsCaptureAccess,
          access.ReleaseAndGetAddressOf())) ||
      !access) {
    return;
  }

  ComPtr<WF::IAsyncOperation<Access::AppCapabilityAccessStatus>> request;
  if (FAILED(access->RequestAccessAsync(
          WGC::GraphicsCaptureAccessKind_Borderless, &request)) ||
      !request) {
    return;
  }

  ComPtr<WF::IAsyncInfo> async_info;
  (void)request.As(&async_info);
  struct ScopedAsyncInfoClose {
    ComPtr<WF::IAsyncInfo> info;
    ~ScopedAsyncInfoClose() {
      if (info) {
        info->Close();
      }
    }
  } close_async{async_info};

  std::shared_ptr<OwnedWin32Event> done_event(
      new (std::nothrow) OwnedWin32Event(true));
  if (!done_event || !done_event->IsValid()) {
    if (async_info) {
      async_info->Cancel();
    }
    return;
  }

  ComPtr<BorderlessCompletedInterface> handler;
  handler.Attach(new (std::nothrow) AgileBorderlessCompletedHandler(done_event));
  if (!handler || FAILED(request->put_Completed(handler.Get()))) {
    if (async_info) {
      async_info->Cancel();
    }
    return;
  }

  if (!WaitWithStop(done_event->get(), stop_event, kBorderlessAccessWaitMs)) {
    if (async_info) {
      async_info->Cancel();
    }
    return;
  }

  Access::AppCapabilityAccessStatus status =
      Access::AppCapabilityAccessStatus_DeniedBySystem;
  (void)request->GetResults(&status);
}

std::wstring BoundedWideString(const WCHAR* buf, size_t max_chars) {
  if (!buf || max_chars == 0) {
    return std::wstring();
  }
  size_t len = 0;
  while (len < max_chars && buf[len] != L'\0') {
    ++len;
  }
  return std::wstring(buf, len);
}

bool IsValidDesktopRect(const RECT& rect) {
  return rect.right > rect.left && rect.bottom > rect.top;
}

bool IsMonitorHandleValid(HMONITOR hmonitor) {
  if (!hmonitor) {
    return false;
  }
  MONITORINFO info = {};
  info.cbSize = sizeof(info);
  return GetMonitorInfoW(hmonitor, &info) != FALSE;
}

std::vector<hdr_capture::GdiDisplayEntry> EnumerateActiveGdiDisplays() {
  std::vector<hdr_capture::GdiDisplayEntry> result;
  for (DWORD idx = 0;; ++idx) {
    DISPLAY_DEVICEW device = {};
    device.cb = sizeof(device);
    if (!EnumDisplayDevicesW(nullptr, idx, &device, 0)) {
      break;
    }
    if ((device.StateFlags & DISPLAY_DEVICE_ACTIVE) == 0) {
      continue;
    }
    hdr_capture::GdiDisplayEntry entry;
    entry.device_index = static_cast<int64_t>(idx);
    entry.device_name =
        BoundedWideString(device.DeviceName, ARRAYSIZE(device.DeviceName));
    result.push_back(std::move(entry));
  }
  return result;
}

struct ResolvedDxgiOutput {
  ComPtr<IDXGIFactory1> factory;
  ComPtr<IDXGIAdapter1> adapter;
  ComPtr<IDXGIOutput> output;
  ComPtr<IDXGIOutput6> output6;
  HMONITOR hmonitor = nullptr;
  std::wstring device_name;
  LUID adapter_luid = {};
};

bool ResolveDxgiOutput(int64_t screen_id,
                       const std::wstring& preferred_device_name,
                       ResolvedDxgiOutput* out) {
  ComPtr<IDXGIFactory1> factory;
  const HRESULT factory_hr = CreateDXGIFactory1(IID_PPV_ARGS(&factory));
  if (FAILED(factory_hr) || !factory) {
    return false;
  }

  struct Candidate {
    ComPtr<IDXGIAdapter1> adapter;
    ComPtr<IDXGIOutput> output;
    HMONITOR hmonitor = nullptr;
    std::wstring device_name;
    LUID adapter_luid = {};
  };

  std::vector<Candidate> candidates;
  std::vector<std::wstring> dxgi_names;

  for (UINT adapter_idx = 0;; ++adapter_idx) {
    ComPtr<IDXGIAdapter1> adapter;
    const HRESULT adapter_hr = factory->EnumAdapters1(adapter_idx, &adapter);
    if (adapter_hr == DXGI_ERROR_NOT_FOUND) {
      break;
    }
    if (FAILED(adapter_hr) || !adapter) {
      continue;
    }
    DXGI_ADAPTER_DESC1 adapter_desc = {};
    if (FAILED(adapter->GetDesc1(&adapter_desc))) {
      continue;
    }

    for (UINT output_idx = 0;; ++output_idx) {
      ComPtr<IDXGIOutput> output;
      const HRESULT output_hr = adapter->EnumOutputs(output_idx, &output);
      if (output_hr == DXGI_ERROR_NOT_FOUND) {
        break;
      }
      if (FAILED(output_hr) || !output) {
        continue;
      }
      DXGI_OUTPUT_DESC desc = {};
      if (FAILED(output->GetDesc(&desc))) {
        continue;
      }
      if (!desc.AttachedToDesktop ||
          !IsValidDesktopRect(desc.DesktopCoordinates)) {
        continue;
      }

      std::wstring name =
          BoundedWideString(desc.DeviceName, ARRAYSIZE(desc.DeviceName));
      dxgi_names.push_back(name);
      Candidate c;
      c.adapter = adapter;
      c.output = output;
      c.hmonitor = desc.Monitor;
      c.device_name = std::move(name);
      c.adapter_luid = adapter_desc.AdapterLuid;
      candidates.push_back(std::move(c));
    }
  }

  if (candidates.empty()) {
    return false;
  }

  std::wstring target_name;
  if (!preferred_device_name.empty()) {
    for (const auto& c : candidates) {
      if (c.device_name == preferred_device_name) {
        target_name = preferred_device_name;
        break;
      }
    }
  }
  if (target_name.empty()) {
    const auto gdi_displays = EnumerateActiveGdiDisplays();
    if (!hdr_capture::ResolveScreenIdToDeviceName(screen_id, gdi_displays,
                                                  dxgi_names, &target_name)) {
      return false;
    }
  }

  for (auto& c : candidates) {
    if (c.device_name == target_name) {
      out->factory = std::move(factory);
      out->adapter = std::move(c.adapter);
      out->output = std::move(c.output);
      out->output.As(&out->output6);
      out->hmonitor = c.hmonitor;
      out->device_name = std::move(c.device_name);
      out->adapter_luid = c.adapter_luid;
      return true;
    }
  }
  return false;
}

bool ReadOutputColorInfo(IDXGIOutput6* output6,
                         hdr_capture::DisplayColorMode* out_mode,
                         int* out_color_space) {
  if (!output6) {
    return false;
  }
  DXGI_OUTPUT_DESC1 desc1 = {};
  if (FAILED(output6->GetDesc1(&desc1))) {
    return false;
  }
  const int cs = static_cast<int>(desc1.ColorSpace);
  if (out_color_space) {
    *out_color_space = cs;
  }
  if (out_mode) {
    *out_mode = hdr_capture::ClassifyDxgiColorSpace(cs);
  }
  return true;
}

// Queries Windows' configured SDR content brightness for `device_name` in
// DISPLAYCONFIG units (1000 == 80 nits). Returns 0 when unavailable.
uint32_t QuerySdrWhiteLevel(const std::wstring& device_name) {
  if (device_name.empty()) {
    return 0;
  }

  std::vector<DISPLAYCONFIG_PATH_INFO> paths;
  std::vector<DISPLAYCONFIG_MODE_INFO> modes;
  UINT32 path_count = 0;
  UINT32 mode_count = 0;
  LONG status = ERROR_GEN_FAILURE;

  for (int attempt = 0; attempt < 3; ++attempt) {
    status = GetDisplayConfigBufferSizes(QDC_ONLY_ACTIVE_PATHS, &path_count,
                                         &mode_count);
    if (status != ERROR_SUCCESS || path_count == 0) {
      return 0;
    }
    paths.resize(path_count);
    modes.resize(mode_count);
    status = QueryDisplayConfig(QDC_ONLY_ACTIVE_PATHS, &path_count,
                                paths.data(), &mode_count, modes.data(),
                                nullptr);
    if (status == ERROR_SUCCESS) {
      break;
    }
    if (status != ERROR_INSUFFICIENT_BUFFER) {
      return 0;
    }
  }
  if (status != ERROR_SUCCESS) {
    return 0;
  }

  for (UINT32 i = 0; i < path_count; ++i) {
    DISPLAYCONFIG_SOURCE_DEVICE_NAME source_name = {};
    source_name.header.type = DISPLAYCONFIG_DEVICE_INFO_GET_SOURCE_NAME;
    source_name.header.size = sizeof(source_name);
    source_name.header.adapterId = paths[i].sourceInfo.adapterId;
    source_name.header.id = paths[i].sourceInfo.id;
    if (DisplayConfigGetDeviceInfo(&source_name.header) != ERROR_SUCCESS) {
      continue;
    }
    const std::wstring gdi_name = BoundedWideString(
        source_name.viewGdiDeviceName, ARRAYSIZE(source_name.viewGdiDeviceName));
    if (gdi_name != device_name) {
      continue;
    }

    SdrWhiteLevelPacket white = {};
    white.header.type = kDisplayConfigGetSdrWhiteLevel;
    white.header.size = sizeof(white);
    white.header.adapterId = paths[i].targetInfo.adapterId;
    white.header.id = paths[i].targetInfo.id;
    if (DisplayConfigGetDeviceInfo(&white.header) == ERROR_SUCCESS &&
        white.sdr_white_level >= hdr_capture::kMinValidSdrWhiteLevel &&
        white.sdr_white_level <= hdr_capture::kMaxValidSdrWhiteLevel) {
      return static_cast<uint32_t>(white.sdr_white_level);
    }
  }
  return 0;
}

bool SameLuid(const LUID& a, const LUID& b) {
  return a.LowPart == b.LowPart && a.HighPart == b.HighPart;
}

LUID QueryDeviceAdapterLuid(ID3D11Device* device, const LUID& fallback_luid) {
  if (!device) {
    return fallback_luid;
  }
  ComPtr<IDXGIDevice> dxgi_device;
  ComPtr<IDXGIAdapter> adapter;
  DXGI_ADAPTER_DESC desc = {};
  if (SUCCEEDED(device->QueryInterface(IID_PPV_ARGS(&dxgi_device))) &&
      dxgi_device && SUCCEEDED(dxgi_device->GetAdapter(&adapter)) && adapter &&
      SUCCEEDED(adapter->GetDesc(&desc))) {
    return desc.AdapterLuid;
  }
  return fallback_luid;
}

const char* ColorModeLabel(hdr_capture::DisplayColorMode mode) {
  switch (mode) {
    case hdr_capture::DisplayColorMode::kHdr:
      return "hdr";
    case hdr_capture::DisplayColorMode::kWcgSdr:
      return "wcg_sdr";
    case hdr_capture::DisplayColorMode::kSdr:
    default:
      return "sdr";
  }
}

// Owns all D3D11/DXGI/WGC WinRT COM state exclusively on the capturer's MTA
// thread so neither ID3D11DeviceContext nor WGC session objects are touched
// across threads or COM apartments.
class WgcHdrCaptureContext {
 public:
  WgcHdrCaptureContext(int64_t screen_id, bool show_cursor, HANDLE stop_event)
      : screen_id_(screen_id),
        show_cursor_(show_cursor),
        stop_event_(stop_event) {}

  ~WgcHdrCaptureContext() { ReleaseAll(); }

  bool Initialize(HdrCaptureInitDiagnostics* out_diag) {
    HdrCaptureInitDiagnostics diag;
    diag.capture_path = "fallback";

    ResolvedDxgiOutput resolved;
    if (!ResolveDxgiOutput(screen_id_, device_name_, &resolved)) {
      diag.error = "resolve_dxgi_output_failed";
      if (out_diag) *out_diag = diag;
      return false;
    }

    int color_space = -1;
    hdr_capture::DisplayColorMode mode = hdr_capture::DisplayColorMode::kHdr;
    if (ReadOutputColorInfo(resolved.output6.Get(), &mode, &color_space)) {
      diag.color_space = color_space;
    }
    const uint32_t sdr_white = (mode == hdr_capture::DisplayColorMode::kHdr)
                                   ? QuerySdrWhiteLevel(resolved.device_name)
                                   : 0u;
    diag.sdr_white_level = sdr_white;

    std::string device_error;
    if (!CreateDeviceAndOptionalShaders(resolved.adapter.Get(),
                                        resolved.adapter_luid, &device_error)) {
      diag.error = device_error;
      if (out_diag) *out_diag = diag;
      ReleaseAll();
      return false;
    }

    std::string session_error;
    bool borderless = false;
    if (!BindWgcSession(std::move(resolved), mode, sdr_white, &borderless,
                        &session_error)) {
      AppendError(&diag.error, device_error);
      AppendError(&diag.error, session_error);
      if (out_diag) *out_diag = diag;
      ReleaseAll();
      return false;
    }

    diag.capture_path =
        (active_pixel_format_ ==
         WGDX::DirectXPixelFormat::DirectXPixelFormat_R16G16B16A16Float)
            ? "wgc_fp16"
            : "wgc_bgra8";
    diag.borderless = borderless;
    AppendError(&diag.error, device_error);
    AppendError(&diag.error, session_error);
    if (out_diag) *out_diag = diag;
    return true;
  }

  bool HasSession() const {
    return session_ != nullptr && frame_pool_ != nullptr;
  }

  bool ReinitializeAfterLoss(bool force_device_recreate, bool log_errors) {
    ReleaseWgcSession();
    if (force_device_recreate ||
        (device_ && FAILED(device_->GetDeviceRemovedReason()))) {
      ReleaseDeviceAndShaders();
    }

    ResolvedDxgiOutput resolved;
    if (!ResolveDxgiOutput(screen_id_, device_name_, &resolved)) {
      return false;
    }

    if (!device_ || !SameLuid(adapter_luid_, resolved.adapter_luid)) {
      ReleaseDeviceAndShaders();
      std::string dev_err;
      if (!CreateDeviceAndOptionalShaders(
              resolved.adapter.Get(), resolved.adapter_luid, &dev_err)) {
        if (log_errors) {
          std::cerr << "[HdrScreenCapturer] Recovery device creation failed: "
                    << dev_err << "\n";
        }
        return false;
      }
    }

    hdr_capture::DisplayColorMode mode = hdr_capture::DisplayColorMode::kHdr;
    if (!ReadOutputColorInfo(resolved.output6.Get(), &mode, nullptr)) {
      mode = color_mode_;
    }
    uint32_t sdr_white = 0u;
    if (mode == hdr_capture::DisplayColorMode::kHdr) {
      sdr_white = QuerySdrWhiteLevel(resolved.device_name);
      if (sdr_white == 0u &&
          color_mode_ == hdr_capture::DisplayColorMode::kHdr) {
        sdr_white = sdr_white_level_;
      }
    }
    bool borderless = false;
    std::string session_err;
    if (!BindWgcSession(std::move(resolved), mode, sdr_white, &borderless,
                        &session_err)) {
      if (log_errors) {
        std::cerr << "[HdrScreenCapturer] Recovery WGC bind failed: "
                  << session_err << "\n";
      }
      return false;
    }
    return true;
  }

  // Returns true when `out_frame` is ready to deliver, false if capture needs
  // recovery (`*needs_recovery == true`) or no frame has arrived yet.
  bool CaptureNextFrame(
      bool first_frame,
      libwebrtc::scoped_refptr<libwebrtc::RTCVideoFrame>* out_frame,
      bool* needs_recovery,
      bool* device_lost) {
    *needs_recovery = false;
    *device_lost = false;

    if (!frame_pool_ || !session_ || !signals_) {
      *needs_recovery = true;
      return false;
    }

    if (signals_->item_closed.load(std::memory_order_acquire)) {
      *needs_recovery = true;
      return false;
    }

    if (!RefreshOutputState(device_lost)) {
      *needs_recovery = true;
      return false;
    }

    ComPtr<WGC::IDirect3D11CaptureFrame> latest_frame;
    if (!DrainLatestFrame(&latest_frame, device_lost)) {
      *needs_recovery = true;
      return false;
    }

    if (!latest_frame && first_frame && signals_->frame_event.IsValid()) {
      if (WaitWithStop(signals_->frame_event.get(), stop_event_,
                       kFirstFrameWaitMs)) {
        if (signals_->item_closed.load(std::memory_order_acquire)) {
          *needs_recovery = true;
          return false;
        }
        if (!DrainLatestFrame(&latest_frame, device_lost)) {
          *needs_recovery = true;
          return false;
        }
      }
    }

    if (!latest_frame) {
      if (last_frame_) {
        *out_frame = last_frame_;
        return true;
      }
      return false;
    }

    ABI::Windows::Graphics::SizeInt32 content_size = {0, 0};
    ComPtr<ID3D11Texture2D> desktop_tex;
    D3D11_TEXTURE2D_DESC src_desc = {};
    bool extracted = false;
    {
      ScopedWinRtClose close_frame(latest_frame.Get());
      HRESULT hr = latest_frame->get_ContentSize(&content_size);
      if (SUCCEEDED(hr)) {
        ComPtr<WGD3D::IDirect3DSurface> d3d_surface;
        hr = latest_frame->get_Surface(&d3d_surface);
        if (SUCCEEDED(hr) && d3d_surface) {
          ComPtr<Windows::Graphics::DirectX::Direct3D11::
                     IDirect3DDxgiInterfaceAccess>
              dxgi_access;
          hr = d3d_surface.As(&dxgi_access);
          if (SUCCEEDED(hr) && dxgi_access) {
            hr = dxgi_access->GetInterface(IID_PPV_ARGS(&desktop_tex));
            if (SUCCEEDED(hr) && desktop_tex) {
              desktop_tex->GetDesc(&src_desc);
              extracted = true;
            }
          }
        }
      }

      if (!extracted) {
        desktop_tex.Reset();
        *needs_recovery = true;
        return false;
      }

      // If the display grew or rotated beyond the current pool texture,
      // recreate the pool first rather than publishing a clipped frame.
      const bool needs_grow_recreate =
          content_size.Width > 0 && content_size.Height > 0 &&
          (content_size.Width > static_cast<int>(src_desc.Width) ||
           content_size.Height > static_cast<int>(src_desc.Height));
      if (needs_grow_recreate) {
        desktop_tex.Reset();
      } else if (!ConvertAndBuildI420Frame(desktop_tex.Get(), src_desc,
                                           content_size, device_lost)) {
        desktop_tex.Reset();
        *needs_recovery = true;
        return false;
      } else {
        desktop_tex.Reset();
      }
    }
    latest_frame.Reset();

    if (content_size.Width > 0 && content_size.Height > 0 &&
        (content_size.Width != pool_size_.Width ||
         content_size.Height != pool_size_.Height)) {
      const HRESULT recreate_hr = frame_pool_->Recreate(
          direct3d_device_.Get(), active_pixel_format_, kWgcBufferCount,
          content_size);
      if (FAILED(recreate_hr)) {
        CheckDeviceRemoved(recreate_hr, device_lost);
        *needs_recovery = true;
        return false;
      }
      pool_size_ = content_size;
    }

    if (last_frame_) {
      *out_frame = last_frame_;
      return true;
    }
    return false;
  }

 private:
  void CheckDeviceRemoved(HRESULT hr, bool* device_lost) const {
    if (hr == DXGI_ERROR_DEVICE_REMOVED || hr == DXGI_ERROR_DEVICE_RESET ||
        (device_ && FAILED(device_->GetDeviceRemovedReason()))) {
      *device_lost = true;
    }
  }

  bool CreateDeviceAndOptionalShaders(IDXGIAdapter1* adapter,
                                      const LUID& adapter_luid,
                                      std::string* out_error) {
    const D3D_FEATURE_LEVEL feature_levels[] = {
        D3D_FEATURE_LEVEL_11_0,
        D3D_FEATURE_LEVEL_10_1,
        D3D_FEATURE_LEVEL_10_0,
    };
    D3D_FEATURE_LEVEL created_level = D3D_FEATURE_LEVEL_11_0;
    bool used_default_adapter = false;
    HRESULT dev_hr = D3D11CreateDevice(
        adapter, D3D_DRIVER_TYPE_UNKNOWN, nullptr,
        D3D11_CREATE_DEVICE_BGRA_SUPPORT, feature_levels,
        static_cast<UINT>(ARRAYSIZE(feature_levels)), D3D11_SDK_VERSION,
        &device_, &created_level, &context_);
    if (FAILED(dev_hr) || !device_ || !context_) {
      device_.Reset();
      context_.Reset();
      used_default_adapter = true;
      dev_hr = D3D11CreateDevice(
          nullptr, D3D_DRIVER_TYPE_HARDWARE, nullptr,
          D3D11_CREATE_DEVICE_BGRA_SUPPORT, feature_levels,
          static_cast<UINT>(ARRAYSIZE(feature_levels)), D3D11_SDK_VERSION,
          &device_, &created_level, &context_);
      if (FAILED(dev_hr) || !device_ || !context_) {
        if (out_error) {
          *out_error = FormatStageError("D3D11CreateDevice",
                                        FAILED(dev_hr) ? dev_hr : E_FAIL);
        }
        return false;
      }
    }

    // CreateFreeThreaded accesses ID3D11Device from WGC's internal worker
    // thread concurrently with our capture thread; require multithread
    // protection rather than risking unsynchronized immediate-context races.
    HRESULT mt_hr = context_.As(&multithread_);
    if (FAILED(mt_hr) || !multithread_) {
      mt_hr = device_.As(&multithread_);
    }
    if (FAILED(mt_hr) || !multithread_) {
      ReleaseDeviceAndShaders();
      if (out_error) {
        *out_error =
            FormatStageError("QI_ID3D11Multithread", FAILED(mt_hr) ? mt_hr : E_FAIL);
      }
      return false;
    }
    multithread_->SetMultithreadProtected(TRUE);

    adapter_luid_ = used_default_adapter
                        ? QueryDeviceAdapterLuid(device_.Get(), adapter_luid)
                        : adapter_luid;
    has_shaders_ = false;

    std::string shader_err;
    const ShaderBytecode* vs_bytecode = nullptr;
    const ShaderBytecode* ps_bytecode = nullptr;
    if (!GetCompiledShaderBytecode(&vs_bytecode, &ps_bytecode, &shader_err)) {
      if (out_error) {
        *out_error = shader_err;
      }
      // Keep the D3D11 device alive so BindWgcSession can still degrade to
      // WGC BGRA8 ("Force SDR") without requiring shaders.
      return true;
    }

    HRESULT hr = device_->CreateVertexShader(vs_bytecode->data.get(),
                                             vs_bytecode->size, nullptr,
                                             &vertex_shader_);
    if (FAILED(hr) || !vertex_shader_) {
      ReleaseShadersOnly();
      if (out_error) {
        *out_error = FormatStageError("CreateVertexShader",
                                      FAILED(hr) ? hr : E_FAIL);
      }
      return true;
    }

    hr = device_->CreatePixelShader(ps_bytecode->data.get(), ps_bytecode->size,
                                    nullptr, &pixel_shader_);
    if (FAILED(hr) || !pixel_shader_) {
      ReleaseShadersOnly();
      if (out_error) {
        *out_error =
            FormatStageError("CreatePixelShader", FAILED(hr) ? hr : E_FAIL);
      }
      return true;
    }

    D3D11_BUFFER_DESC cb_desc = {};
    cb_desc.ByteWidth = sizeof(ShaderParams);
    cb_desc.Usage = D3D11_USAGE_DEFAULT;
    cb_desc.BindFlags = D3D11_BIND_CONSTANT_BUFFER;
    ShaderParams init_params;
    D3D11_SUBRESOURCE_DATA init_data = {};
    init_data.pSysMem = &init_params;
    hr = device_->CreateBuffer(&cb_desc, &init_data, &params_buffer_);
    if (FAILED(hr) || !params_buffer_) {
      ReleaseShadersOnly();
      if (out_error) {
        *out_error =
            FormatStageError("CreateBuffer", FAILED(hr) ? hr : E_FAIL);
      }
      return true;
    }

    has_shaders_ = true;
    return true;
  }

  bool BindWgcSession(ResolvedDxgiOutput resolved,
                      hdr_capture::DisplayColorMode mode,
                      uint32_t sdr_white,
                      bool* out_borderless,
                      std::string* out_error) {
    if (out_borderless) {
      *out_borderless = false;
    }

    if (!IsMonitorHandleValid(resolved.hmonitor)) {
      AppendError(out_error, "invalid_hmonitor");
      return false;
    }

    ComPtr<IDXGIDevice> dxgi_device;
    HRESULT hr = device_.As(&dxgi_device);
    if (FAILED(hr) || !dxgi_device) {
      AppendError(out_error, FormatStageError("QI_IDXGIDevice", hr));
      return false;
    }

    CreateDirect3D11DeviceFromDXGIDeviceFn create_winrt_d3d =
        LoadCreateDirect3D11Device();
    if (!create_winrt_d3d) {
      AppendError(out_error, "CreateDirect3D11DeviceFromDXGIDevice_missing");
      return false;
    }

    ComPtr<IInspectable> inspectable_device;
    hr = create_winrt_d3d(dxgi_device.Get(), &inspectable_device);
    if (FAILED(hr) || !inspectable_device) {
      AppendError(out_error,
                  FormatStageError("CreateDirect3D11DeviceFromDXGIDevice", hr));
      return false;
    }

    ComPtr<WGD3D::IDirect3DDevice> winrt_device;
    hr = inspectable_device.As(&winrt_device);
    if (FAILED(hr) || !winrt_device) {
      AppendError(out_error, FormatStageError("QI_IDirect3DDevice", hr));
      return false;
    }
    ScopedWinRtClose close_winrt_device(winrt_device.Get());

    ComPtr<IGraphicsCaptureItemInterop> item_interop;
    hr = GetWinRtActivationFactory(
        RuntimeClass_Windows_Graphics_Capture_GraphicsCaptureItem,
        item_interop.ReleaseAndGetAddressOf());
    if (FAILED(hr) || !item_interop) {
      AppendError(out_error,
                  FormatStageError("GetActivationFactory_ItemInterop", hr));
      return false;
    }

    ComPtr<WGC::IGraphicsCaptureItem> item;
    hr = item_interop->CreateForMonitor(resolved.hmonitor, IID_PPV_ARGS(&item));
    if (FAILED(hr) || !item) {
      AppendError(out_error, FormatStageError("CreateForMonitor", hr));
      return false;
    }

    ABI::Windows::Graphics::SizeInt32 item_size = {0, 0};
    hr = item->get_Size(&item_size);
    if (FAILED(hr) || item_size.Width <= 0 || item_size.Height <= 0) {
      AppendError(out_error,
                  FormatStageError("Item_get_Size", FAILED(hr) ? hr : E_FAIL));
      return false;
    }

    ComPtr<WGC::IDirect3D11CaptureFramePoolStatics> pool_statics;
    hr = GetWinRtActivationFactory(
        RuntimeClass_Windows_Graphics_Capture_Direct3D11CaptureFramePool,
        pool_statics.ReleaseAndGetAddressOf());
    if (FAILED(hr) || !pool_statics) {
      AppendError(out_error,
                  FormatStageError("GetActivationFactory_FramePool", hr));
      return false;
    }

    ComPtr<WGC::IDirect3D11CaptureFramePoolStatics2> pool_statics2;
    hr = pool_statics.As(&pool_statics2);
    if (FAILED(hr) || !pool_statics2) {
      AppendError(out_error, FormatStageError("QI_FramePoolStatics2", hr));
      return false;
    }

    ComPtr<WGC::IDirect3D11CaptureFramePool> frame_pool;
    WGDX::DirectXPixelFormat chosen_format =
        WGDX::DirectXPixelFormat::DirectXPixelFormat_B8G8R8A8UIntNormalized;

    if (has_shaders_) {
      hr = pool_statics2->CreateFreeThreaded(
          winrt_device.Get(),
          WGDX::DirectXPixelFormat::DirectXPixelFormat_R16G16B16A16Float,
          kWgcBufferCount, item_size, &frame_pool);
      if (SUCCEEDED(hr) && frame_pool) {
        chosen_format =
            WGDX::DirectXPixelFormat::DirectXPixelFormat_R16G16B16A16Float;
      } else {
        AppendError(out_error,
                    FormatStageError("CreateFreeThreaded_fp16",
                                     FAILED(hr) ? hr : E_FAIL));
        frame_pool.Reset();
      }
    }

    if (!frame_pool) {
      hr = pool_statics2->CreateFreeThreaded(
          winrt_device.Get(),
          WGDX::DirectXPixelFormat::DirectXPixelFormat_B8G8R8A8UIntNormalized,
          kWgcBufferCount, item_size, &frame_pool);
      if (FAILED(hr) || !frame_pool) {
        AppendError(out_error,
                    FormatStageError("CreateFreeThreaded_bgra8",
                                     FAILED(hr) ? hr : E_FAIL));
        return false;
      }
      chosen_format =
          WGDX::DirectXPixelFormat::DirectXPixelFormat_B8G8R8A8UIntNormalized;
    }
    ScopedWinRtClose close_frame_pool(frame_pool.Get());

    ComPtr<WGC::IGraphicsCaptureSession> session;
    hr = frame_pool->CreateCaptureSession(item.Get(), &session);
    if (FAILED(hr) || !session) {
      AppendError(out_error, FormatStageError("CreateCaptureSession", hr));
      return false;
    }
    ScopedWinRtClose close_session(session.Get());

    ComPtr<WGC::IGraphicsCaptureSession2> session2;
    if (SUCCEEDED(session.As(&session2)) && session2) {
      session2->put_IsCursorCaptureEnabled(
          static_cast<boolean>(show_cursor_ ? 1 : 0));
    }

    if (!borderless_requested_) {
      borderless_requested_ = true;
      RequestBorderlessCaptureAccess(stop_event_);
    }
    bool borderless = false;
    ComPtr<WGC::IGraphicsCaptureSession3> session3;
    if (SUCCEEDED(session.As(&session3)) && session3) {
      if (SUCCEEDED(session3->put_IsBorderRequired(static_cast<boolean>(0)))) {
        borderless = true;
      }
    }

    std::shared_ptr<WgcSharedSignals> signals(
        new (std::nothrow) WgcSharedSignals());
    if (!signals || !signals->frame_event.IsValid()) {
      AppendError(out_error, "CreateEvent_failed");
      return false;
    }

    ComPtr<ItemClosedHandlerInterface> closed_handler;
    closed_handler.Attach(new (std::nothrow) AgileItemClosedHandler(signals));
    EventRegistrationToken closed_token = {};
    hr = closed_handler ? item->add_Closed(closed_handler.Get(), &closed_token)
                        : E_OUTOFMEMORY;
    if (FAILED(hr)) {
      AppendError(out_error, FormatStageError("add_Closed", hr));
      return false;
    }

    ComPtr<FrameArrivedHandlerInterface> frame_handler;
    frame_handler.Attach(new (std::nothrow) AgileFrameArrivedHandler(signals));
    EventRegistrationToken frame_token = {};
    hr = frame_handler
             ? frame_pool->add_FrameArrived(frame_handler.Get(), &frame_token)
             : E_OUTOFMEMORY;
    if (FAILED(hr)) {
      item->remove_Closed(closed_token);
      AppendError(out_error, FormatStageError("add_FrameArrived", hr));
      return false;
    }

    hr = session->StartCapture();
    if (FAILED(hr)) {
      frame_pool->remove_FrameArrived(frame_token);
      item->remove_Closed(closed_token);
      AppendError(out_error, FormatStageError("StartCapture", hr));
      return false;
    }

    close_session.Dismiss();
    close_frame_pool.Dismiss();
    close_winrt_device.Dismiss();

    factory_ = std::move(resolved.factory);
    output6_ = std::move(resolved.output6);
    hmonitor_ = resolved.hmonitor;
    device_name_ = std::move(resolved.device_name);
    direct3d_device_ = std::move(winrt_device);
    item_ = std::move(item);
    frame_pool_ = std::move(frame_pool);
    session_ = std::move(session);
    signals_ = std::move(signals);
    item_closed_token_ = closed_token;
    has_item_closed_token_ = true;
    frame_arrived_token_ = frame_token;
    has_frame_arrived_token_ = true;
    pool_size_ = item_size;
    active_pixel_format_ = chosen_format;
    color_mode_ = mode;
    sdr_white_level_ = sdr_white;
    last_state_refresh_ = std::chrono::steady_clock::now();

    if (out_borderless) {
      *out_borderless = borderless;
    }
    return true;
  }

  // Refreshes DXGI output HDR status and DISPLAYCONFIG_SDR_WHITE_LEVEL once
  // per second. Returns false when display topology/GPU changed or Recreate
  // fails, triggering recovery.
  bool RefreshOutputState(bool* device_lost) {
    const auto now = std::chrono::steady_clock::now();
    if (now - last_state_refresh_ < kOutputStateRefreshInterval) {
      return true;
    }
    last_state_refresh_ = now;

    if (!factory_ || factory_->IsCurrent() == FALSE) {
      ResolvedDxgiOutput refreshed;
      if (ResolveDxgiOutput(screen_id_, device_name_, &refreshed)) {
        if ((hmonitor_ != nullptr && refreshed.hmonitor != hmonitor_) ||
            !SameLuid(refreshed.adapter_luid, adapter_luid_)) {
          *device_lost = !SameLuid(refreshed.adapter_luid, adapter_luid_);
          return false;
        }
        factory_ = std::move(refreshed.factory);
        output6_ = std::move(refreshed.output6);
        device_name_ = std::move(refreshed.device_name);
      } else {
        factory_.Reset();
        output6_.Reset();
      }
    }

    hdr_capture::DisplayColorMode new_mode = color_mode_;
    ReadOutputColorInfo(output6_.Get(), &new_mode, nullptr);
    uint32_t new_white = 0u;
    if (new_mode == hdr_capture::DisplayColorMode::kHdr) {
      new_white = QuerySdrWhiteLevel(device_name_);
      if (new_white == 0u &&
          color_mode_ == hdr_capture::DisplayColorMode::kHdr) {
        new_white = sdr_white_level_;
      }
    }

    if (new_mode == color_mode_ && new_white == sdr_white_level_) {
      return true;
    }

    color_mode_ = new_mode;
    sdr_white_level_ = new_white;

    // Force WGC to deliver a fresh frame so brightness slider drags or
    // HDR <-> SDR switches take effect even on a static desktop.
    if (frame_pool_ && direct3d_device_ && pool_size_.Width > 0 &&
        pool_size_.Height > 0) {
      const HRESULT hr = frame_pool_->Recreate(
          direct3d_device_.Get(), active_pixel_format_, kWgcBufferCount,
          pool_size_);
      if (FAILED(hr)) {
        CheckDeviceRemoved(hr, device_lost);
        return false;
      }
    }
    return true;
  }

  bool DrainLatestFrame(ComPtr<WGC::IDirect3D11CaptureFrame>* out_frame,
                        bool* device_lost) {
    ComPtr<WGC::IDirect3D11CaptureFrame> latest;
    for (int i = 0; i < kMaxDrainFramesPerTick; ++i) {
      ComPtr<WGC::IDirect3D11CaptureFrame> next;
      const HRESULT hr = frame_pool_->TryGetNextFrame(&next);
      if (FAILED(hr)) {
        CloseWinRtObject(latest.Get());
        latest.Reset();
        CheckDeviceRemoved(hr, device_lost);
        return false;
      }
      if (!next) {
        break;
      }
      // Explicitly close the superseded frame immediately so its pool slot is
      // returned to WGC right away.
      if (latest) {
        CloseWinRtObject(latest.Get());
        latest.Reset();
      }
      latest = std::move(next);
    }
    *out_frame = std::move(latest);
    return true;
  }

  bool EnsureTargets(int width, int height, bool need_render_target) {
    if (width <= 0 || height <= 0 || width > kMaxCaptureDimension ||
        height > kMaxCaptureDimension) {
      return false;
    }
    const bool rt_ready = need_render_target
                              ? (render_target_ != nullptr && rtv_ != nullptr)
                              : (render_target_ == nullptr && rtv_ == nullptr);
    if (staging_ && rt_ready && out_width_ == width && out_height_ == height) {
      return true;
    }

    ReleaseTargets();

    D3D11_TEXTURE2D_DESC base_desc = {};
    base_desc.Width = static_cast<UINT>(width);
    base_desc.Height = static_cast<UINT>(height);
    base_desc.MipLevels = 1;
    base_desc.ArraySize = 1;
    base_desc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
    base_desc.SampleDesc.Count = 1;

    if (need_render_target) {
      D3D11_TEXTURE2D_DESC rt_desc = base_desc;
      rt_desc.Usage = D3D11_USAGE_DEFAULT;
      rt_desc.BindFlags = D3D11_BIND_RENDER_TARGET;
      HRESULT hr = device_->CreateTexture2D(&rt_desc, nullptr, &render_target_);
      if (FAILED(hr) || !render_target_) {
        ReleaseTargets();
        return false;
      }
      hr = device_->CreateRenderTargetView(render_target_.Get(), nullptr,
                                           &rtv_);
      if (FAILED(hr) || !rtv_) {
        ReleaseTargets();
        return false;
      }
    }

    D3D11_TEXTURE2D_DESC stage_desc = base_desc;
    stage_desc.Usage = D3D11_USAGE_STAGING;
    stage_desc.BindFlags = 0;
    stage_desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
    const HRESULT hr = device_->CreateTexture2D(&stage_desc, nullptr, &staging_);
    if (FAILED(hr) || !staging_) {
      ReleaseTargets();
      return false;
    }

    const size_t y_bytes =
        static_cast<size_t>(width) * static_cast<size_t>(height);
    const size_t uv_w = static_cast<size_t>((width + 1) / 2);
    const size_t uv_h = static_cast<size_t>((height + 1) / 2);
    const size_t uv_bytes = uv_w * uv_h;
    if (!y_plane_.EnsureSize(y_bytes) || !u_plane_.EnsureSize(uv_bytes) ||
        !v_plane_.EnsureSize(uv_bytes)) {
      ReleaseTargets();
      return false;
    }

    out_width_ = width;
    out_height_ = height;
    return true;
  }

  bool EnsureSrvCopyTexture(const D3D11_TEXTURE2D_DESC& src_desc) {
    if (srv_copy_) {
      D3D11_TEXTURE2D_DESC existing = {};
      srv_copy_->GetDesc(&existing);
      if (existing.Width == src_desc.Width &&
          existing.Height == src_desc.Height &&
          existing.Format == src_desc.Format) {
        return true;
      }
      srv_copy_.Reset();
    }

    D3D11_TEXTURE2D_DESC copy_desc = {};
    copy_desc.Width = src_desc.Width;
    copy_desc.Height = src_desc.Height;
    copy_desc.MipLevels = 1;
    copy_desc.ArraySize = 1;
    copy_desc.Format = src_desc.Format;
    copy_desc.SampleDesc.Count = 1;
    copy_desc.Usage = D3D11_USAGE_DEFAULT;
    copy_desc.BindFlags = D3D11_BIND_SHADER_RESOURCE;
    return SUCCEEDED(device_->CreateTexture2D(&copy_desc, nullptr, &srv_copy_));
  }

  bool ConvertAndBuildI420Frame(ID3D11Texture2D* desktop_tex,
                                const D3D11_TEXTURE2D_DESC& src_desc,
                                ABI::Windows::Graphics::SizeInt32 content_size,
                                bool* device_lost) {
    const bool is_fp16 = (src_desc.Format == DXGI_FORMAT_R16G16B16A16_FLOAT);
    const bool is_bgra = (src_desc.Format == DXGI_FORMAT_B8G8R8A8_UNORM);
    if (!is_fp16 && !is_bgra) {
      return false;
    }
    if (is_fp16 && !has_shaders_) {
      return false;
    }

    int eff_w = 0;
    int eff_h = 0;
    if (!hdr_capture::ClampWgcFrameDimensions(
            content_size.Width, content_size.Height,
            static_cast<int>(src_desc.Width), static_cast<int>(src_desc.Height),
            &eff_w, &eff_h)) {
      return false;
    }

    if (!EnsureTargets(eff_w, eff_h, /*need_render_target=*/is_fp16)) {
      CheckDeviceRemoved(S_OK, device_lost);
      return false;
    }

    bool converted = false;
    {
      ScopedD3dMultithreadLock mt_lock(multithread_.Get());

      if (is_fp16) {
        ID3D11Texture2D* shader_input_tex = desktop_tex;
        if ((src_desc.BindFlags & D3D11_BIND_SHADER_RESOURCE) == 0) {
          if (!EnsureSrvCopyTexture(src_desc)) {
            CheckDeviceRemoved(S_OK, device_lost);
            return false;
          }
          context_->CopyResource(srv_copy_.Get(), desktop_tex);
          shader_input_tex = srv_copy_.Get();
        } else {
          srv_copy_.Reset();
        }

        ComPtr<ID3D11ShaderResourceView> srv;
        const HRESULT srv_hr =
            device_->CreateShaderResourceView(shader_input_tex, nullptr, &srv);
        if (FAILED(srv_hr) || !srv) {
          CheckDeviceRemoved(srv_hr, device_lost);
          return false;
        }

        ShaderParams params;
        params.inv_sdr_white =
            hdr_capture::ComputeInvSdrWhiteScale(color_mode_, sdr_white_level_);
        context_->UpdateSubresource(params_buffer_.Get(), 0, nullptr, &params,
                                    0, 0);

        D3D11_VIEWPORT viewport = {};
        viewport.TopLeftX = 0.0f;
        viewport.TopLeftY = 0.0f;
        viewport.Width = static_cast<float>(out_width_);
        viewport.Height = static_cast<float>(out_height_);
        viewport.MinDepth = 0.0f;
        viewport.MaxDepth = 1.0f;

        ID3D11RenderTargetView* rtv_ptr = rtv_.Get();
        ID3D11ShaderResourceView* srv_ptr = srv.Get();
        ID3D11Buffer* cb_ptr = params_buffer_.Get();
        const float blend_factor[4] = {0.0f, 0.0f, 0.0f, 0.0f};

        context_->OMSetRenderTargets(1, &rtv_ptr, nullptr);
        context_->OMSetBlendState(nullptr, blend_factor, 0xFFFFFFFFu);
        context_->OMSetDepthStencilState(nullptr, 0);
        context_->RSSetState(nullptr);
        context_->RSSetViewports(1, &viewport);
        context_->IASetInputLayout(nullptr);
        context_->IASetPrimitiveTopology(D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
        context_->VSSetShader(vertex_shader_.Get(), nullptr, 0);
        context_->PSSetShader(pixel_shader_.Get(), nullptr, 0);
        context_->PSSetConstantBuffers(0, 1, &cb_ptr);
        context_->PSSetShaderResources(0, 1, &srv_ptr);
        context_->Draw(3, 0);

        // Unbind SRV/RTV immediately so WGC's frame surface does not stay bound.
        ID3D11ShaderResourceView* null_srv = nullptr;
        ID3D11RenderTargetView* null_rtv = nullptr;
        context_->PSSetShaderResources(0, 1, &null_srv);
        context_->OMSetRenderTargets(1, &null_rtv, nullptr);
        srv.Reset();

        context_->CopyResource(staging_.Get(), render_target_.Get());
      } else {
        D3D11_BOX copy_box = {};
        copy_box.left = 0;
        copy_box.top = 0;
        copy_box.front = 0;
        copy_box.right = static_cast<UINT>(out_width_);
        copy_box.bottom = static_cast<UINT>(out_height_);
        copy_box.back = 1;
        context_->CopySubresourceRegion(staging_.Get(), 0, 0, 0, 0, desktop_tex,
                                        0, &copy_box);
      }

      D3D11_MAPPED_SUBRESOURCE mapped = {};
      const HRESULT map_hr =
          context_->Map(staging_.Get(), 0, D3D11_MAP_READ, 0, &mapped);
      if (FAILED(map_hr)) {
        CheckDeviceRemoved(map_hr, device_lost);
        return false;
      }

      const uint64_t min_row_bytes = static_cast<uint64_t>(out_width_) * 4u;
      const bool valid_pitch =
          mapped.pData != nullptr &&
          static_cast<uint64_t>(mapped.RowPitch) >= min_row_bytes &&
          mapped.RowPitch <=
              static_cast<UINT>((std::numeric_limits<int>::max)());
      if (valid_pitch) {
        const int uv_stride = (out_width_ + 1) / 2;
        const hdr_capture::ConstBgraFrameView bgra_view{
            static_cast<const uint8_t*>(mapped.pData),
            static_cast<int>(mapped.RowPitch), out_width_, out_height_};
        const hdr_capture::I420PlaneViews i420_planes{
            y_plane_.data(), out_width_, u_plane_.data(), uv_stride,
            v_plane_.data(), uv_stride};
        hdr_capture::BgraToI420(bgra_view, i420_planes);
        converted = true;
      }
      context_->Unmap(staging_.Get(), 0);
    }

    if (!converted) {
      return false;
    }

    // Drop the previous cached frame before allocating the new one so peak CPU
    // RAM does not double-count two 4K I420 buffers simultaneously.
    const int uv_stride = (out_width_ + 1) / 2;
    last_frame_ = nullptr;
    last_frame_ = libwebrtc::RTCVideoFrame::Create(
        out_width_, out_height_, y_plane_.data(), out_width_, u_plane_.data(),
        uv_stride, v_plane_.data(), uv_stride);
    return last_frame_.get() != nullptr;
  }

  void ReleaseTargets() {
    render_target_.Reset();
    rtv_.Reset();
    staging_.Reset();
    out_width_ = 0;
    out_height_ = 0;
    y_plane_.Reset();
    u_plane_.Reset();
    v_plane_.Reset();
    last_frame_ = nullptr;
  }

  void ReleaseShadersOnly() {
    params_buffer_.Reset();
    pixel_shader_.Reset();
    vertex_shader_.Reset();
    has_shaders_ = false;
  }

  void ReleaseWgcSession() {
    if (frame_pool_ && has_frame_arrived_token_) {
      frame_pool_->remove_FrameArrived(frame_arrived_token_);
      has_frame_arrived_token_ = false;
    }
    if (item_ && has_item_closed_token_) {
      item_->remove_Closed(item_closed_token_);
      has_item_closed_token_ = false;
    }
    if (session_) {
      CloseWinRtObject(session_.Get());
      session_.Reset();
    }
    if (frame_pool_) {
      CloseWinRtObject(frame_pool_.Get());
      frame_pool_.Reset();
    }
    item_.Reset();
    if (direct3d_device_) {
      CloseWinRtObject(direct3d_device_.Get());
      direct3d_device_.Reset();
    }
    signals_.reset();
    srv_copy_.Reset();
    ReleaseTargets();
    hmonitor_ = nullptr;
    pool_size_ = {0, 0};
  }

  void ReleaseDeviceAndShaders() {
    if (context_) {
      context_->ClearState();
    }
    ReleaseTargets();
    srv_copy_.Reset();
    ReleaseShadersOnly();
    multithread_.Reset();
    context_.Reset();
    device_.Reset();
    adapter_luid_ = {};
  }

  void ReleaseAll() {
    ReleaseWgcSession();
    ReleaseDeviceAndShaders();
    output6_.Reset();
    factory_.Reset();
    last_frame_ = nullptr;
  }

  const int64_t screen_id_;
  const bool show_cursor_;
  const HANDLE stop_event_;

  ComPtr<IDXGIFactory1> factory_;
  ComPtr<IDXGIOutput6> output6_;
  HMONITOR hmonitor_ = nullptr;
  std::wstring device_name_;
  LUID adapter_luid_ = {};

  ComPtr<ID3D11Device> device_;
  ComPtr<ID3D11DeviceContext> context_;
  ComPtr<ID3D11Multithread> multithread_;
  ComPtr<ID3D11VertexShader> vertex_shader_;
  ComPtr<ID3D11PixelShader> pixel_shader_;
  ComPtr<ID3D11Buffer> params_buffer_;
  bool has_shaders_ = false;
  ComPtr<ID3D11Texture2D> render_target_;
  ComPtr<ID3D11RenderTargetView> rtv_;
  ComPtr<ID3D11Texture2D> staging_;
  ComPtr<ID3D11Texture2D> srv_copy_;

  ComPtr<WGD3D::IDirect3DDevice> direct3d_device_;
  ComPtr<WGC::IGraphicsCaptureItem> item_;
  ComPtr<WGC::IDirect3D11CaptureFramePool> frame_pool_;
  ComPtr<WGC::IGraphicsCaptureSession> session_;
  std::shared_ptr<WgcSharedSignals> signals_;
  EventRegistrationToken item_closed_token_ = {};
  bool has_item_closed_token_ = false;
  EventRegistrationToken frame_arrived_token_ = {};
  bool has_frame_arrived_token_ = false;
  ABI::Windows::Graphics::SizeInt32 pool_size_ = {0, 0};
  WGDX::DirectXPixelFormat active_pixel_format_ =
      WGDX::DirectXPixelFormat::DirectXPixelFormat_B8G8R8A8UIntNormalized;
  bool borderless_requested_ = false;

  hdr_capture::DisplayColorMode color_mode_ =
      hdr_capture::DisplayColorMode::kHdr;
  uint32_t sdr_white_level_ = 0;
  std::chrono::steady_clock::time_point last_state_refresh_;

  int out_width_ = 0;
  int out_height_ = 0;
  NothrowByteBuffer y_plane_;
  NothrowByteBuffer u_plane_;
  NothrowByteBuffer v_plane_;
  libwebrtc::scoped_refptr<libwebrtc::RTCVideoFrame> last_frame_;
};

}  // namespace

HdrScreenProbeResult WindowsHdrScreenCapturer::ProbeScreenSource(
    const std::string& source_id) {
  HdrScreenProbeResult result;
  int64_t screen_id = -1;
  if (!hdr_capture::ParseScreenSourceId(source_id, &screen_id)) {
    result.reason = "invalid_source_id";
    return result;
  }
  ResolvedDxgiOutput resolved;
  if (!ResolveDxgiOutput(screen_id, std::wstring(), &resolved)) {
    result.reason = "resolve_output_failed";
    return result;
  }
  hdr_capture::DisplayColorMode mode = hdr_capture::DisplayColorMode::kSdr;
  int color_space = -1;
  if (!ReadOutputColorInfo(resolved.output6.Get(), &mode, &color_space)) {
    result.reason = "output6_unavailable";
    return result;
  }
  result.probe_succeeded = true;
  result.color_mode = mode;
  result.color_space = color_space;
  result.reason = ColorModeLabel(mode);
  if (result.is_hdr()) {
    result.sdr_white_level = QuerySdrWhiteLevel(resolved.device_name);
  }
  return result;
}

libwebrtc::scoped_refptr<WindowsHdrScreenCapturer>
WindowsHdrScreenCapturer::Create(const std::string& source_id,
                                 double fps,
                                 bool show_cursor,
                                 HdrCaptureInitDiagnostics* out_diag) {
  int64_t screen_id = -1;
  if (!hdr_capture::ParseScreenSourceId(source_id, &screen_id)) {
    if (out_diag) {
      out_diag->capture_path = "fallback";
      out_diag->error = "invalid_source_id";
    }
    return nullptr;
  }
  auto* raw = new (std::nothrow)
      libwebrtc::RefCountedObject<WindowsHdrScreenCapturer>(
          screen_id, hdr_capture::ClampCaptureFps(fps), show_cursor);
  if (!raw) {
    if (out_diag) {
      out_diag->capture_path = "fallback";
      out_diag->error = "out_of_memory";
    }
    return nullptr;
  }
  libwebrtc::scoped_refptr<WindowsHdrScreenCapturer> capturer(raw);
  if (!capturer->Initialize(out_diag)) {
    return nullptr;
  }
  return capturer;
}

WindowsHdrScreenCapturer::WindowsHdrScreenCapturer(int64_t screen_id,
                                                   double fps,
                                                   bool show_cursor)
    : screen_id_(screen_id),
      fps_(hdr_capture::ClampCaptureFps(fps)),
      show_cursor_(show_cursor),
      stop_event_handle_(CreateEventW(nullptr, TRUE, FALSE, nullptr)) {}

WindowsHdrScreenCapturer::~WindowsHdrScreenCapturer() {
  StopCapture();
  if (stop_event_handle_) {
    CloseHandle(static_cast<HANDLE>(stop_event_handle_));
    stop_event_handle_ = nullptr;
  }
}

void WindowsHdrScreenCapturer::SetVideoSource(
    libwebrtc::scoped_refptr<libwebrtc::RTCVideoSource> video_source) {
  std::lock_guard<std::mutex> lock(state_mutex_);
  video_source_ = std::move(video_source);
}

void WindowsHdrScreenCapturer::SetOnStopCallback(
    std::function<void()> on_stop) {
  std::lock_guard<std::mutex> lock(state_mutex_);
  on_stop_ = std::move(on_stop);
}

bool WindowsHdrScreenCapturer::Initialize(HdrCaptureInitDiagnostics* out_diag) {
  capture_thread_ = std::thread(&WindowsHdrScreenCapturer::ThreadMain, this);
  {
    std::lock_guard<std::mutex> lock(state_mutex_);
    capture_thread_id_ = capture_thread_.get_id();
  }

  std::unique_lock<std::mutex> lock(state_mutex_);
  state_cv_.wait(lock, [this] { return init_done_; });
  const bool ok = init_succeeded_;
  if (out_diag) {
    *out_diag = init_diag_;
  }
  lock.unlock();

  if (!ok && capture_thread_.joinable()) {
    capture_thread_.join();
  }
  return ok;
}

bool WindowsHdrScreenCapturer::StartCapture() {
  {
    std::lock_guard<std::mutex> lock(state_mutex_);
    if (!init_succeeded_ || stop_requested_ || !video_source_.get()) {
      return false;
    }
    if (start_requested_) {
      return true;
    }
    start_requested_ = true;
    capture_started_.store(true, std::memory_order_release);
  }
  state_cv_.notify_all();
  return true;
}

bool WindowsHdrScreenCapturer::CaptureStarted() {
  return capture_started_.load(std::memory_order_acquire);
}

void WindowsHdrScreenCapturer::StopCapture() {
  std::function<void()> stop_callback;
  std::thread thread_to_join;
  bool wait_for_exit = false;
  const std::thread::id self_id = std::this_thread::get_id();
  {
    std::lock_guard<std::mutex> lock(state_mutex_);
    stop_requested_ = true;
    capture_started_.store(false, std::memory_order_release);
    stop_callback = std::move(on_stop_);
    if (capture_thread_.joinable() && capture_thread_.get_id() != self_id) {
      thread_to_join = std::move(capture_thread_);
    } else if (init_done_ && init_succeeded_ && !thread_exited_ &&
               capture_thread_id_ != self_id) {
      wait_for_exit = true;
    }
  }
  if (stop_event_handle_) {
    SetEvent(static_cast<HANDLE>(stop_event_handle_));
  }
  state_cv_.notify_all();

  if (thread_to_join.joinable()) {
    thread_to_join.join();
  } else if (wait_for_exit) {
    std::unique_lock<std::mutex> lock(state_mutex_);
    state_cv_.wait(lock, [this] { return thread_exited_; });
  }

  libwebrtc::scoped_refptr<libwebrtc::RTCVideoSource> dropped_source;
  {
    std::lock_guard<std::mutex> lock(state_mutex_);
    dropped_source = std::move(video_source_);
  }
  dropped_source = nullptr;

  if (stop_callback) {
    stop_callback();
  }
}

void WindowsHdrScreenCapturer::ThreadMain() {
  const HRESULT ro_hr = RoInitialize(RO_INIT_MULTITHREADED);
  const bool ro_initialized = SUCCEEDED(ro_hr);

  {
    WgcHdrCaptureContext ctx(screen_id_, show_cursor_,
                             static_cast<HANDLE>(stop_event_handle_));
    HdrCaptureInitDiagnostics diag;
    const bool ok = ctx.Initialize(&diag);

    {
      std::lock_guard<std::mutex> lock(state_mutex_);
      init_diag_ = std::move(diag);
      init_succeeded_ = ok;
      init_done_ = true;
    }
    state_cv_.notify_all();

    if (ok) {
      libwebrtc::scoped_refptr<libwebrtc::RTCVideoSource> video_source;
      {
        std::unique_lock<std::mutex> lock(state_mutex_);
        state_cv_.wait(lock,
                       [this] { return start_requested_ || stop_requested_; });
        if (!stop_requested_) {
          video_source = video_source_;
        }
      }

      const auto frame_interval = std::chrono::microseconds(
          static_cast<int64_t>(std::llround(1000000.0 / fps_)));
      auto next_tick = std::chrono::steady_clock::now();
      bool first_frame = true;
      bool in_recovery = false;

      const auto attempt_recovery = [&](bool force_device_recreate) -> bool {
        if (ctx.ReinitializeAfterLoss(force_device_recreate,
                                      /*log_errors=*/!in_recovery)) {
          if (in_recovery) {
            std::cerr << "[HdrScreenCapturer] WGC capture recovered.\n";
            in_recovery = false;
          }
          first_frame = true;
          return true;
        }
        in_recovery = true;
        next_tick = std::chrono::steady_clock::now() + kRecoveryRetryDelay;
        return false;
      };

      while (true) {
        {
          std::unique_lock<std::mutex> lock(state_mutex_);
          if (stop_requested_) {
            break;
          }
          const auto now = std::chrono::steady_clock::now();
          if (next_tick > now) {
            state_cv_.wait_until(lock, next_tick,
                                 [this] { return stop_requested_; });
            if (stop_requested_) {
              break;
            }
          }
        }

        if (!ctx.HasSession()) {
          if (!attempt_recovery(/*force_device_recreate=*/false)) {
            continue;
          }
        }

        libwebrtc::scoped_refptr<libwebrtc::RTCVideoFrame> frame;
        bool needs_recovery = false;
        bool device_lost = false;
        if (ctx.CaptureNextFrame(first_frame, &frame, &needs_recovery,
                                 &device_lost)) {
          first_frame = false;
          if (video_source && frame) {
            video_source->OnCapturedFrame(frame);
          }
        } else if (needs_recovery) {
          if (!attempt_recovery(device_lost)) {
            continue;
          }
        }

        const auto after = std::chrono::steady_clock::now();
        next_tick += frame_interval;
        if (next_tick < after) {
          next_tick = after;
        }
      }
    }
  }

  if (ro_initialized) {
    RoUninitialize();
  }

  {
    std::lock_guard<std::mutex> lock(state_mutex_);
    thread_exited_ = true;
  }
  state_cv_.notify_all();
}

}  // namespace flutter_webrtc_plugin

#endif  // _WIN32

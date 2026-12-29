#ifdef _WIN32

#include "hdr_screen_capturer.h"

#include <d3d11.h>
#include <d3dcommon.h>
#include <dxgi1_5.h>
#include <dxgi1_6.h>
#include <objbase.h>
#include <wrl/client.h>

#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <iostream>
#include <string>
#include <utility>
#include <vector>

namespace flutter_webrtc_plugin {

namespace {

using Microsoft::WRL::ComPtr;

// Local binary-compatible definition of DISPLAYCONFIG_SDR_WHITE_LEVEL so this
// file builds cleanly regardless of Windows SDK minor revision.
struct SdrWhiteLevelPacket {
  DISPLAYCONFIG_DEVICE_INFO_HEADER header;
  ULONG sdr_white_level;
};

constexpr DISPLAYCONFIG_DEVICE_INFO_TYPE kDisplayConfigGetSdrWhiteLevel =
    static_cast<DISPLAYCONFIG_DEVICE_INFO_TYPE>(11);

constexpr auto kOutputStateRefreshInterval = std::chrono::seconds(1);
constexpr auto kRecoveryRetryDelay = std::chrono::milliseconds(150);
// Cap driver-reported pointer shape buffers so malformed metadata cannot trigger
// an unrecoverable OOM abort under _HAS_EXCEPTIONS=0.
constexpr UINT kMaxPointerShapeBytes = 16u * 1024u * 1024u;

// Fullscreen triangle vertex shader (no vertex buffer required).
const char kVertexShaderSource[] =
    "float4 main(uint id : SV_VertexID) : SV_Position {\n"
    "  float2 uv = float2((id << 1) & 2, id & 2);\n"
    "  return float4(uv * float2(2.0, -2.0) + float2(-1.0, 1.0), 0.0, 1.0);\n"
    "}\n";

// Normalizes linear scRGB FP16 desktop frames by inv_sdr_white and encodes
// sRGB while rotating panel-native coordinates into upright desktop space.
// Passes through BGRA8 SDR frames with rotation only when HDR is turned off
// mid-session.
const char kPixelShaderSource[] =
    "Texture2D<float4> src : register(t0);\n"
    "cbuffer Params : register(b0) {\n"
    "  float inv_sdr_white;\n"
    "  int is_linear_fp16;\n"
    "  int rotation;\n"
    "  int src_width;\n"
    "  int src_height;\n"
    "  int pad0;\n"
    "  int pad1;\n"
    "  int pad2;\n"
    "};\n"
    "float4 main(float4 pos : SV_Position) : SV_Target {\n"
    "  int2 dst = int2(pos.xy);\n"
    "  int2 coord = dst;\n"
    "  if (rotation == 1) {\n"
    "    coord = int2(dst.y, src_height - 1 - dst.x);\n"
    "  } else if (rotation == 2) {\n"
    "    coord = int2(src_width - 1 - dst.x, src_height - 1 - dst.y);\n"
    "  } else if (rotation == 3) {\n"
    "    coord = int2(src_width - 1 - dst.y, dst.x);\n"
    "  }\n"
    "  float3 rgb = src.Load(int3(coord, 0)).rgb;\n"
    "  if (is_linear_fp16 != 0) {\n"
    "    float3 lin = saturate(rgb * inv_sdr_white);\n"
    "    float3 lo = lin * 12.92;\n"
    "    float3 hi = 1.055 * pow(max(lin, 0.0031308), 1.0 / 2.4) - 0.055;\n"
    "    rgb = lerp(hi, lo, step(lin, 0.0031308));\n"
    "  }\n"
    "  return float4(rgb, 1.0);\n"
    "}\n";

struct ShaderParams {
  float inv_sdr_white = 1.0f;
  int32_t is_linear_fp16 = 0;
  int32_t rotation = 0;
  int32_t src_width = 0;
  int32_t src_height = 0;
  int32_t pad0 = 0;
  int32_t pad1 = 0;
  int32_t pad2 = 0;
};
static_assert(sizeof(ShaderParams) == 32,
              "D3D11 constant buffer must be 16-byte aligned");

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

// Loaded once from System32 so SDR installs never take an import-time
// dependency on d3dcompiler_47.dll and DLL search order stays restricted.
D3DCompileFn LoadD3DCompile() {
  static D3DCompileFn fn = []() -> D3DCompileFn {
    HMODULE mod = LoadLibraryExW(L"d3dcompiler_47.dll", nullptr,
                                 LOAD_LIBRARY_SEARCH_SYSTEM32);
    if (!mod) {
      std::cerr << "[HdrScreenCapturer] Failed to load d3dcompiler_47.dll: "
                << GetLastError() << "\n";
      return nullptr;
    }
    auto proc =
        reinterpret_cast<D3DCompileFn>(GetProcAddress(mod, "D3DCompile"));
    if (!proc) {
      std::cerr << "[HdrScreenCapturer] D3DCompile export not found.\n";
      FreeLibrary(mod);
      return nullptr;
    }
    return proc;
  }();
  return fn;
}

bool CompileHlslShader(const char* source,
                       size_t source_len,
                       const char* target,
                       ComPtr<ID3DBlob>* out_code) {
  D3DCompileFn compile = LoadD3DCompile();
  if (!compile) {
    return false;
  }
  ComPtr<ID3DBlob> code;
  ComPtr<ID3DBlob> errors;
  const HRESULT hr =
      compile(source, source_len, nullptr, nullptr, nullptr, "main", target, 0,
              0, &code, &errors);
  if (FAILED(hr) || !code) {
    std::string err_msg;
    if (errors && errors->GetBufferPointer() && errors->GetBufferSize() > 0) {
      err_msg.assign(static_cast<const char*>(errors->GetBufferPointer()),
                     errors->GetBufferSize());
    }
    std::cerr << "[HdrScreenCapturer] D3DCompile(" << target << ") failed: 0x"
              << std::hex << hr << std::dec << " " << err_msg << "\n";
    return false;
  }
  *out_code = std::move(code);
  return true;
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

hdr_capture::DisplayRotation ToDisplayRotation(DXGI_MODE_ROTATION rotation) {
  switch (rotation) {
    case DXGI_MODE_ROTATION_ROTATE90:
      return hdr_capture::DisplayRotation::kRotate90;
    case DXGI_MODE_ROTATION_ROTATE180:
      return hdr_capture::DisplayRotation::kRotate180;
    case DXGI_MODE_ROTATION_ROTATE270:
      return hdr_capture::DisplayRotation::kRotate270;
    case DXGI_MODE_ROTATION_IDENTITY:
    case DXGI_MODE_ROTATION_UNSPECIFIED:
    default:
      return hdr_capture::DisplayRotation::kRotate0;
  }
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
      out->device_name = std::move(c.device_name);
      out->adapter_luid = c.adapter_luid;
      return true;
    }
  }
  return false;
}

bool ReadOutputColorMode(IDXGIOutput6* output6,
                         hdr_capture::DisplayColorMode* out_mode) {
  if (!output6) {
    return false;
  }
  DXGI_OUTPUT_DESC1 desc1 = {};
  if (FAILED(output6->GetDesc1(&desc1))) {
    return false;
  }
  *out_mode =
      hdr_capture::ClassifyDxgiColorSpace(static_cast<int>(desc1.ColorSpace));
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
        white.sdr_white_level >= hdr_capture::kMinValidSdrWhiteLevel) {
      return static_cast<uint32_t>(white.sdr_white_level);
    }
  }
  return 0;
}

bool SameLuid(const LUID& a, const LUID& b) {
  return a.LowPart == b.LowPart && a.HighPart == b.HighPart;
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

// Releases the acquired IDXGIResource before calling ReleaseFrame() to satisfy
// DXGI's requirement that desktop surfaces not remain referenced across
// ReleaseFrame().
class FrameReleaseGuard {
 public:
  FrameReleaseGuard(IDXGIOutputDuplication* dupl,
                    ComPtr<IDXGIResource>* desktop_resource)
      : dupl_(dupl), desktop_resource_(desktop_resource) {}
  ~FrameReleaseGuard() {
    if (desktop_resource_) {
      desktop_resource_->Reset();
    }
    if (dupl_) {
      dupl_->ReleaseFrame();
    }
  }

  FrameReleaseGuard(const FrameReleaseGuard&) = delete;
  FrameReleaseGuard& operator=(const FrameReleaseGuard&) = delete;

 private:
  IDXGIOutputDuplication* dupl_;
  ComPtr<IDXGIResource>* desktop_resource_;
};

void ResizeAndTrimBuffer(std::vector<uint8_t>* buf, size_t new_size) {
  if (new_size == 0) {
    std::vector<uint8_t>().swap(*buf);
    return;
  }
  if (new_size < buf->capacity() / 2u) {
    std::vector<uint8_t>(new_size).swap(*buf);
    return;
  }
  buf->resize(new_size);
}

// Owns all D3D11/DXGI COM state exclusively on the capturer's MTA thread so
// ID3D11DeviceContext is never touched across threads or COM apartments.
class D3dHdrCaptureContext {
 public:
  D3dHdrCaptureContext(int64_t screen_id, bool show_cursor)
      : screen_id_(screen_id), show_cursor_(show_cursor) {}

  ~D3dHdrCaptureContext() { ReleaseAll(); }

  bool Initialize() {
    ResolvedDxgiOutput resolved;
    if (!ResolveDxgiOutput(screen_id_, device_name_, &resolved)) {
      std::cerr << "[HdrScreenCapturer] Failed to resolve DXGI output for "
                   "screen_id="
                << screen_id_ << ".\n";
      return false;
    }

    if (!CreateDeviceAndShaders(resolved.adapter.Get(),
                                resolved.adapter_luid)) {
      ReleaseAll();
      return false;
    }

    if (!BindDuplication(std::move(resolved), /*log_errors=*/true)) {
      ReleaseAll();
      return false;
    }

    std::cerr << "[HdrScreenCapturer] Initialized (screen_id=" << screen_id_
              << " mode=" << ColorModeLabel(color_mode_)
              << " sdr_white_level=" << sdr_white_level_
              << " rotation=" << static_cast<int>(rotation_) << ").\n";
    return true;
  }

  bool HasDuplication() const { return duplication_ != nullptr; }

  bool ReinitializeAfterLoss(bool force_device_recreate, bool log_errors) {
    ReleaseDuplication();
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
      if (!CreateDeviceAndShaders(resolved.adapter.Get(),
                                  resolved.adapter_luid)) {
        return false;
      }
    }

    return BindDuplication(std::move(resolved), log_errors);
  }

  // Returns true when `out_frame` is ready to deliver, false if capture needs
  // recovery (`*needs_recovery == true`) or no frame is available yet.
  bool CaptureNextFrame(bool first_frame,
                        libwebrtc::scoped_refptr<libwebrtc::RTCVideoFrame>*
                            out_frame,
                        bool* needs_recovery,
                        bool* device_lost) {
    *needs_recovery = false;
    *device_lost = false;

    if (!duplication_) {
      *needs_recovery = true;
      return false;
    }

    if (RefreshOutputState()) {
      // White level or HDR mode changed; recreate duplication so DWM delivers
      // an immediate full frame even when the shared monitor is static.
      *needs_recovery = true;
      return false;
    }

    DXGI_OUTDUPL_FRAME_INFO frame_info = {};
    ComPtr<IDXGIResource> desktop_resource;
    const UINT timeout_ms = first_frame ? 16u : 0u;
    const HRESULT acquire_hr = duplication_->AcquireNextFrame(
        timeout_ms, &frame_info, &desktop_resource);

    if (acquire_hr == DXGI_ERROR_WAIT_TIMEOUT) {
      if (last_frame_) {
        *out_frame = last_frame_;
        return true;
      }
      return false;
    }

    if (FAILED(acquire_hr)) {
      if (acquire_hr == DXGI_ERROR_DEVICE_REMOVED ||
          acquire_hr == DXGI_ERROR_DEVICE_RESET ||
          (device_ && FAILED(device_->GetDeviceRemovedReason()))) {
        *device_lost = true;
      }
      *needs_recovery = true;
      return false;
    }

    FrameReleaseGuard release_guard(duplication_.Get(), &desktop_resource);

    bool cursor_dirty = false;
    if (show_cursor_) {
      if (frame_info.LastMouseUpdateTime.QuadPart != 0) {
        const bool new_visible = (frame_info.PointerPosition.Visible != FALSE);
        const int new_x =
            static_cast<int>(frame_info.PointerPosition.Position.x);
        const int new_y =
            static_cast<int>(frame_info.PointerPosition.Position.y);
        if (new_visible != cursor_visible_ || new_x != cursor_x_ ||
            new_y != cursor_y_) {
          cursor_visible_ = new_visible;
          cursor_x_ = new_x;
          cursor_y_ = new_y;
          cursor_dirty = true;
        }
      }

      if (frame_info.PointerShapeBufferSize > 0) {
        if (frame_info.PointerShapeBufferSize > kMaxPointerShapeBytes) {
          cursor_has_shape_ = false;
          cursor_shape_bytes_ = 0;
          cursor_dirty = true;
        } else {
          std::vector<uint8_t> next_shape(frame_info.PointerShapeBufferSize);
          UINT required_size = 0;
          DXGI_OUTDUPL_POINTER_SHAPE_INFO shape_info = {};
          const HRESULT shape_hr = duplication_->GetFramePointerShape(
              frame_info.PointerShapeBufferSize, next_shape.data(),
              &required_size, &shape_info);
          if (SUCCEEDED(shape_hr) && required_size <= next_shape.size() &&
              (shape_info.Type == DXGI_OUTDUPL_POINTER_SHAPE_TYPE_MONOCHROME ||
               shape_info.Type == DXGI_OUTDUPL_POINTER_SHAPE_TYPE_COLOR ||
               shape_info.Type ==
                   DXGI_OUTDUPL_POINTER_SHAPE_TYPE_MASKED_COLOR)) {
            cursor_shape_buf_.swap(next_shape);
            cursor_shape_info_ = shape_info;
            cursor_shape_bytes_ = required_size;
            cursor_has_shape_ = true;
            cursor_dirty = true;
          } else {
            cursor_has_shape_ = false;
            cursor_shape_bytes_ = 0;
            cursor_dirty = true;
          }
        }
      }
    }

    bool image_dirty = false;
    if ((frame_info.AccumulatedFrames > 0 ||
         frame_info.LastPresentTime.QuadPart != 0) &&
        desktop_resource) {
      ComPtr<ID3D11Texture2D> desktop_tex;
      const HRESULT qi_hr = desktop_resource.As(&desktop_tex);
      if (FAILED(qi_hr) || !desktop_tex) {
        *needs_recovery = true;
        return false;
      }

      if (!ConvertAndDownloadDesktopTexture(desktop_tex.Get(), device_lost)) {
        *needs_recovery = true;
        return false;
      }
      has_desktop_image_ = true;
      image_dirty = true;
    }

    if ((image_dirty || cursor_dirty) && has_desktop_image_ &&
        !desktop_bgra_.empty() && out_width_ > 0 && out_height_ > 0) {
      BuildI420Frame(image_dirty);
    }

    if (last_frame_) {
      *out_frame = last_frame_;
      return true;
    }
    return false;
  }

 private:
  bool CreateDeviceAndShaders(IDXGIAdapter1* adapter,
                              const LUID& adapter_luid) {
    const D3D_FEATURE_LEVEL feature_levels[] = {
        D3D_FEATURE_LEVEL_11_0,
        D3D_FEATURE_LEVEL_10_1,
        D3D_FEATURE_LEVEL_10_0,
    };
    D3D_FEATURE_LEVEL created_level = D3D_FEATURE_LEVEL_11_0;
    const HRESULT dev_hr = D3D11CreateDevice(
        adapter, D3D_DRIVER_TYPE_UNKNOWN, nullptr,
        D3D11_CREATE_DEVICE_BGRA_SUPPORT, feature_levels,
        static_cast<UINT>(ARRAYSIZE(feature_levels)), D3D11_SDK_VERSION,
        &device_, &created_level, &context_);
    if (FAILED(dev_hr) || !device_ || !context_) {
      std::cerr << "[HdrScreenCapturer] D3D11CreateDevice failed: 0x"
                << std::hex << dev_hr << std::dec << "\n";
      return false;
    }

    ComPtr<ID3DBlob> vs_blob;
    ComPtr<ID3DBlob> ps_blob;
    if (!CompileHlslShader(kVertexShaderSource, sizeof(kVertexShaderSource) - 1,
                           "vs_4_0", &vs_blob) ||
        !CompileHlslShader(kPixelShaderSource, sizeof(kPixelShaderSource) - 1,
                           "ps_4_0", &ps_blob)) {
      ReleaseDeviceAndShaders();
      return false;
    }

    HRESULT hr = device_->CreateVertexShader(vs_blob->GetBufferPointer(),
                                             vs_blob->GetBufferSize(), nullptr,
                                             &vertex_shader_);
    if (FAILED(hr) || !vertex_shader_) {
      std::cerr << "[HdrScreenCapturer] CreateVertexShader failed: 0x"
                << std::hex << hr << std::dec << "\n";
      ReleaseDeviceAndShaders();
      return false;
    }

    hr = device_->CreatePixelShader(ps_blob->GetBufferPointer(),
                                    ps_blob->GetBufferSize(), nullptr,
                                    &pixel_shader_);
    if (FAILED(hr) || !pixel_shader_) {
      std::cerr << "[HdrScreenCapturer] CreatePixelShader failed: 0x"
                << std::hex << hr << std::dec << "\n";
      ReleaseDeviceAndShaders();
      return false;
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
      std::cerr << "[HdrScreenCapturer] CreateBuffer(Params) failed: 0x"
                << std::hex << hr << std::dec << "\n";
      ReleaseDeviceAndShaders();
      return false;
    }

    adapter_luid_ = adapter_luid;
    return true;
  }

  bool BindDuplication(ResolvedDxgiOutput resolved, bool log_errors) {
    ComPtr<IDXGIOutput5> output5;
    HRESULT hr = resolved.output.As(&output5);
    if (FAILED(hr) || !output5) {
      if (log_errors) {
        std::cerr << "[HdrScreenCapturer] IDXGIOutput5 unavailable: 0x"
                  << std::hex << hr << std::dec << "\n";
      }
      return false;
    }

    const DXGI_FORMAT supported_formats[] = {
        DXGI_FORMAT_R16G16B16A16_FLOAT,
        DXGI_FORMAT_B8G8R8A8_UNORM,
    };
    ComPtr<IDXGIOutputDuplication> duplication;
    hr = output5->DuplicateOutput1(
        device_.Get(), 0, static_cast<UINT>(ARRAYSIZE(supported_formats)),
        supported_formats, &duplication);
    if (FAILED(hr) || !duplication) {
      if (log_errors) {
        std::cerr << "[HdrScreenCapturer] DuplicateOutput1 failed: 0x"
                  << std::hex << hr << std::dec << "\n";
      }
      return false;
    }

    DXGI_OUTDUPL_DESC dupl_desc = {};
    duplication->GetDesc(&dupl_desc);

    hdr_capture::DisplayColorMode mode = hdr_capture::DisplayColorMode::kHdr;
    if (!ReadOutputColorMode(resolved.output6.Get(), &mode)) {
      mode = hdr_capture::DisplayColorMode::kHdr;
    }
    const uint32_t sdr_white = (mode == hdr_capture::DisplayColorMode::kHdr)
                                   ? QuerySdrWhiteLevel(resolved.device_name)
                                   : 0u;
    if (mode == hdr_capture::DisplayColorMode::kHdr && sdr_white == 0u &&
        !missing_white_level_logged_) {
      missing_white_level_logged_ = true;
      std::cerr << "[HdrScreenCapturer] DISPLAYCONFIG_SDR_WHITE_LEVEL "
                   "unavailable; assuming 80 nits.\n";
    }

    factory_ = std::move(resolved.factory);
    output6_ = std::move(resolved.output6);
    device_name_ = std::move(resolved.device_name);
    duplication_ = std::move(duplication);
    rotation_ = ToDisplayRotation(dupl_desc.Rotation);
    color_mode_ = mode;
    sdr_white_level_ = sdr_white;
    last_state_refresh_ = std::chrono::steady_clock::now();

    cursor_visible_ = false;
    cursor_has_shape_ = false;
    cursor_shape_bytes_ = 0;
    return true;
  }

  // Returns true only when the display color mode itself changed (requiring
  // fresh duplication). SDR white-level slider changes update in-place so the
  // cursor is preserved and DWM's subsequent frame reflects the new scale.
  bool RefreshOutputState() {
    const auto now = std::chrono::steady_clock::now();
    if (now - last_state_refresh_ < kOutputStateRefreshInterval) {
      return false;
    }
    last_state_refresh_ = now;

    if (!factory_ || factory_->IsCurrent() == FALSE) {
      ResolvedDxgiOutput refreshed;
      if (ResolveDxgiOutput(screen_id_, device_name_, &refreshed)) {
        factory_ = std::move(refreshed.factory);
        output6_ = std::move(refreshed.output6);
        device_name_ = std::move(refreshed.device_name);
      } else {
        factory_.Reset();
        output6_.Reset();
      }
    }

    hdr_capture::DisplayColorMode new_mode = color_mode_;
    ReadOutputColorMode(output6_.Get(), &new_mode);
    uint32_t new_white = 0u;
    if (new_mode == hdr_capture::DisplayColorMode::kHdr) {
      new_white = QuerySdrWhiteLevel(device_name_);
      if (new_white == 0u &&
          color_mode_ == hdr_capture::DisplayColorMode::kHdr) {
        // Keep last known level across transient display-config read failures.
        new_white = sdr_white_level_;
      }
    }

    if (new_mode == color_mode_ && new_white == sdr_white_level_) {
      return false;
    }

    const bool mode_changed = (new_mode != color_mode_);
    std::cerr << "[HdrScreenCapturer] Output color state changed ("
              << ColorModeLabel(color_mode_) << "/" << sdr_white_level_
              << " -> " << ColorModeLabel(new_mode) << "/" << new_white
              << ").\n";
    color_mode_ = new_mode;
    sdr_white_level_ = new_white;
    return mode_changed;
  }

  bool EnsureRenderTargets(int width, int height) {
    if (render_target_ && rtv_ && staging_ && out_width_ == width &&
        out_height_ == height) {
      return true;
    }

    render_target_.Reset();
    rtv_.Reset();
    staging_.Reset();

    D3D11_TEXTURE2D_DESC rt_desc = {};
    rt_desc.Width = static_cast<UINT>(width);
    rt_desc.Height = static_cast<UINT>(height);
    rt_desc.MipLevels = 1;
    rt_desc.ArraySize = 1;
    rt_desc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
    rt_desc.SampleDesc.Count = 1;
    rt_desc.Usage = D3D11_USAGE_DEFAULT;
    rt_desc.BindFlags = D3D11_BIND_RENDER_TARGET;

    HRESULT hr = device_->CreateTexture2D(&rt_desc, nullptr, &render_target_);
    if (FAILED(hr) || !render_target_) {
      render_target_.Reset();
      return false;
    }
    hr = device_->CreateRenderTargetView(render_target_.Get(), nullptr, &rtv_);
    if (FAILED(hr) || !rtv_) {
      rtv_.Reset();
      render_target_.Reset();
      return false;
    }

    D3D11_TEXTURE2D_DESC stage_desc = rt_desc;
    stage_desc.Usage = D3D11_USAGE_STAGING;
    stage_desc.BindFlags = 0;
    stage_desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
    hr = device_->CreateTexture2D(&stage_desc, nullptr, &staging_);
    if (FAILED(hr) || !staging_) {
      staging_.Reset();
      rtv_.Reset();
      render_target_.Reset();
      return false;
    }

    out_width_ = width;
    out_height_ = height;
    ResizeAndTrimBuffer(&desktop_bgra_, static_cast<size_t>(width) *
                                            static_cast<size_t>(height) * 4u);
    const int uv_w = (width + 1) / 2;
    const int uv_h = (height + 1) / 2;
    ResizeAndTrimBuffer(&y_plane_, static_cast<size_t>(width) *
                                       static_cast<size_t>(height));
    ResizeAndTrimBuffer(&u_plane_,
                        static_cast<size_t>(uv_w) * static_cast<size_t>(uv_h));
    ResizeAndTrimBuffer(&v_plane_,
                        static_cast<size_t>(uv_w) * static_cast<size_t>(uv_h));
    has_desktop_image_ = false;
    has_clean_i420_ = false;
    prev_cursor_rect_ = hdr_capture::PixelRect{};
    last_frame_ = nullptr;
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

  bool ConvertAndDownloadDesktopTexture(ID3D11Texture2D* desktop_tex,
                                        bool* device_lost) {
    D3D11_TEXTURE2D_DESC src_desc = {};
    desktop_tex->GetDesc(&src_desc);
    const bool is_fp16 = (src_desc.Format == DXGI_FORMAT_R16G16B16A16_FLOAT);
    const bool is_bgra = (src_desc.Format == DXGI_FORMAT_B8G8R8A8_UNORM);
    if ((!is_fp16 && !is_bgra) || src_desc.Width == 0 || src_desc.Height == 0) {
      return false;
    }

    int target_w = 0;
    int target_h = 0;
    hdr_capture::RotatedOutputDimensions(
        static_cast<int>(src_desc.Width), static_cast<int>(src_desc.Height),
        rotation_, &target_w, &target_h);
    if (target_w <= 0 || target_h <= 0) {
      return false;
    }
    if (!EnsureRenderTargets(target_w, target_h)) {
      if (device_ && FAILED(device_->GetDeviceRemovedReason())) {
        *device_lost = true;
      }
      return false;
    }

    ID3D11Texture2D* shader_input_tex = desktop_tex;
    if ((src_desc.BindFlags & D3D11_BIND_SHADER_RESOURCE) == 0) {
      if (!EnsureSrvCopyTexture(src_desc)) {
        if (device_ && FAILED(device_->GetDeviceRemovedReason())) {
          *device_lost = true;
        }
        return false;
      }
      context_->CopyResource(srv_copy_.Get(), desktop_tex);
      shader_input_tex = srv_copy_.Get();
    } else {
      srv_copy_.Reset();
    }

    ComPtr<ID3D11ShaderResourceView> srv;
    HRESULT hr = device_->CreateShaderResourceView(shader_input_tex, nullptr,
                                                   &srv);
    if (FAILED(hr) || !srv) {
      if (device_ && FAILED(device_->GetDeviceRemovedReason())) {
        *device_lost = true;
      }
      return false;
    }

    ShaderParams params;
    params.inv_sdr_white = is_fp16
                               ? hdr_capture::ComputeInvSdrWhiteScale(
                                     color_mode_, sdr_white_level_)
                               : 1.0f;
    params.is_linear_fp16 = is_fp16 ? 1 : 0;
    params.rotation = static_cast<int32_t>(rotation_);
    params.src_width = static_cast<int32_t>(src_desc.Width);
    params.src_height = static_cast<int32_t>(src_desc.Height);
    context_->UpdateSubresource(params_buffer_.Get(), 0, nullptr, &params, 0,
                                0);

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

    // Unbind SRV/RTV immediately so neither DXGI's acquired desktop image nor
    // our render target stays bound across CopyResource / ReleaseFrame.
    ID3D11ShaderResourceView* null_srv = nullptr;
    ID3D11RenderTargetView* null_rtv = nullptr;
    context_->PSSetShaderResources(0, 1, &null_srv);
    context_->OMSetRenderTargets(1, &null_rtv, nullptr);
    srv.Reset();

    context_->CopyResource(staging_.Get(), render_target_.Get());

    D3D11_MAPPED_SUBRESOURCE mapped = {};
    hr = context_->Map(staging_.Get(), 0, D3D11_MAP_READ, 0, &mapped);
    if (FAILED(hr)) {
      if (hr == DXGI_ERROR_DEVICE_REMOVED || hr == DXGI_ERROR_DEVICE_RESET) {
        *device_lost = true;
      }
      return false;
    }

    const size_t dst_row_bytes = static_cast<size_t>(out_width_) * 4u;
    const bool valid_pitch =
        mapped.pData != nullptr && mapped.RowPitch >= dst_row_bytes;
    if (valid_pitch) {
      const auto* src_bytes = static_cast<const uint8_t*>(mapped.pData);
      for (int row = 0; row < out_height_; ++row) {
        std::memcpy(
            desktop_bgra_.data() + static_cast<size_t>(row) * dst_row_bytes,
            src_bytes +
                static_cast<size_t>(row) * static_cast<size_t>(mapped.RowPitch),
            dst_row_bytes);
      }
    }
    context_->Unmap(staging_.Get(), 0);
    return valid_pitch;
  }

  void BuildI420Frame(bool full_image_dirty) {
    const int bgra_stride = out_width_ * 4;
    const hdr_capture::BgraFrameView mutable_frame{
        desktop_bgra_.data(), bgra_stride, out_width_, out_height_};
    const hdr_capture::ConstBgraFrameView const_frame{
        desktop_bgra_.data(), bgra_stride, out_width_, out_height_};
    const int uv_stride = (out_width_ + 1) / 2;
    const hdr_capture::I420PlaneViews i420_planes{
        y_plane_.data(), out_width_, u_plane_.data(), uv_stride,
        v_plane_.data(), uv_stride};

    const bool draw_cursor = show_cursor_ && cursor_visible_ &&
                             cursor_has_shape_ && cursor_shape_bytes_ > 0;
    const hdr_capture::CursorShapeView cursor_shape{
        static_cast<hdr_capture::PointerShapeType>(cursor_shape_info_.Type),
        static_cast<int>(cursor_shape_info_.Width),
        static_cast<int>(cursor_shape_info_.Height),
        static_cast<int>(cursor_shape_info_.Pitch),
        cursor_shape_buf_.data(),
        cursor_shape_bytes_,
    };

    if (full_image_dirty || !has_clean_i420_) {
      if (draw_cursor) {
        hdr_capture::CompositeCursorOntoBgra(
            mutable_frame, cursor_x_, cursor_y_, cursor_shape, &cursor_backup_);
      } else {
        cursor_backup_.rect = hdr_capture::PixelRect{};
        cursor_backup_.pixels.clear();
      }
      hdr_capture::BgraToI420(const_frame, i420_planes);
      if (!cursor_backup_.empty()) {
        hdr_capture::RestoreCursorBackup(mutable_frame, cursor_backup_);
      }
      prev_cursor_rect_ = cursor_backup_.rect;
      has_clean_i420_ = true;
    } else {
      // Static desktop with cursor movement: only re-convert the old and new
      // cursor rectangles instead of the full desktop.
      if (!prev_cursor_rect_.empty()) {
        hdr_capture::BgraToI420Rect(const_frame, prev_cursor_rect_,
                                    i420_planes);
      }
      if (draw_cursor) {
        hdr_capture::CompositeCursorOntoBgra(
            mutable_frame, cursor_x_, cursor_y_, cursor_shape, &cursor_backup_);
        if (!cursor_backup_.empty()) {
          hdr_capture::BgraToI420Rect(const_frame, cursor_backup_.rect,
                                      i420_planes);
          hdr_capture::RestoreCursorBackup(mutable_frame, cursor_backup_);
        }
        prev_cursor_rect_ = cursor_backup_.rect;
      } else {
        prev_cursor_rect_ = hdr_capture::PixelRect{};
      }
    }

    last_frame_ = libwebrtc::RTCVideoFrame::Create(
        out_width_, out_height_, y_plane_.data(), out_width_, u_plane_.data(),
        uv_stride, v_plane_.data(), uv_stride);
  }

  void ReleaseDuplication() {
    duplication_.Reset();
    srv_copy_.Reset();
    cursor_visible_ = false;
    cursor_has_shape_ = false;
    cursor_shape_bytes_ = 0;
    has_desktop_image_ = false;
    has_clean_i420_ = false;
    prev_cursor_rect_ = hdr_capture::PixelRect{};
    last_frame_ = nullptr;
  }

  void ReleaseDeviceAndShaders() {
    if (context_) {
      context_->ClearState();
    }
    render_target_.Reset();
    rtv_.Reset();
    staging_.Reset();
    srv_copy_.Reset();
    params_buffer_.Reset();
    pixel_shader_.Reset();
    vertex_shader_.Reset();
    context_.Reset();
    device_.Reset();
    out_width_ = 0;
    out_height_ = 0;
    has_desktop_image_ = false;
    has_clean_i420_ = false;
    prev_cursor_rect_ = hdr_capture::PixelRect{};
    ResizeAndTrimBuffer(&desktop_bgra_, 0);
    ResizeAndTrimBuffer(&y_plane_, 0);
    ResizeAndTrimBuffer(&u_plane_, 0);
    ResizeAndTrimBuffer(&v_plane_, 0);
    ResizeAndTrimBuffer(&cursor_backup_.pixels, 0);
    ResizeAndTrimBuffer(&cursor_shape_buf_, 0);
    adapter_luid_ = {};
  }

  void ReleaseAll() {
    ReleaseDuplication();
    ReleaseDeviceAndShaders();
    output6_.Reset();
    factory_.Reset();
    last_frame_ = nullptr;
  }

  const int64_t screen_id_;
  const bool show_cursor_;

  ComPtr<IDXGIFactory1> factory_;
  ComPtr<IDXGIOutput6> output6_;
  std::wstring device_name_;
  LUID adapter_luid_ = {};

  ComPtr<ID3D11Device> device_;
  ComPtr<ID3D11DeviceContext> context_;
  ComPtr<ID3D11VertexShader> vertex_shader_;
  ComPtr<ID3D11PixelShader> pixel_shader_;
  ComPtr<ID3D11Buffer> params_buffer_;
  ComPtr<ID3D11Texture2D> render_target_;
  ComPtr<ID3D11RenderTargetView> rtv_;
  ComPtr<ID3D11Texture2D> staging_;
  ComPtr<ID3D11Texture2D> srv_copy_;
  ComPtr<IDXGIOutputDuplication> duplication_;

  hdr_capture::DisplayRotation rotation_ =
      hdr_capture::DisplayRotation::kRotate0;
  hdr_capture::DisplayColorMode color_mode_ =
      hdr_capture::DisplayColorMode::kHdr;
  uint32_t sdr_white_level_ = 0;
  bool missing_white_level_logged_ = false;
  std::chrono::steady_clock::time_point last_state_refresh_;

  int out_width_ = 0;
  int out_height_ = 0;
  std::vector<uint8_t> desktop_bgra_;
  std::vector<uint8_t> y_plane_;
  std::vector<uint8_t> u_plane_;
  std::vector<uint8_t> v_plane_;
  hdr_capture::CursorBackup cursor_backup_;
  hdr_capture::PixelRect prev_cursor_rect_;
  bool has_desktop_image_ = false;
  bool has_clean_i420_ = false;
  libwebrtc::scoped_refptr<libwebrtc::RTCVideoFrame> last_frame_;

  bool cursor_visible_ = false;
  bool cursor_has_shape_ = false;
  int cursor_x_ = 0;
  int cursor_y_ = 0;
  DXGI_OUTDUPL_POINTER_SHAPE_INFO cursor_shape_info_ = {};
  std::vector<uint8_t> cursor_shape_buf_;
  size_t cursor_shape_bytes_ = 0;
};

}  // namespace

bool WindowsHdrScreenCapturer::IsScreenSourceHdr(const std::string& source_id) {
  int64_t screen_id = -1;
  if (!hdr_capture::ParseScreenSourceId(source_id, &screen_id)) {
    return false;
  }
  ResolvedDxgiOutput resolved;
  if (!ResolveDxgiOutput(screen_id, std::wstring(), &resolved)) {
    return false;
  }
  hdr_capture::DisplayColorMode mode = hdr_capture::DisplayColorMode::kSdr;
  if (!ReadOutputColorMode(resolved.output6.Get(), &mode)) {
    return false;
  }
  return mode == hdr_capture::DisplayColorMode::kHdr;
}

libwebrtc::scoped_refptr<WindowsHdrScreenCapturer>
WindowsHdrScreenCapturer::Create(const std::string& source_id,
                                 double fps,
                                 bool show_cursor) {
  int64_t screen_id = -1;
  if (!hdr_capture::ParseScreenSourceId(source_id, &screen_id)) {
    return nullptr;
  }
  libwebrtc::scoped_refptr<WindowsHdrScreenCapturer> capturer(
      new libwebrtc::RefCountedObject<WindowsHdrScreenCapturer>(
          screen_id, hdr_capture::ClampCaptureFps(fps), show_cursor));
  if (!capturer->Initialize()) {
    return nullptr;
  }
  return capturer;
}

WindowsHdrScreenCapturer::WindowsHdrScreenCapturer(int64_t screen_id,
                                                   double fps,
                                                   bool show_cursor)
    : screen_id_(screen_id), fps_(fps), show_cursor_(show_cursor) {}

WindowsHdrScreenCapturer::~WindowsHdrScreenCapturer() {
  StopCapture();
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

bool WindowsHdrScreenCapturer::Initialize() {
  capture_thread_ = std::thread(&WindowsHdrScreenCapturer::ThreadMain, this);
  {
    std::lock_guard<std::mutex> lock(state_mutex_);
    capture_thread_id_ = capture_thread_.get_id();
  }

  std::unique_lock<std::mutex> lock(state_mutex_);
  state_cv_.wait(lock, [this] { return init_done_; });
  const bool ok = init_succeeded_;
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
  const HRESULT co_hr = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  const bool co_initialized = SUCCEEDED(co_hr);

  {
    D3dHdrCaptureContext ctx(screen_id_, show_cursor_);
    const bool ok = ctx.Initialize();

    {
      std::lock_guard<std::mutex> lock(state_mutex_);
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
            std::cerr << "[HdrScreenCapturer] Duplication recovered.\n";
            in_recovery = false;
          }
          first_frame = true;
          return true;
        }
        if (!in_recovery) {
          std::cerr << "[HdrScreenCapturer] Capture interrupted (device_lost="
                    << (force_device_recreate ? 1 : 0) << "); retrying.\n";
          in_recovery = true;
        }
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

        if (!ctx.HasDuplication()) {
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

  if (co_initialized) {
    CoUninitialize();
  }

  {
    std::lock_guard<std::mutex> lock(state_mutex_);
    thread_exited_ = true;
  }
  state_cv_.notify_all();
}

}  // namespace flutter_webrtc_plugin

#endif  // _WIN32

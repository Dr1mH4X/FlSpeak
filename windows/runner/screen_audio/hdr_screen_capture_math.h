#ifndef FLSPEAK_WINDOWS_RUNNER_SCREEN_AUDIO_HDR_SCREEN_CAPTURE_MATH_H_
#define FLSPEAK_WINDOWS_RUNNER_SCREEN_AUDIO_HDR_SCREEN_CAPTURE_MATH_H_

#include <cerrno>
#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <string>
#include <vector>

namespace flutter_webrtc_plugin {
namespace hdr_capture {

// Mirror the DXGI_COLOR_SPACE_TYPE numeric values we classify so this header
// stays free of <windows.h>/<dxgicommon.h> and compiles in host unit tests.
constexpr int kDxgiColorSpaceRgbFullG22NoneP709 = 0;
constexpr int kDxgiColorSpaceRgbFullG10NoneP709 = 1;
constexpr int kDxgiColorSpaceRgbFullG2084NoneP2020 = 12;

// Plausible DISPLAYCONFIG_SDR_WHITE_LEVEL bounds (1000 == 80 nits; Windows
// slider ranges 80-480 nits [1000-6000]). Bounds guard against broken driver
// metadata producing extreme gain or crushing the image to black.
constexpr uint32_t kMinValidSdrWhiteLevel = 250;    // 20 nits
constexpr uint32_t kDefaultSdrWhiteLevel = 1000;    // 80 nits
constexpr uint32_t kMaxValidSdrWhiteLevel = 12500;  // 1000 nits

enum class DisplayColorMode {
  kSdr,
  kWcgSdr,
  kHdr,
};

struct GdiDisplayEntry {
  int64_t device_index = 0;
  std::wstring device_name;
};

struct ConstBgraFrameView {
  const uint8_t* data = nullptr;
  int stride = 0;
  int width = 0;
  int height = 0;
};

struct I420PlaneViews {
  uint8_t* y = nullptr;
  int y_stride = 0;
  uint8_t* u = nullptr;
  int u_stride = 0;
  uint8_t* v = nullptr;
  int v_stride = 0;
};

inline DisplayColorMode ClassifyDxgiColorSpace(int dxgi_color_space) {
  if (dxgi_color_space == kDxgiColorSpaceRgbFullG2084NoneP2020) {
    return DisplayColorMode::kHdr;
  }
  if (dxgi_color_space == kDxgiColorSpaceRgbFullG10NoneP709) {
    return DisplayColorMode::kWcgSdr;
  }
  return DisplayColorMode::kSdr;
}

// Returns the linear multiplier (1000 / SDRWhiteLevel) that maps Windows' HDR
// scRGB SDR white onto 1.0. Non-HDR outputs (including Windows 11 ACM/WCG SDR,
// where FP16 1.0 already equals display reference white) always return 1.0.
inline float ComputeInvSdrWhiteScale(DisplayColorMode mode,
                                     uint32_t sdr_white_level) {
  if (mode != DisplayColorMode::kHdr) {
    return 1.0f;
  }
  if (sdr_white_level < kMinValidSdrWhiteLevel ||
      sdr_white_level > kMaxValidSdrWhiteLevel) {
    return 1.0f;
  }
  return static_cast<float>(kDefaultSdrWhiteLevel) /
         static_cast<float>(sdr_white_level);
}

// Applies the IEC 61966-2-1 linear-to-sRGB transfer function with [0, 1] clamp.
// NaN and negative out-of-gamut scRGB values clamp cleanly to 0.0.
inline float LinearToSrgb(float linear) {
  if (!(linear > 0.0f)) {
    return 0.0f;
  }
  if (linear >= 1.0f) {
    return 1.0f;
  }
  if (linear <= 0.0031308f) {
    return linear * 12.92f;
  }
  return 1.055f * std::pow(linear, 1.0f / 2.4f) - 0.055f;
}

inline uint8_t FloatUnitToUint8(float value) {
  if (!(value > 0.0f)) {
    return 0;
  }
  if (value >= 1.0f) {
    return 255;
  }
  const int rounded = static_cast<int>(value * 255.0f + 0.5f);
  if (rounded <= 0) return 0;
  if (rounded >= 255) return 255;
  return static_cast<uint8_t>(rounded);
}

// Reference CPU equivalent of the D3D11 pixel shader's HDR-to-SDR pass.
inline void NormalizeLinearRgbToSrgb8(float r,
                                      float g,
                                      float b,
                                      float inv_sdr_white,
                                      uint8_t* out_b,
                                      uint8_t* out_g,
                                      uint8_t* out_r) {
  *out_r = FloatUnitToUint8(LinearToSrgb(r * inv_sdr_white));
  *out_g = FloatUnitToUint8(LinearToSrgb(g * inv_sdr_white));
  *out_b = FloatUnitToUint8(LinearToSrgb(b * inv_sdr_white));
}

inline double ClampCaptureFps(double fps) {
  if (!(fps > 0.0)) {
    return 30.0;
  }
  if (fps < 1.0) {
    return 1.0;
  }
  if (fps > 60.0) {
    return 60.0;
  }
  return fps;
}

// Clamps a WGC frame's ContentSize against the backing ID3D11Texture2D
// dimensions so mid-resize transitions never read outside the surface.
inline bool ClampWgcFrameDimensions(int content_width,
                                    int content_height,
                                    int texture_width,
                                    int texture_height,
                                    int* out_width,
                                    int* out_height) {
  if (!out_width || !out_height || content_width <= 0 || content_height <= 0 ||
      texture_width <= 0 || texture_height <= 0) {
    return false;
  }
  *out_width = (content_width < texture_width) ? content_width : texture_width;
  *out_height =
      (content_height < texture_height) ? content_height : texture_height;
  return *out_width > 0 && *out_height > 0;
}

// Parses a non-negative decimal ScreenId without C++ exceptions
// (_HAS_EXCEPTIONS=0).
inline bool ParseScreenSourceId(const std::string& source_id,
                                int64_t* out_screen_id) {
  if (!out_screen_id || source_id.empty()) {
    return false;
  }
  if (source_id[0] < '0' || source_id[0] > '9') {
    return false;
  }
  errno = 0;
  char* end = nullptr;
  const long long val = std::strtoll(source_id.c_str(), &end, 10);
  if (errno != 0 || end == source_id.c_str() || *end != '\0' || val < 0) {
    return false;
  }
  *out_screen_id = static_cast<int64_t>(val);
  return true;
}

// Reproduces WebRTC ScreenCapturerWinDirectx::GetScreenListFromDeviceNames so
// the decimal source_id returned by RTCDesktopMediaList resolves to the exact
// DXGI output device name even when display indices are non-contiguous.
inline bool ResolveScreenIdToDeviceName(
    int64_t target_screen_id,
    const std::vector<GdiDisplayEntry>& gdi_displays,
    const std::vector<std::wstring>& dxgi_device_names,
    std::wstring* out_device_name) {
  if (!out_device_name || target_screen_id < 0 || dxgi_device_names.empty()) {
    return false;
  }

  int64_t max_screen_id = -1;
  for (const auto& entry : gdi_displays) {
    if (entry.device_index > max_screen_id) {
      max_screen_id = entry.device_index;
    }
  }

  for (const auto& dxgi_name : dxgi_device_names) {
    int64_t assigned_id = -1;
    for (const auto& gdi : gdi_displays) {
      if (gdi.device_name == dxgi_name) {
        assigned_id = gdi.device_index;
        break;
      }
    }
    if (assigned_id < 0) {
      ++max_screen_id;
      assigned_id = max_screen_id;
    }
    if (assigned_id == target_screen_id) {
      *out_device_name = dxgi_name;
      return true;
    }
  }
  return false;
}

inline uint8_t RgbToBt601Y(int r, int g, int b) {
  return static_cast<uint8_t>(((66 * r + 129 * g + 25 * b + 128) >> 8) + 16);
}

// Offset by 32768 (= 128 << 8) before shifting so the dividend is always
// non-negative and avoids implementation-defined signed right-shift in C++17.
inline uint8_t RgbToBt601U(int r, int g, int b) {
  return static_cast<uint8_t>(
      ((-38 * r - 74 * g + 112 * b + 128 + 32768) >> 8));
}

inline uint8_t RgbToBt601V(int r, int g, int b) {
  return static_cast<uint8_t>(
      ((112 * r - 94 * g - 18 * b + 128 + 32768) >> 8));
}

// Converts a BGRA8 frame (with arbitrary row stride) to BT.601 limited-range
// I420, matching libyuv::ARGBToI420 / libyuv::I420ToABGR used by libwebrtc and
// FlutterVideoRenderer because RTCVideoFrame::Create does not tag BT.709 VUI.
inline void BgraToI420(const ConstBgraFrameView& src,
                       const I420PlaneViews& dst) {
  if (!src.data || !dst.y || !dst.u || !dst.v || src.width <= 0 ||
      src.height <= 0) {
    return;
  }
  const int64_t uv_min_stride = (static_cast<int64_t>(src.width) + 1) / 2;
  if (static_cast<int64_t>(src.stride) < static_cast<int64_t>(src.width) * 4 ||
      static_cast<int64_t>(dst.y_stride) < static_cast<int64_t>(src.width) ||
      static_cast<int64_t>(dst.u_stride) < uv_min_stride ||
      static_cast<int64_t>(dst.v_stride) < uv_min_stride) {
    return;
  }

  const int even_width = src.width & ~1;
  for (int y = 0; y < src.height; y += 2) {
    const int y_next = (y + 1 < src.height) ? (y + 1) : y;
    const uint8_t* row0 =
        src.data + static_cast<size_t>(y) * static_cast<size_t>(src.stride);
    const uint8_t* row1 =
        src.data +
        static_cast<size_t>(y_next) * static_cast<size_t>(src.stride);

    uint8_t* y_out0 =
        dst.y + static_cast<size_t>(y) * static_cast<size_t>(dst.y_stride);
    uint8_t* y_out1 =
        (y + 1 < src.height)
            ? (dst.y +
               static_cast<size_t>(y + 1) * static_cast<size_t>(dst.y_stride))
            : nullptr;

    const int uv_row = y >> 1;
    uint8_t* u_out =
        dst.u + static_cast<size_t>(uv_row) * static_cast<size_t>(dst.u_stride);
    uint8_t* v_out =
        dst.v + static_cast<size_t>(uv_row) * static_cast<size_t>(dst.v_stride);

    for (int x = 0; x < even_width; x += 2) {
      const size_t o0 = static_cast<size_t>(x) * 4u;
      const size_t o1 = o0 + 4u;

      const int b00 = row0[o0 + 0];
      const int g00 = row0[o0 + 1];
      const int r00 = row0[o0 + 2];

      const int b01 = row0[o1 + 0];
      const int g01 = row0[o1 + 1];
      const int r01 = row0[o1 + 2];

      const int b10 = row1[o0 + 0];
      const int g10 = row1[o0 + 1];
      const int r10 = row1[o0 + 2];

      const int b11 = row1[o1 + 0];
      const int g11 = row1[o1 + 1];
      const int r11 = row1[o1 + 2];

      y_out0[x] = RgbToBt601Y(r00, g00, b00);
      y_out0[x + 1] = RgbToBt601Y(r01, g01, b01);
      if (y_out1) {
        y_out1[x] = RgbToBt601Y(r10, g10, b10);
        y_out1[x + 1] = RgbToBt601Y(r11, g11, b11);
      }

      const int r_avg = (r00 + r01 + r10 + r11 + 2) >> 2;
      const int g_avg = (g00 + g01 + g10 + g11 + 2) >> 2;
      const int b_avg = (b00 + b01 + b10 + b11 + 2) >> 2;

      const int uv_col = x >> 1;
      u_out[uv_col] = RgbToBt601U(r_avg, g_avg, b_avg);
      v_out[uv_col] = RgbToBt601V(r_avg, g_avg, b_avg);
    }

    if (even_width < src.width) {
      const size_t o = static_cast<size_t>(even_width) * 4u;
      const int b0 = row0[o + 0];
      const int g0 = row0[o + 1];
      const int r0 = row0[o + 2];
      const int b1 = row1[o + 0];
      const int g1 = row1[o + 1];
      const int r1 = row1[o + 2];

      y_out0[even_width] = RgbToBt601Y(r0, g0, b0);
      if (y_out1) {
        y_out1[even_width] = RgbToBt601Y(r1, g1, b1);
      }
      const int r_avg = (r0 + r1 + 1) >> 1;
      const int g_avg = (g0 + g1 + 1) >> 1;
      const int b_avg = (b0 + b1 + 1) >> 1;
      const int uv_col = even_width >> 1;
      u_out[uv_col] = RgbToBt601U(r_avg, g_avg, b_avg);
      v_out[uv_col] = RgbToBt601V(r_avg, g_avg, b_avg);
    }
  }
}

}  // namespace hdr_capture
}  // namespace flutter_webrtc_plugin

#endif  // FLSPEAK_WINDOWS_RUNNER_SCREEN_AUDIO_HDR_SCREEN_CAPTURE_MATH_H_

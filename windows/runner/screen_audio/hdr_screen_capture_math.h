#ifndef FLSPEAK_WINDOWS_RUNNER_SCREEN_AUDIO_HDR_SCREEN_CAPTURE_MATH_H_
#define FLSPEAK_WINDOWS_RUNNER_SCREEN_AUDIO_HDR_SCREEN_CAPTURE_MATH_H_

#include <cerrno>
#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

namespace flutter_webrtc_plugin {
namespace hdr_capture {

// Mirror the DXGI_COLOR_SPACE_TYPE numeric values we classify so this header
// stays free of <windows.h>/<dxgicommon.h> and compiles in host unit tests.
constexpr int kDxgiColorSpaceRgbFullG22NoneP709 = 0;
constexpr int kDxgiColorSpaceRgbFullG10NoneP709 = 1;
constexpr int kDxgiColorSpaceRgbFullG2084NoneP2020 = 12;

// Minimum plausible DISPLAYCONFIG_SDR_WHITE_LEVEL (250 == 20 nits; Windows
// uses 1000 == 80 nits as the 0% slider floor). Values below this are treated
// as invalid so a broken driver cannot produce extreme gain.
constexpr uint32_t kMinValidSdrWhiteLevel = 250;
constexpr uint32_t kDefaultSdrWhiteLevel = 1000;

enum class DisplayColorMode {
  kSdr,
  kWcgSdr,
  kHdr,
};

enum class DisplayRotation : int32_t {
  kRotate0 = 0,
  kRotate90 = 1,
  kRotate180 = 2,
  kRotate270 = 3,
};

enum class PointerShapeType : uint32_t {
  kMonochrome = 1,
  kColor = 2,
  kMaskedColor = 4,
};

struct GdiDisplayEntry {
  int64_t device_index = 0;
  std::wstring device_name;
};

struct PixelRect {
  int x = 0;
  int y = 0;
  int width = 0;
  int height = 0;

  bool empty() const { return width <= 0 || height <= 0; }
};

struct BgraFrameView {
  uint8_t* data = nullptr;
  int stride = 0;
  int width = 0;
  int height = 0;
};

struct ConstBgraFrameView {
  const uint8_t* data = nullptr;
  int stride = 0;
  int width = 0;
  int height = 0;
};

struct CursorShapeView {
  PointerShapeType type = PointerShapeType::kColor;
  int width = 0;
  int height = 0;
  int pitch = 0;
  const uint8_t* data = nullptr;
  size_t size = 0;
};

struct I420PlaneViews {
  uint8_t* y = nullptr;
  int y_stride = 0;
  uint8_t* u = nullptr;
  int u_stride = 0;
  uint8_t* v = nullptr;
  int v_stride = 0;
};

struct CursorBackup {
  PixelRect rect;
  std::vector<uint8_t> pixels;

  bool empty() const { return rect.empty() || pixels.empty(); }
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
  if (sdr_white_level < kMinValidSdrWhiteLevel) {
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

// Computes the upright output dimensions given an unrotated DXGI surface size.
inline void RotatedOutputDimensions(int src_width,
                                    int src_height,
                                    DisplayRotation rotation,
                                    int* out_width,
                                    int* out_height) {
  if (rotation == DisplayRotation::kRotate90 ||
      rotation == DisplayRotation::kRotate270) {
    *out_width = src_height;
    *out_height = src_width;
  } else {
    *out_width = src_width;
    *out_height = src_height;
  }
}

// Maps an upright destination pixel (dst_x, dst_y) back to the unrotated DXGI
// desktop texture coordinate (src_x, src_y), matching libyuv/WebRTC rotation.
inline void MapRotatedPixelToSource(int dst_x,
                                    int dst_y,
                                    int src_width,
                                    int src_height,
                                    DisplayRotation rotation,
                                    int* src_x,
                                    int* src_y) {
  switch (rotation) {
    case DisplayRotation::kRotate90:
      *src_x = dst_y;
      *src_y = src_height - 1 - dst_x;
      break;
    case DisplayRotation::kRotate180:
      *src_x = src_width - 1 - dst_x;
      *src_y = src_height - 1 - dst_y;
      break;
    case DisplayRotation::kRotate270:
      *src_x = src_width - 1 - dst_y;
      *src_y = dst_x;
      break;
    case DisplayRotation::kRotate0:
    default:
      *src_x = dst_x;
      *src_y = dst_y;
      break;
  }
}

// Parses a non-negative decimal ScreenId without C++ exceptions
// (_HAS_EXCEPTIONS=0).
inline bool ParseScreenSourceId(const std::string& source_id,
                                int64_t* out_screen_id) {
  if (source_id.empty()) {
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
  if (target_screen_id < 0 || dxgi_device_names.empty()) {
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

// Composites a DXGI hardware cursor onto a BGRA8 frame buffer and saves the
// overwritten rectangle into `backup` so the caller can restore the clean
// desktop image after encoding without cloning the full frame.
inline void CompositeCursorOntoBgra(const BgraFrameView& frame,
                                    int cursor_x,
                                    int cursor_y,
                                    const CursorShapeView& shape,
                                    CursorBackup* backup) {
  if (backup) {
    backup->rect = PixelRect{};
    backup->pixels.clear();
  }
  if (!frame.data || !shape.data || frame.width <= 0 || frame.height <= 0 ||
      static_cast<int64_t>(frame.stride) <
          static_cast<int64_t>(frame.width) * 4 ||
      shape.width <= 0 || shape.height <= 0 || shape.pitch <= 0) {
    return;
  }

  const int effective_height =
      (shape.type == PointerShapeType::kMonochrome) ? (shape.height / 2)
                                                    : shape.height;
  if (effective_height <= 0) {
    return;
  }

  // Validate required buffer size in 64-bit arithmetic before reading any
  // shape bytes to avoid signed 32-bit overflow on malformed driver metadata.
  const uint64_t required_bytes =
      static_cast<uint64_t>(shape.height) * static_cast<uint64_t>(shape.pitch);
  if (static_cast<uint64_t>(shape.size) < required_bytes) {
    return;
  }
  if (shape.type == PointerShapeType::kMonochrome) {
    const int64_t min_pitch = (static_cast<int64_t>(shape.width) + 7) / 8;
    if (static_cast<int64_t>(shape.pitch) < min_pitch) {
      return;
    }
  } else {
    if (static_cast<int64_t>(shape.pitch) <
        static_cast<int64_t>(shape.width) * 4) {
      return;
    }
  }

  const int64_t end_x =
      static_cast<int64_t>(cursor_x) + static_cast<int64_t>(shape.width);
  const int64_t end_y =
      static_cast<int64_t>(cursor_y) + static_cast<int64_t>(effective_height);
  const int x0 = (cursor_x > 0) ? cursor_x : 0;
  const int y0 = (cursor_y > 0) ? cursor_y : 0;
  const int x1 = static_cast<int>(
      (end_x < static_cast<int64_t>(frame.width)) ? end_x : frame.width);
  const int y1 = static_cast<int>(
      (end_y < static_cast<int64_t>(frame.height)) ? end_y : frame.height);
  if (x0 >= x1 || y0 >= y1) {
    return;
  }

  const int copy_w = x1 - x0;
  const int copy_h = y1 - y0;
  if (backup) {
    backup->rect = PixelRect{x0, y0, copy_w, copy_h};
    backup->pixels.resize(static_cast<size_t>(copy_w) *
                          static_cast<size_t>(copy_h) * 4u);
    for (int row = 0; row < copy_h; ++row) {
      const uint8_t* src_row =
          frame.data + static_cast<size_t>(y0 + row) *
                           static_cast<size_t>(frame.stride) +
          static_cast<size_t>(x0) * 4u;
      std::memcpy(backup->pixels.data() +
                      static_cast<size_t>(row) * static_cast<size_t>(copy_w) *
                          4u,
                  src_row, static_cast<size_t>(copy_w) * 4u);
    }
  }

  for (int dst_y = y0; dst_y < y1; ++dst_y) {
    const int cy = dst_y - cursor_y;
    uint8_t* dst_row =
        frame.data +
        static_cast<size_t>(dst_y) * static_cast<size_t>(frame.stride);
    for (int dst_x = x0; dst_x < x1; ++dst_x) {
      const int cx = dst_x - cursor_x;
      uint8_t* dst = dst_row + static_cast<size_t>(dst_x) * 4u;

      if (shape.type == PointerShapeType::kMonochrome) {
        const uint8_t bit_mask = static_cast<uint8_t>(0x80u >> (cx & 7));
        const size_t byte_col = static_cast<size_t>(cx >> 3);
        const bool and_set =
            (shape.data[static_cast<size_t>(cy) *
                            static_cast<size_t>(shape.pitch) +
                        byte_col] &
             bit_mask) != 0;
        const bool xor_set =
            (shape.data[static_cast<size_t>(cy + effective_height) *
                            static_cast<size_t>(shape.pitch) +
                        byte_col] &
             bit_mask) != 0;
        if (!and_set && !xor_set) {
          dst[0] = 0;
          dst[1] = 0;
          dst[2] = 0;
        } else if (!and_set && xor_set) {
          dst[0] = 255;
          dst[1] = 255;
          dst[2] = 255;
        } else if (and_set && xor_set) {
          dst[0] ^= 0xFFu;
          dst[1] ^= 0xFFu;
          dst[2] ^= 0xFFu;
        }
        dst[3] = 255;
      } else {
        const uint8_t* src = shape.data +
                             static_cast<size_t>(cy) *
                                 static_cast<size_t>(shape.pitch) +
                             static_cast<size_t>(cx) * 4u;
        if (shape.type == PointerShapeType::kMaskedColor) {
          if (src[3] != 0) {
            dst[0] ^= src[0];
            dst[1] ^= src[1];
            dst[2] ^= src[2];
          } else {
            dst[0] = src[0];
            dst[1] = src[1];
            dst[2] = src[2];
          }
          dst[3] = 255;
        } else {
          // Straight alpha blend (DXGI_OUTDUPL_POINTER_SHAPE_TYPE_COLOR).
          const uint32_t alpha = src[3];
          if (alpha == 255u) {
            dst[0] = src[0];
            dst[1] = src[1];
            dst[2] = src[2];
            dst[3] = 255;
          } else if (alpha > 0u) {
            const uint32_t inv_alpha = 255u - alpha;
            dst[0] = static_cast<uint8_t>(
                (static_cast<uint32_t>(src[0]) * alpha +
                 static_cast<uint32_t>(dst[0]) * inv_alpha + 127u) /
                255u);
            dst[1] = static_cast<uint8_t>(
                (static_cast<uint32_t>(src[1]) * alpha +
                 static_cast<uint32_t>(dst[1]) * inv_alpha + 127u) /
                255u);
            dst[2] = static_cast<uint8_t>(
                (static_cast<uint32_t>(src[2]) * alpha +
                 static_cast<uint32_t>(dst[2]) * inv_alpha + 127u) /
                255u);
            dst[3] = 255;
          }
        }
      }
    }
  }
}

inline void RestoreCursorBackup(const BgraFrameView& frame,
                                const CursorBackup& backup) {
  if (!frame.data || backup.empty() || frame.width <= 0 || frame.height <= 0 ||
      static_cast<int64_t>(frame.stride) <
          static_cast<int64_t>(frame.width) * 4) {
    return;
  }
  if (backup.rect.x < 0 || backup.rect.y < 0 ||
      static_cast<int64_t>(backup.rect.x) +
              static_cast<int64_t>(backup.rect.width) >
          static_cast<int64_t>(frame.width) ||
      static_cast<int64_t>(backup.rect.y) +
              static_cast<int64_t>(backup.rect.height) >
          static_cast<int64_t>(frame.height)) {
    return;
  }
  const uint64_t row_bytes = static_cast<uint64_t>(backup.rect.width) * 4u;
  const uint64_t total_bytes =
      row_bytes * static_cast<uint64_t>(backup.rect.height);
  if (static_cast<uint64_t>(backup.pixels.size()) < total_bytes) {
    return;
  }
  const size_t row_bytes_sz = static_cast<size_t>(row_bytes);
  for (int row = 0; row < backup.rect.height; ++row) {
    uint8_t* dst_row =
        frame.data +
        static_cast<size_t>(backup.rect.y + row) *
            static_cast<size_t>(frame.stride) +
        static_cast<size_t>(backup.rect.x) * 4u;
    std::memcpy(dst_row,
                backup.pixels.data() + static_cast<size_t>(row) * row_bytes_sz,
                row_bytes_sz);
  }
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

// Converts a rectangular region of BGRA8 (aligned outward to 2x2 I420 chroma
// blocks) to BT.601 limited-range I420, matching libyuv::ARGBToI420 /
// libyuv::I420ToABGR used by libwebrtc and FlutterVideoRenderer because
// RTCVideoFrame::Create does not tag BT.709 VUI.
inline void BgraToI420Rect(const ConstBgraFrameView& src,
                           const PixelRect& dirty_rect,
                           const I420PlaneViews& dst) {
  if (!src.data || !dst.y || !dst.u || !dst.v || src.width <= 0 ||
      src.height <= 0 || dirty_rect.empty()) {
    return;
  }
  const int64_t uv_min_stride = (static_cast<int64_t>(src.width) + 1) / 2;
  if (static_cast<int64_t>(src.stride) < static_cast<int64_t>(src.width) * 4 ||
      static_cast<int64_t>(dst.y_stride) < static_cast<int64_t>(src.width) ||
      static_cast<int64_t>(dst.u_stride) < uv_min_stride ||
      static_cast<int64_t>(dst.v_stride) < uv_min_stride) {
    return;
  }

  const int64_t rect_end_x =
      static_cast<int64_t>(dirty_rect.x) + static_cast<int64_t>(dirty_rect.width);
  const int64_t rect_end_y = static_cast<int64_t>(dirty_rect.y) +
                             static_cast<int64_t>(dirty_rect.height);
  int x0 = (dirty_rect.x > 0) ? dirty_rect.x : 0;
  int y0 = (dirty_rect.y > 0) ? dirty_rect.y : 0;
  int x1 = static_cast<int>(
      (rect_end_x < static_cast<int64_t>(src.width)) ? rect_end_x : src.width);
  int y1 = static_cast<int>(
      (rect_end_y < static_cast<int64_t>(src.height)) ? rect_end_y
                                                      : src.height);
  if (x0 >= x1 || y0 >= y1) {
    return;
  }

  // Expand to full 2x2 chroma-block boundaries clamped to frame bounds.
  x0 &= ~1;
  y0 &= ~1;
  if ((x1 & 1) != 0 && x1 < src.width) {
    ++x1;
  }
  if ((y1 & 1) != 0 && y1 < src.height) {
    ++y1;
  }

  const int even_x1 = x1 & ~1;
  for (int y = y0; y < y1; y += 2) {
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

    for (int x = x0; x < even_x1; x += 2) {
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

    if (even_x1 < x1) {
      const size_t o = static_cast<size_t>(even_x1) * 4u;
      const int b0 = row0[o + 0];
      const int g0 = row0[o + 1];
      const int r0 = row0[o + 2];
      const int b1 = row1[o + 0];
      const int g1 = row1[o + 1];
      const int r1 = row1[o + 2];

      y_out0[even_x1] = RgbToBt601Y(r0, g0, b0);
      if (y_out1) {
        y_out1[even_x1] = RgbToBt601Y(r1, g1, b1);
      }
      const int r_avg = (r0 + r1 + 1) >> 1;
      const int g_avg = (g0 + g1 + 1) >> 1;
      const int b_avg = (b0 + b1 + 1) >> 1;
      const int uv_col = even_x1 >> 1;
      u_out[uv_col] = RgbToBt601U(r_avg, g_avg, b_avg);
      v_out[uv_col] = RgbToBt601V(r_avg, g_avg, b_avg);
    }
  }
}

inline void BgraToI420(const ConstBgraFrameView& src,
                       const I420PlaneViews& dst) {
  BgraToI420Rect(src, PixelRect{0, 0, src.width, src.height}, dst);
}

}  // namespace hdr_capture
}  // namespace flutter_webrtc_plugin

#endif  // FLSPEAK_WINDOWS_RUNNER_SCREEN_AUDIO_HDR_SCREEN_CAPTURE_MATH_H_

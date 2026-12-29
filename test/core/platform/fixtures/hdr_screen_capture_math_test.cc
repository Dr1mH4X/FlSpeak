#include "hdr_screen_capture_math.h"

#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <limits>
#include <string>
#include <vector>

namespace {

using namespace flutter_webrtc_plugin::hdr_capture;

int g_failures = 0;

void Check(bool cond, const char* expr, int line) {
  if (!cond) {
    std::fprintf(stderr, "FAIL line %d: %s\n", line, expr);
    ++g_failures;
  }
}

#define EXPECT_TRUE(expr) Check((expr), #expr, __LINE__)
#define EXPECT_EQ(a, b) Check(((a) == (b)), #a " == " #b, __LINE__)
#define EXPECT_NEAR(a, b, tol)                                                 \
  Check((std::fabs(static_cast<double>(a) - static_cast<double>(b)) <= (tol)), \
        #a " ~= " #b, __LINE__)

void TestColorSpaceClassification() {
  EXPECT_EQ(ClassifyDxgiColorSpace(kDxgiColorSpaceRgbFullG2084NoneP2020),
            DisplayColorMode::kHdr);
  EXPECT_EQ(ClassifyDxgiColorSpace(kDxgiColorSpaceRgbFullG10NoneP709),
            DisplayColorMode::kWcgSdr);
  EXPECT_EQ(ClassifyDxgiColorSpace(kDxgiColorSpaceRgbFullG22NoneP709),
            DisplayColorMode::kSdr);
  EXPECT_EQ(ClassifyDxgiColorSpace(99), DisplayColorMode::kSdr);
}

void TestInvSdrWhiteScale() {
  // Standard HDR white levels (1000 == 80 nits, 3000 == 240 nits, 6000 == 480 nits).
  EXPECT_NEAR(ComputeInvSdrWhiteScale(DisplayColorMode::kHdr, 1000), 1.0f,
              1e-6);
  EXPECT_NEAR(ComputeInvSdrWhiteScale(DisplayColorMode::kHdr, 2500), 0.4f,
              1e-6);
  EXPECT_NEAR(ComputeInvSdrWhiteScale(DisplayColorMode::kHdr, 3000),
              1.0f / 3.0f, 1e-6);
  EXPECT_NEAR(ComputeInvSdrWhiteScale(DisplayColorMode::kHdr, 6000),
              1.0f / 6.0f, 1e-6);

  // Missing or implausibly tiny driver value falls back safely to 80 nits (1.0).
  EXPECT_NEAR(ComputeInvSdrWhiteScale(DisplayColorMode::kHdr, 0), 1.0f, 1e-6);
  EXPECT_NEAR(ComputeInvSdrWhiteScale(DisplayColorMode::kHdr, 10), 1.0f, 1e-6);

  // Windows 11 ACM/WCG SDR and classic SDR must NEVER divide by SDR white level.
  EXPECT_NEAR(ComputeInvSdrWhiteScale(DisplayColorMode::kWcgSdr, 3000), 1.0f,
              1e-6);
  EXPECT_NEAR(ComputeInvSdrWhiteScale(DisplayColorMode::kSdr, 3000), 1.0f,
              1e-6);
}

void TestLinearToSrgbAndNormalization() {
  EXPECT_NEAR(LinearToSrgb(0.0f), 0.0f, 1e-6);
  EXPECT_NEAR(LinearToSrgb(1.0f), 1.0f, 1e-6);
  EXPECT_NEAR(LinearToSrgb(-0.5f), 0.0f, 1e-6);
  EXPECT_NEAR(LinearToSrgb(std::numeric_limits<float>::quiet_NaN()), 0.0f,
              1e-6);
  EXPECT_NEAR(LinearToSrgb(-std::numeric_limits<float>::infinity()), 0.0f,
              1e-6);
  EXPECT_NEAR(LinearToSrgb(std::numeric_limits<float>::infinity()), 1.0f, 1e-6);

  // Toe continuity at 0.0031308.
  EXPECT_NEAR(LinearToSrgb(0.0031308f), 0.0404499f, 1e-4);
  EXPECT_NEAR(LinearToSrgb(0.0031309f), 0.0404506f, 1e-4);

  // 240-nit SDR white in scRGB is 3.0; dividing by 3.0 restores sRGB 255 white,
  // and 50% sRGB gray (~0.214 linear -> 0.642 scRGB) restores ~128 instead of
  // blowing out to ~210.
  const float inv = ComputeInvSdrWhiteScale(DisplayColorMode::kHdr, 3000);
  uint8_t b = 0, g = 0, r = 0;
  NormalizeLinearRgbToSrgb8(3.0f, 3.0f, 3.0f, inv, &b, &g, &r);
  EXPECT_EQ(r, 255);
  EXPECT_EQ(g, 255);
  EXPECT_EQ(b, 255);

  NormalizeLinearRgbToSrgb8(0.214041f * 3.0f, 0.214041f * 3.0f,
                            0.214041f * 3.0f, inv, &b, &g, &r);
  EXPECT_NEAR(r, 128, 1);
  EXPECT_NEAR(g, 128, 1);
  EXPECT_NEAR(b, 128, 1);

  // Super-white HDR highlights clamp cleanly to 255; negative/NaN clamp to 0.
  NormalizeLinearRgbToSrgb8(12.5f, -0.3f,
                            std::numeric_limits<float>::quiet_NaN(), inv, &b,
                            &g, &r);
  EXPECT_EQ(r, 255);
  EXPECT_EQ(g, 0);
  EXPECT_EQ(b, 0);
}

void TestClampCaptureFps() {
  EXPECT_NEAR(ClampCaptureFps(0.0), 30.0, 1e-6);
  EXPECT_NEAR(ClampCaptureFps(-10.0), 30.0, 1e-6);
  EXPECT_NEAR(ClampCaptureFps(std::numeric_limits<double>::quiet_NaN()), 30.0,
              1e-6);
  EXPECT_NEAR(ClampCaptureFps(0.25), 1.0, 1e-6);
  EXPECT_NEAR(ClampCaptureFps(30.0), 30.0, 1e-6);
  EXPECT_NEAR(ClampCaptureFps(60.0), 60.0, 1e-6);
  EXPECT_NEAR(ClampCaptureFps(144.0), 60.0, 1e-6);
}

void TestRotationMapping() {
  constexpr int kSrcW = 4;
  constexpr int kSrcH = 2;

  const DisplayRotation rotations[] = {
      DisplayRotation::kRotate0,
      DisplayRotation::kRotate90,
      DisplayRotation::kRotate180,
      DisplayRotation::kRotate270,
  };

  for (DisplayRotation rot : rotations) {
    int out_w = 0;
    int out_h = 0;
    RotatedOutputDimensions(kSrcW, kSrcH, rot, &out_w, &out_h);
    if (rot == DisplayRotation::kRotate90 ||
        rot == DisplayRotation::kRotate270) {
      EXPECT_EQ(out_w, kSrcH);
      EXPECT_EQ(out_h, kSrcW);
    } else {
      EXPECT_EQ(out_w, kSrcW);
      EXPECT_EQ(out_h, kSrcH);
    }

    // Verify bijective mapping over all source pixels.
    std::vector<int> visits(static_cast<size_t>(kSrcW * kSrcH), 0);
    for (int dy = 0; dy < out_h; ++dy) {
      for (int dx = 0; dx < out_w; ++dx) {
        int sx = -1;
        int sy = -1;
        MapRotatedPixelToSource(dx, dy, kSrcW, kSrcH, rot, &sx, &sy);
        EXPECT_TRUE(sx >= 0 && sx < kSrcW);
        EXPECT_TRUE(sy >= 0 && sy < kSrcH);
        visits[static_cast<size_t>(sy * kSrcW + sx)] += 1;
      }
    }
    for (int count : visits) {
      EXPECT_EQ(count, 1);
    }
  }

  // Verify exact top-left corner mapping for clockwise 90, 180, 270.
  int sx = 0, sy = 0;
  MapRotatedPixelToSource(0, 0, kSrcW, kSrcH, DisplayRotation::kRotate90, &sx,
                          &sy);
  EXPECT_EQ(sx, 0);
  EXPECT_EQ(sy, kSrcH - 1);

  MapRotatedPixelToSource(0, 0, kSrcW, kSrcH, DisplayRotation::kRotate180, &sx,
                          &sy);
  EXPECT_EQ(sx, kSrcW - 1);
  EXPECT_EQ(sy, kSrcH - 1);

  MapRotatedPixelToSource(0, 0, kSrcW, kSrcH, DisplayRotation::kRotate270, &sx,
                          &sy);
  EXPECT_EQ(sx, kSrcW - 1);
  EXPECT_EQ(sy, 0);
}

void TestScreenSourceIdResolution() {
  int64_t parsed = -1;
  EXPECT_TRUE(ParseScreenSourceId("0", &parsed));
  EXPECT_EQ(parsed, 0);
  EXPECT_TRUE(ParseScreenSourceId("2", &parsed));
  EXPECT_EQ(parsed, 2);
  EXPECT_TRUE(!ParseScreenSourceId("", &parsed));
  EXPECT_TRUE(!ParseScreenSourceId("-1", &parsed));
  EXPECT_TRUE(!ParseScreenSourceId("1abc", &parsed));
  EXPECT_TRUE(!ParseScreenSourceId(" 0", &parsed));

  // Non-contiguous GDI display indices (e.g. DISPLAY2 disabled) plus one DXGI
  // output missing from GDI.
  const std::vector<GdiDisplayEntry> gdi = {
      {0, L"\\\\.\\DISPLAY1"},
      {2, L"\\\\.\\DISPLAY3"},
  };
  const std::vector<std::wstring> dxgi = {
      L"\\\\.\\DISPLAY3",
      L"\\\\.\\DISPLAY1",
      L"\\\\.\\DISPLAY_EXTRA",
  };

  std::wstring resolved;
  EXPECT_TRUE(ResolveScreenIdToDeviceName(0, gdi, dxgi, &resolved));
  EXPECT_EQ(resolved, std::wstring(L"\\\\.\\DISPLAY1"));

  EXPECT_TRUE(ResolveScreenIdToDeviceName(2, gdi, dxgi, &resolved));
  EXPECT_EQ(resolved, std::wstring(L"\\\\.\\DISPLAY3"));

  EXPECT_TRUE(ResolveScreenIdToDeviceName(3, gdi, dxgi, &resolved));
  EXPECT_EQ(resolved, std::wstring(L"\\\\.\\DISPLAY_EXTRA"));

  EXPECT_TRUE(!ResolveScreenIdToDeviceName(1, gdi, dxgi, &resolved));
  EXPECT_TRUE(!ResolveScreenIdToDeviceName(-1, gdi, dxgi, &resolved));
}

void TestCursorCompositingAndRestore() {
  constexpr int kW = 6;
  constexpr int kH = 4;
  constexpr int kStride = kW * 4;
  std::vector<uint8_t> frame(static_cast<size_t>(kH * kStride));
  for (int y = 0; y < kH; ++y) {
    for (int x = 0; x < kW; ++x) {
      const size_t idx = static_cast<size_t>(y * kStride + x * 4);
      frame[idx + 0] = static_cast<uint8_t>(20 + x * 10);
      frame[idx + 1] = static_cast<uint8_t>(40 + y * 20);
      frame[idx + 2] = static_cast<uint8_t>(100 + x * 5);
      frame[idx + 3] = 255;
    }
  }
  const std::vector<uint8_t> original = frame;
  const BgraFrameView frame_view{frame.data(), kStride, kW, kH};

  // 1. Monochrome 4x1 cursor covering all 4 (AND, XOR) truth-table combinations:
  // x=0: (0,0)=black, x=1: (0,1)=white, x=2: (1,0)=transparent, x=3: (1,1)=invert.
  const uint8_t mono_shape[2] = {
      0x30u,  // AND bits: 0, 0, 1, 1
      0x50u,  // XOR bits: 0, 1, 0, 1
  };
  CursorBackup backup;
  CompositeCursorOntoBgra(
      frame_view, 1, 1,
      CursorShapeView{PointerShapeType::kMonochrome, 4, 2, 1, mono_shape,
                      sizeof(mono_shape)},
      &backup);
  const size_t row1 = static_cast<size_t>(1 * kStride);
  // (1,1) -> black
  EXPECT_EQ(frame[row1 + 1 * 4 + 0], 0);
  EXPECT_EQ(frame[row1 + 1 * 4 + 1], 0);
  EXPECT_EQ(frame[row1 + 1 * 4 + 2], 0);
  // (2,1) -> white
  EXPECT_EQ(frame[row1 + 2 * 4 + 0], 255);
  EXPECT_EQ(frame[row1 + 2 * 4 + 1], 255);
  EXPECT_EQ(frame[row1 + 2 * 4 + 2], 255);
  // (3,1) -> unchanged
  EXPECT_EQ(frame[row1 + 3 * 4 + 0], original[row1 + 3 * 4 + 0]);
  EXPECT_EQ(frame[row1 + 3 * 4 + 1], original[row1 + 3 * 4 + 1]);
  EXPECT_EQ(frame[row1 + 3 * 4 + 2], original[row1 + 3 * 4 + 2]);
  // (4,1) -> inverted
  EXPECT_EQ(frame[row1 + 4 * 4 + 0],
            static_cast<uint8_t>(original[row1 + 4 * 4 + 0] ^ 0xFFu));
  EXPECT_EQ(frame[row1 + 4 * 4 + 1],
            static_cast<uint8_t>(original[row1 + 4 * 4 + 1] ^ 0xFFu));
  EXPECT_EQ(frame[row1 + 4 * 4 + 2],
            static_cast<uint8_t>(original[row1 + 4 * 4 + 2] ^ 0xFFu));

  RestoreCursorBackup(frame_view, backup);
  EXPECT_EQ(frame, original);

  // 2. Color cursor with negative top-left (partial clip) and alpha blending.
  const uint8_t color_shape[8] = {
      10, 20, 30, 255,   // clipped off-screen at x=-1
      200, 100, 50, 128, // blended at (0, 0)
  };
  CompositeCursorOntoBgra(
      frame_view, -1, 0,
      CursorShapeView{PointerShapeType::kColor, 2, 1, 8, color_shape,
                      sizeof(color_shape)},
      &backup);
  EXPECT_EQ(backup.rect.x, 0);
  EXPECT_EQ(backup.rect.y, 0);
  EXPECT_EQ(backup.rect.width, 1);
  EXPECT_EQ(backup.rect.height, 1);
  // (200 * 128 + 20 * 127 + 127) / 255 == 110
  EXPECT_EQ(frame[0], 110);
  RestoreCursorBackup(frame_view, backup);
  EXPECT_EQ(frame, original);

  // 3. Masked-color cursor: alpha==0 replaces, alpha==0xFF XORs.
  const uint8_t masked_shape[8] = {
      5, 6, 7, 0x00u,
      0xFFu, 0x00u, 0x0Fu, 0xFFu,
  };
  CompositeCursorOntoBgra(
      frame_view, 0, 0,
      CursorShapeView{PointerShapeType::kMaskedColor, 2, 1, 8, masked_shape,
                      sizeof(masked_shape)},
      &backup);
  EXPECT_EQ(frame[0], 5);
  EXPECT_EQ(frame[1], 6);
  EXPECT_EQ(frame[2], 7);
  EXPECT_EQ(frame[4], static_cast<uint8_t>(original[4] ^ 0xFFu));
  EXPECT_EQ(frame[5], original[5]);
  EXPECT_EQ(frame[6], static_cast<uint8_t>(original[6] ^ 0x0Fu));
  RestoreCursorBackup(frame_view, backup);
  EXPECT_EQ(frame, original);

  // 4. Truncated shape buffer safely no-ops without modifying frame.
  CompositeCursorOntoBgra(
      frame_view, 0, 0,
      CursorShapeView{PointerShapeType::kColor, 2, 2, 8, color_shape, 4},
      &backup);
  EXPECT_TRUE(backup.empty());
  EXPECT_EQ(frame, original);
}

void TestBgraToI420PrimariesAndOddDimensions() {
  struct Case {
    uint8_t r;
    uint8_t g;
    uint8_t b;
    uint8_t expected_y;
    uint8_t expected_u;
    uint8_t expected_v;
  };
  const Case cases[] = {
      {0, 0, 0, 16, 128, 128},
      {255, 255, 255, 235, 128, 128},
      {255, 0, 0, 82, 90, 240},
      {0, 255, 0, 144, 54, 34},
      {0, 0, 255, 41, 240, 110},
  };

  for (const auto& c : cases) {
    // 2x2 solid patch with padded stride (16 bytes instead of 8).
    uint8_t bgra[32] = {};
    for (int y = 0; y < 2; ++y) {
      for (int x = 0; x < 2; ++x) {
        uint8_t* p = bgra + y * 16 + x * 4;
        p[0] = c.b;
        p[1] = c.g;
        p[2] = c.r;
        p[3] = 255;
      }
    }
    uint8_t y_plane[4] = {};
    uint8_t u_plane[1] = {};
    uint8_t v_plane[1] = {};
    BgraToI420(ConstBgraFrameView{bgra, 16, 2, 2},
               I420PlaneViews{y_plane, 2, u_plane, 1, v_plane, 1});
    for (int i = 0; i < 4; ++i) {
      EXPECT_EQ(y_plane[i], c.expected_y);
    }
    EXPECT_EQ(u_plane[0], c.expected_u);
    EXPECT_EQ(v_plane[0], c.expected_v);
  }

  // Odd dimensions (5x3) with padded BGRA row stride must produce valid I420
  // chroma planes ((5+1)/2 = 3, (3+1)/2 = 2) with zero OOB reads/writes.
  constexpr int kOddW = 5;
  constexpr int kOddH = 3;
  constexpr int kOddStride = 28;
  std::vector<uint8_t> odd_bgra(static_cast<size_t>(kOddH * kOddStride), 0);
  for (int y = 0; y < kOddH; ++y) {
    for (int x = 0; x < kOddW; ++x) {
      uint8_t* p = odd_bgra.data() + y * kOddStride + x * 4;
      p[0] = 255;  // B
      p[1] = 255;  // G
      p[2] = 255;  // R
      p[3] = 255;
    }
  }
  std::vector<uint8_t> y_plane(static_cast<size_t>(kOddW * kOddH), 0);
  std::vector<uint8_t> u_plane(6, 0);
  std::vector<uint8_t> v_plane(6, 0);
  BgraToI420(ConstBgraFrameView{odd_bgra.data(), kOddStride, kOddW, kOddH},
             I420PlaneViews{y_plane.data(), kOddW, u_plane.data(), 3,
                            v_plane.data(), 3});
  for (uint8_t yv : y_plane) {
    EXPECT_EQ(yv, 235);
  }
  for (uint8_t uv : u_plane) {
    EXPECT_EQ(uv, 128);
  }
  for (uint8_t vv : v_plane) {
    EXPECT_EQ(vv, 128);
  }

  // Round-trip BT.601 limited-range RGB -> I420 -> RGB accuracy check across
  // 125 uniform solid colors.
  const uint8_t levels[5] = {0, 64, 128, 192, 255};
  for (uint8_t r : levels) {
    for (uint8_t g : levels) {
      for (uint8_t b : levels) {
        uint8_t bgra[16] = {};
        for (int i = 0; i < 4; ++i) {
          bgra[i * 4 + 0] = b;
          bgra[i * 4 + 1] = g;
          bgra[i * 4 + 2] = r;
          bgra[i * 4 + 3] = 255;
        }
        uint8_t y_p[4] = {};
        uint8_t u_p[1] = {};
        uint8_t v_p[1] = {};
        BgraToI420(ConstBgraFrameView{bgra, 8, 2, 2},
                   I420PlaneViews{y_p, 2, u_p, 1, v_p, 1});

        const double y_f = static_cast<double>(y_p[0]) - 16.0;
        const double u_f = static_cast<double>(u_p[0]) - 128.0;
        const double v_f = static_cast<double>(v_p[0]) - 128.0;
        const double dec_r = 1.164383 * y_f + 1.596027 * v_f;
        const double dec_g = 1.164383 * y_f - 0.391762 * u_f - 0.812968 * v_f;
        const double dec_b = 1.164383 * y_f + 2.017232 * u_f;
        EXPECT_NEAR(dec_r, r, 3.0);
        EXPECT_NEAR(dec_g, g, 3.0);
        EXPECT_NEAR(dec_b, b, 3.0);
      }
    }
  }
}

void TestIncrementalCursorI420RectMatchesFullFrame() {
  // Odd-sized frame (9x7) with gradient background to verify 2x2 block
  // alignment when erasing old cursor and drawing new cursor at odd coordinates.
  constexpr int kW = 9;
  constexpr int kH = 7;
  constexpr int kStride = kW * 4;
  constexpr int kUvW = (kW + 1) / 2;
  constexpr int kUvH = (kH + 1) / 2;

  std::vector<uint8_t> bgra(static_cast<size_t>(kH * kStride));
  for (int y = 0; y < kH; ++y) {
    for (int x = 0; x < kW; ++x) {
      const size_t idx = static_cast<size_t>(y * kStride + x * 4);
      bgra[idx + 0] = static_cast<uint8_t>(x * 25);
      bgra[idx + 1] = static_cast<uint8_t>(y * 30);
      bgra[idx + 2] = static_cast<uint8_t>(50 + (x + y) * 10);
      bgra[idx + 3] = 255;
    }
  }

  const uint8_t cursor_pixels[16] = {
      0,   255, 0,   255, 255, 0,   0,   255,
      0,   0,   255, 255, 255, 255, 255, 192,
  };
  const CursorShapeView cursor{PointerShapeType::kColor, 2, 2, 8, cursor_pixels,
                               sizeof(cursor_pixels)};
  const BgraFrameView mut_view{bgra.data(), kStride, kW, kH};
  const ConstBgraFrameView const_view{bgra.data(), kStride, kW, kH};

  std::vector<uint8_t> inc_y(static_cast<size_t>(kW * kH));
  std::vector<uint8_t> inc_u(static_cast<size_t>(kUvW * kUvH));
  std::vector<uint8_t> inc_v(static_cast<size_t>(kUvW * kUvH));
  const I420PlaneViews inc_planes{inc_y.data(), kW, inc_u.data(), kUvW,
                                  inc_v.data(), kUvW};

  // Frame 1: cursor at (1, 1) -> full-frame convert then restore clean bgra.
  CursorBackup backup1;
  CompositeCursorOntoBgra(mut_view, 1, 1, cursor, &backup1);
  BgraToI420(const_view, inc_planes);
  RestoreCursorBackup(mut_view, backup1);

  // Frame 2: cursor moves to (7, 5) (touching odd right/bottom edges) via
  // incremental BgraToI420Rect erase + redraw.
  BgraToI420Rect(const_view, backup1.rect, inc_planes);
  CursorBackup backup2;
  CompositeCursorOntoBgra(mut_view, 7, 5, cursor, &backup2);
  BgraToI420Rect(const_view, backup2.rect, inc_planes);
  RestoreCursorBackup(mut_view, backup2);

  // Reference: full-frame conversion with cursor directly at (7, 5).
  std::vector<uint8_t> ref_y(static_cast<size_t>(kW * kH));
  std::vector<uint8_t> ref_u(static_cast<size_t>(kUvW * kUvH));
  std::vector<uint8_t> ref_v(static_cast<size_t>(kUvW * kUvH));
  const I420PlaneViews ref_planes{ref_y.data(), kW, ref_u.data(), kUvW,
                                  ref_v.data(), kUvW};
  CursorBackup ref_backup;
  CompositeCursorOntoBgra(mut_view, 7, 5, cursor, &ref_backup);
  BgraToI420(const_view, ref_planes);
  RestoreCursorBackup(mut_view, ref_backup);

  EXPECT_EQ(inc_y, ref_y);
  EXPECT_EQ(inc_u, ref_u);
  EXPECT_EQ(inc_v, ref_v);
}

void TestOverflowAndBoundsGuards() {
  uint8_t pixel[16] = {10, 20, 30, 255, 40, 50, 60, 255,
                       70, 80, 90, 255, 100, 110, 120, 255};
  const std::vector<uint8_t> original(pixel, pixel + sizeof(pixel));
  const BgraFrameView frame{pixel, 8, 2, 2};
  CursorBackup backup;

  // Signed int overflow attempt in shape.width * 4 (0x40000001 * 4 == 4 in 32-bit).
  const uint8_t tiny_shape[4] = {1, 2, 3, 255};
  CompositeCursorOntoBgra(
      frame, 0, 0,
      CursorShapeView{PointerShapeType::kColor, 0x40000001, 1, 4, tiny_shape,
                      sizeof(tiny_shape)},
      &backup);
  EXPECT_TRUE(backup.empty());
  EXPECT_TRUE(std::vector<uint8_t>(pixel, pixel + sizeof(pixel)) == original);

  // Signed int overflow attempt in cursor_x + shape.width near INT_MAX.
  CompositeCursorOntoBgra(
      frame, std::numeric_limits<int>::max() - 1, 0,
      CursorShapeView{PointerShapeType::kColor, 4, 1, 16, pixel, sizeof(pixel)},
      &backup);
  EXPECT_TRUE(backup.empty());
  EXPECT_TRUE(std::vector<uint8_t>(pixel, pixel + sizeof(pixel)) == original);

  // Malformed backup out of bounds must safely no-op.
  CursorBackup bad_backup;
  bad_backup.rect = PixelRect{1, 1, 4, 4};
  bad_backup.pixels.assign(64, 0xAAu);
  RestoreCursorBackup(frame, bad_backup);
  EXPECT_TRUE(std::vector<uint8_t>(pixel, pixel + sizeof(pixel)) == original);

  // Negative/insufficient strides and INT_MAX dirty rect must safely no-op.
  uint8_t y_p[4] = {1, 2, 3, 4};
  uint8_t u_p[1] = {5};
  uint8_t v_p[1] = {6};
  BgraToI420Rect(ConstBgraFrameView{pixel, -8, 2, 2}, PixelRect{0, 0, 2, 2},
                 I420PlaneViews{y_p, 2, u_p, 1, v_p, 1});
  EXPECT_EQ(y_p[0], 1);
  BgraToI420Rect(ConstBgraFrameView{pixel, 8, 2, 2},
                 PixelRect{std::numeric_limits<int>::max(), 0, 2, 2},
                 I420PlaneViews{y_p, 2, u_p, 1, v_p, 1});
  EXPECT_EQ(y_p[0], 1);
}

}  // namespace

int main() {
  TestColorSpaceClassification();
  TestInvSdrWhiteScale();
  TestLinearToSrgbAndNormalization();
  TestClampCaptureFps();
  TestRotationMapping();
  TestScreenSourceIdResolution();
  TestCursorCompositingAndRestore();
  TestBgraToI420PrimariesAndOddDimensions();
  TestIncrementalCursorI420RectMatchesFullFrame();
  TestOverflowAndBoundsGuards();

  if (g_failures != 0) {
    std::fprintf(stderr, "TOTAL FAILURES: %d\n", g_failures);
    return 1;
  }
  std::printf("ALL_TESTS_PASSED\n");
  return 0;
}

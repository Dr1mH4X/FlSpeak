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

  // Missing, implausibly tiny, or implausibly huge driver value falls back
  // safely to 80 nits (1.0).
  EXPECT_NEAR(ComputeInvSdrWhiteScale(DisplayColorMode::kHdr, 0), 1.0f, 1e-6);
  EXPECT_NEAR(ComputeInvSdrWhiteScale(DisplayColorMode::kHdr, 10), 1.0f, 1e-6);
  EXPECT_NEAR(ComputeInvSdrWhiteScale(DisplayColorMode::kHdr,
                                      kMaxValidSdrWhiteLevel + 1),
              1.0f, 1e-6);
  EXPECT_NEAR(ComputeInvSdrWhiteScale(DisplayColorMode::kHdr,
                                      kMaxValidSdrWhiteLevel),
              1000.0f / static_cast<float>(kMaxValidSdrWhiteLevel), 1e-6);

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

void TestClampWgcFrameDimensions() {
  int w = 0;
  int h = 0;
  EXPECT_TRUE(ClampWgcFrameDimensions(2560, 1440, 2560, 1440, &w, &h));
  EXPECT_EQ(w, 2560);
  EXPECT_EQ(h, 1440);

  // Mid-resize shrink: ContentSize is smaller than the backing texture.
  EXPECT_TRUE(ClampWgcFrameDimensions(1920, 1080, 2560, 1440, &w, &h));
  EXPECT_EQ(w, 1920);
  EXPECT_EQ(h, 1080);

  // Mid-resize grow: ContentSize exceeds the old pool texture before Recreate.
  EXPECT_TRUE(ClampWgcFrameDimensions(3840, 2160, 2560, 1440, &w, &h));
  EXPECT_EQ(w, 2560);
  EXPECT_EQ(h, 1440);

  // Mixed orientation transition (landscape -> portrait before Recreate).
  EXPECT_TRUE(ClampWgcFrameDimensions(1440, 2560, 2560, 1440, &w, &h));
  EXPECT_EQ(w, 1440);
  EXPECT_EQ(h, 1440);

  // Invalid dimensions or null outputs are rejected cleanly.
  EXPECT_TRUE(!ClampWgcFrameDimensions(0, 1080, 1920, 1080, &w, &h));
  EXPECT_TRUE(!ClampWgcFrameDimensions(1920, -1, 1920, 1080, &w, &h));
  EXPECT_TRUE(!ClampWgcFrameDimensions(1920, 1080, 0, 1080, &w, &h));
  EXPECT_TRUE(!ClampWgcFrameDimensions(1920, 1080, 1920, 0, &w, &h));
  EXPECT_TRUE(!ClampWgcFrameDimensions(1920, 1080, 1920, 1080, nullptr, &h));
  EXPECT_TRUE(!ClampWgcFrameDimensions(1920, 1080, 1920, 1080, &w, nullptr));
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
  EXPECT_TRUE(!ParseScreenSourceId("0", nullptr));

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
  EXPECT_TRUE(!ResolveScreenIdToDeviceName(0, gdi, dxgi, nullptr));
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

void TestStrideAndNullBoundsGuards() {
  const uint8_t pixel[16] = {10, 20, 30, 255, 40, 50, 60, 255,
                             70, 80, 90, 255, 100, 110, 120, 255};
  uint8_t y_p[4] = {1, 2, 3, 4};
  uint8_t u_p[1] = {5};
  uint8_t v_p[1] = {6};

  // Negative/insufficient BGRA and I420 strides must safely no-op.
  BgraToI420(ConstBgraFrameView{pixel, -8, 2, 2},
             I420PlaneViews{y_p, 2, u_p, 1, v_p, 1});
  EXPECT_EQ(y_p[0], 1);

  BgraToI420(ConstBgraFrameView{pixel, 4, 2, 2},
             I420PlaneViews{y_p, 2, u_p, 1, v_p, 1});
  EXPECT_EQ(y_p[0], 1);

  BgraToI420(ConstBgraFrameView{pixel, 8, 2, 2},
             I420PlaneViews{y_p, 1, u_p, 1, v_p, 1});
  EXPECT_EQ(y_p[0], 1);

  BgraToI420(ConstBgraFrameView{nullptr, 8, 2, 2},
             I420PlaneViews{y_p, 2, u_p, 1, v_p, 1});
  EXPECT_EQ(y_p[0], 1);

  // 32-bit width*4 overflow guard in stride validation.
  BgraToI420(ConstBgraFrameView{pixel, 8, 0x40000002, 2},
             I420PlaneViews{y_p, 0x40000002, u_p, 0x20000001, v_p, 0x20000001});
  EXPECT_EQ(y_p[0], 1);
}

}  // namespace

int main() {
  TestColorSpaceClassification();
  TestInvSdrWhiteScale();
  TestLinearToSrgbAndNormalization();
  TestClampCaptureFps();
  TestClampWgcFrameDimensions();
  TestScreenSourceIdResolution();
  TestBgraToI420PrimariesAndOddDimensions();
  TestStrideAndNullBoundsGuards();

  if (g_failures != 0) {
    std::fprintf(stderr, "TOTAL FAILURES: %d\n", g_failures);
    return 1;
  }
  std::printf("ALL_TESTS_PASSED\n");
  return 0;
}

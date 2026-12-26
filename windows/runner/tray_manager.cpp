// Adapted from FlClash plugins/tray (be84736, MIT): windows/tray_plugin.cpp. See assets/THIRD_PARTY_NOTICES.txt.

#include "tray_manager.h"

#include <shellapi.h>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cwchar>
#include <iterator>
#include <utility>
#include <vector>

namespace flspeak {

namespace {

constexpr UINT kTrayIconId = 1;
constexpr UINT kTrayCallbackMessage = WM_APP + 0x42;
constexpr UINT kTrayMenuCommandBase = 0x5000;
constexpr UINT_PTR kRestoreTimerId = 0x54524159;  // "TRAY"
constexpr UINT kRestoreIntervalMilliseconds = 2000;
constexpr DWORD kFirstBuildWithPreferredAppModeOrdinal = 18362;

constexpr wchar_t kPersonalizeRegKey[] =
    L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize";
constexpr wchar_t kSystemUsesLightThemeValue[] = L"SystemUsesLightTheme";

using RtlGetVersionFn = LONG(WINAPI*)(OSVERSIONINFOW*);

TrayIconState ParseTrayIconState(const std::string& state_id) {
  if (state_id == "online") return TrayIconState::kOnline;
  if (state_id == "muted") return TrayIconState::kMuted;
  if (state_id == "deafened") return TrayIconState::kDeafened;
  if (state_id == "away") return TrayIconState::kAway;
  return TrayIconState::kDisconnected;
}

std::wstring Utf8ToWide(const std::string& utf8) {
  if (utf8.empty()) {
    return {};
  }
  const int required = ::MultiByteToWideChar(
      CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()), nullptr, 0);
  if (required <= 0) {
    return {};
  }
  std::wstring wide(static_cast<size_t>(required), L'\0');
  ::MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()),
                        wide.data(), required);
  return wide;
}

bool IsPreferredAppModeSupported() {
  const HMODULE ntdll = ::GetModuleHandleW(L"ntdll.dll");
  const auto rtl_get_version =
      ntdll == nullptr ? nullptr
                       : reinterpret_cast<RtlGetVersionFn>(
                             ::GetProcAddress(ntdll, "RtlGetVersion"));
  if (rtl_get_version == nullptr) {
    return false;
  }
  OSVERSIONINFOW info{};
  info.dwOSVersionInfoSize = sizeof(info);
  return rtl_get_version(&info) == 0 &&
         info.dwBuildNumber >= kFirstBuildWithPreferredAppModeOrdinal;
}

bool IsColorSetChange(UINT message, LPARAM lparam) {
  return message == WM_SETTINGCHANGE && lparam != 0 &&
         ::lstrcmpW(reinterpret_cast<LPCWSTR>(lparam), L"ImmersiveColorSet") ==
             0;
}

bool QuerySystemUsesLightTheme() {
  DWORD value = 0;
  DWORD size = sizeof(value);
  const LSTATUS status = ::RegGetValueW(
      HKEY_CURRENT_USER, kPersonalizeRegKey, kSystemUsesLightThemeValue,
      RRF_RT_REG_DWORD, nullptr, &value, &size);
  return status == ERROR_SUCCESS && value != 0;
}

int ResolveTrayIconSize(HWND hwnd, UINT dpi_override = 0) {
  UINT dpi =
      dpi_override != 0 ? dpi_override : (hwnd != nullptr ? ::GetDpiForWindow(hwnd) : 0);
  if (dpi == 0) {
    dpi = USER_DEFAULT_SCREEN_DPI;
  }
  int size = ::GetSystemMetricsForDpi(SM_CXSMICON, dpi);
  if (size <= 0) {
    size = ::GetSystemMetrics(SM_CXSMICON);
  }
  if (size <= 0) {
    size = 16;
  }
  return std::clamp(size, 16, 64);
}

// ── 24x24 单色状态图标解析 SDF（4x4 超采样无锯齿光栅化） ────────────────

float SdSegment(float px, float py, float ax, float ay, float bx, float by) {
  const float pax = px - ax;
  const float pay = py - ay;
  const float bax = bx - ax;
  const float bay = by - ay;
  const float denom = bax * bax + bay * bay;
  const float h =
      denom > 0.0f ? std::clamp((pax * bax + pay * bay) / denom, 0.0f, 1.0f)
                   : 0.0f;
  return std::hypot(pax - bax * h, pay - bay * h);
}

float SdRoundedBox(float px, float py, float cx, float cy, float hx, float hy,
                   float r) {
  const float qx = std::fabs(px - cx) - (hx - r);
  const float qy = std::fabs(py - cy) - (hy - r);
  const float out = std::hypot(std::max(qx, 0.0f), std::max(qy, 0.0f));
  const float in = std::min(std::max(qx, qy), 0.0f);
  return out + in - r;
}

float SdTopSemicircle(float px, float py, float cx, float cy, float r) {
  const float dx = px - cx;
  const float dy = py - cy;
  if (dy <= 0.0f) {
    return std::fabs(std::hypot(dx, dy) - r);
  }
  return std::hypot(std::fabs(dx) - r, dy);
}

float SdBottomSemicircle(float px, float py, float cx, float cy, float r) {
  const float dx = px - cx;
  const float dy = py - cy;
  if (dy >= 0.0f) {
    return std::fabs(std::hypot(dx, dy) - r);
  }
  return std::hypot(std::fabs(dx) - r, dy);
}

float EvalMicrophoneSdf(float x, float y) {
  const float capsule = SdRoundedBox(x, y, 12.0f, 8.5f, 2.8f, 4.7f, 2.8f);
  const float left_arm = SdSegment(x, y, 6.4f, 10.5f, 6.4f, 12.0f) - 1.0f;
  const float right_arm = SdSegment(x, y, 17.6f, 10.5f, 17.6f, 12.0f) - 1.0f;
  const float arc = SdBottomSemicircle(x, y, 12.0f, 12.0f, 5.6f) - 1.0f;
  const float stem = SdSegment(x, y, 12.0f, 17.6f, 12.0f, 20.4f) - 1.0f;
  const float base = SdSegment(x, y, 8.8f, 20.4f, 15.2f, 20.4f) - 1.0f;
  return std::min({capsule, left_arm, right_arm, arc, stem, base});
}

float EvalGlyphSdf(TrayIconState state, float x, float y) {
  switch (state) {
    case TrayIconState::kDisconnected: {
      const float arch = SdTopSemicircle(x, y, 12.0f, 12.5f, 7.8f) - 1.0f;
      const float left_cup =
          std::fabs(SdRoundedBox(x, y, 6.2f, 15.8f, 2.0f, 3.3f, 1.4f)) - 0.9f;
      const float right_cup =
          std::fabs(SdRoundedBox(x, y, 17.8f, 15.8f, 2.0f, 3.3f, 1.4f)) - 0.9f;
      return std::min({arch, left_cup, right_cup});
    }
    case TrayIconState::kOnline:
      return EvalMicrophoneSdf(x, y);
    case TrayIconState::kMuted: {
      const float base = EvalMicrophoneSdf(x, y);
      const float gap = SdSegment(x, y, 3.8f, 3.8f, 20.2f, 20.2f) - 2.2f;
      const float slash = SdSegment(x, y, 4.2f, 4.2f, 19.8f, 19.8f) - 1.05f;
      return std::min(std::max(base, -gap), slash);
    }
    case TrayIconState::kDeafened: {
      const float arch = SdTopSemicircle(x, y, 12.0f, 12.5f, 7.8f) - 1.05f;
      const float left_cup = SdRoundedBox(x, y, 6.2f, 15.8f, 2.3f, 3.6f, 1.6f);
      const float right_cup =
          SdRoundedBox(x, y, 17.8f, 15.8f, 2.3f, 3.6f, 1.6f);
      const float base = std::min({arch, left_cup, right_cup});
      const float gap = SdSegment(x, y, 3.8f, 3.8f, 20.2f, 20.2f) - 2.2f;
      const float slash = SdSegment(x, y, 4.2f, 4.2f, 19.8f, 19.8f) - 1.05f;
      return std::min(std::max(base, -gap), slash);
    }
    case TrayIconState::kAway: {
      const float ring =
          std::fabs(std::hypot(x - 12.0f, y - 12.0f) - 8.2f) - 1.05f;
      const float hour_hand =
          SdSegment(x, y, 12.0f, 7.2f, 12.0f, 12.0f) - 1.05f;
      const float minute_hand =
          SdSegment(x, y, 12.0f, 12.0f, 15.8f, 14.3f) - 1.05f;
      return std::min({ring, hour_hand, minute_hand});
    }
  }
  return 1.0f;
}

HICON CreateMonochromeTrayIcon(TrayIconState state, int size,
                               bool light_taskbar) {
  BITMAPV5HEADER header{};
  header.bV5Size = sizeof(BITMAPV5HEADER);
  header.bV5Width = size;
  header.bV5Height = -size;  // top-down DIB
  header.bV5Planes = 1;
  header.bV5BitCount = 32;
  header.bV5Compression = BI_BITFIELDS;
  header.bV5RedMask = 0x00FF0000;
  header.bV5GreenMask = 0x0000FF00;
  header.bV5BlueMask = 0x000000FF;
  header.bV5AlphaMask = 0xFF000000;

  HDC screen_dc = ::GetDC(nullptr);
  void* bits = nullptr;
  HBITMAP color_bitmap = ::CreateDIBSection(
      screen_dc, reinterpret_cast<const BITMAPINFO*>(&header), DIB_RGB_COLORS,
      &bits, nullptr, 0);
  ::ReleaseDC(nullptr, screen_dc);
  if (color_bitmap == nullptr || bits == nullptr) {
    if (color_bitmap != nullptr) {
      ::DeleteObject(color_bitmap);
    }
    return nullptr;
  }

  auto* pixels = static_cast<uint8_t*>(bits);
  const uint8_t fg = light_taskbar ? 0x18u : 0xF5u;
  const float scale = 24.0f / static_cast<float>(size);
  const float aa_width = scale * 0.5f;
  constexpr int kSamples = 4;
  constexpr float kInvSamples = 1.0f / static_cast<float>(kSamples * kSamples);

  for (int py = 0; py < size; ++py) {
    for (int px = 0; px < size; ++px) {
      float coverage = 0.0f;
      for (int sy = 0; sy < kSamples; ++sy) {
        const float v = (static_cast<float>(py) +
                         (static_cast<float>(sy) + 0.5f) / kSamples) *
                        scale;
        for (int sx = 0; sx < kSamples; ++sx) {
          const float u = (static_cast<float>(px) +
                           (static_cast<float>(sx) + 0.5f) / kSamples) *
                          scale;
          const float dist = EvalGlyphSdf(state, u, v);
          coverage += std::clamp(0.5f - dist / aa_width, 0.0f, 1.0f);
        }
      }
      const float alpha_f = std::clamp(coverage * kInvSamples, 0.0f, 1.0f);
      const uint8_t alpha = static_cast<uint8_t>(std::lround(alpha_f * 255.0f));
      const uint8_t premul =
          static_cast<uint8_t>((static_cast<uint32_t>(fg) * alpha + 127u) / 255u);
      const size_t offset =
          (static_cast<size_t>(py) * static_cast<size_t>(size) +
           static_cast<size_t>(px)) *
          4u;
      pixels[offset + 0] = premul;
      pixels[offset + 1] = premul;
      pixels[offset + 2] = premul;
      pixels[offset + 3] = alpha;
    }
  }

  const int mask_stride = ((size + 15) / 16) * 2;
  std::vector<uint8_t> mask_bits(
      static_cast<size_t>(mask_stride) * static_cast<size_t>(size), 0u);
  HBITMAP mask_bitmap = ::CreateBitmap(size, size, 1, 1, mask_bits.data());
  if (mask_bitmap == nullptr) {
    ::DeleteObject(color_bitmap);
    return nullptr;
  }

  ICONINFO icon_info{};
  icon_info.fIcon = TRUE;
  icon_info.hbmMask = mask_bitmap;
  icon_info.hbmColor = color_bitmap;
  HICON hicon = ::CreateIconIndirect(&icon_info);

  ::DeleteObject(mask_bitmap);
  ::DeleteObject(color_bitmap);
  return hicon;
}

}  // namespace

TrayManager::~TrayManager() { Destroy(); }

void TrayManager::InitMenuThemes() {
  if (uxtheme_module_ != nullptr || !IsPreferredAppModeSupported()) {
    return;
  }
  // Windows 10 1903+ 经 uxtheme.dll ordinal 135/136 启用与刷新暗色 Win32 弹出菜单。
  HMODULE uxtheme =
      ::LoadLibraryExW(L"uxtheme.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
  if (uxtheme == nullptr) {
    return;
  }
  const auto set_preferred = reinterpret_cast<SetPreferredAppModeFn>(
      ::GetProcAddress(uxtheme, MAKEINTRESOURCEA(135)));
  const auto flush_themes = reinterpret_cast<FlushMenuThemesFn>(
      ::GetProcAddress(uxtheme, MAKEINTRESOURCEA(136)));
  if (set_preferred == nullptr || flush_themes == nullptr) {
    ::FreeLibrary(uxtheme);
    return;
  }
  uxtheme_module_ = uxtheme;
  set_preferred_app_mode_ = set_preferred;
  flush_menu_themes_ = flush_themes;
  ApplyMenuTheme();
}

void TrayManager::ApplyMenuTheme() {
  if (set_preferred_app_mode_ == nullptr || flush_menu_themes_ == nullptr) {
    return;
  }
  const PreferredAppMode mode =
      !menu_dark_mode_.has_value()
          ? PreferredAppMode::kAllowDark
          : (*menu_dark_mode_ ? PreferredAppMode::kForceDark
                              : PreferredAppMode::kForceLight);
  set_preferred_app_mode_(mode);
  flush_menu_themes_();
}

void TrayManager::SetMenuDarkMode(std::optional<bool> dark_mode) {
  menu_dark_mode_ = dark_mode;
  ApplyMenuTheme();
}

bool TrayManager::RebuildIcon(bool force, UINT dpi_override) {
  const bool light_taskbar = QuerySystemUsesLightTheme();
  const int icon_size = ResolveTrayIconSize(hwnd_, dpi_override);
  if (!force && icon_ != nullptr && light_taskbar == taskbar_light_theme_ &&
      icon_size == rendered_icon_size_) {
    return false;
  }
  HICON next_icon =
      CreateMonochromeTrayIcon(icon_state_, icon_size, light_taskbar);
  if (next_icon == nullptr) {
    return false;
  }
  if (icon_ != nullptr) {
    ::DestroyIcon(icon_);
  }
  icon_ = next_icon;
  taskbar_light_theme_ = light_taskbar;
  rendered_icon_size_ = icon_size;
  return true;
}

void TrayManager::UpdateIconState(const std::string& state_id) {
  const TrayIconState next_state = ParseTrayIconState(state_id);
  if (next_state == icon_state_ && icon_ != nullptr) {
    return;
  }
  icon_state_ = next_state;
  if (!initialized_) {
    return;
  }
  if (RebuildIcon(true) && is_available_) {
    ApplyIcon(false);
  }
}

bool TrayManager::Initialize(HWND hwnd, ActionCallback on_action,
                             AvailabilityCallback on_availability_changed) {
  on_action_ = std::move(on_action);
  on_availability_changed_ = std::move(on_availability_changed);
  if (hwnd == nullptr || !::IsWindow(hwnd)) {
    SetAvailable(false);
    return false;
  }

  if (initialized_ && hwnd_ == hwnd) {
    icon_requested_ = true;
    RebuildIcon(false);
    if (!is_available_) {
      RestoreIcon();
    }
    return is_available_;
  }

  if (initialized_) {
    Destroy();
  }
  hwnd_ = hwnd;
  initialized_ = true;
  icon_requested_ = true;
  InitMenuThemes();

  taskbar_created_message_ = ::RegisterWindowMessageW(L"TaskbarCreated");
  if (taskbar_created_message_ != 0) {
    ::ChangeWindowMessageFilterEx(hwnd_, taskbar_created_message_, MSGFLT_ALLOW,
                                  nullptr);
  }

  RebuildIcon(true);

  if (ApplyIcon(true)) {
    StopRestoreTimer();
    is_available_ = true;
  } else {
    is_available_ = false;
    ScheduleRestore();
  }
  return is_available_;
}

void TrayManager::Destroy() {
  StopRestoreTimer();
  if (icon_requested_ && hwnd_ != nullptr) {
    NOTIFYICONDATAW nid{};
    nid.cbSize = sizeof(nid);
    nid.hWnd = hwnd_;
    nid.uID = kTrayIconId;
    ::Shell_NotifyIconW(NIM_DELETE, &nid);
  }
  if (icon_ != nullptr) {
    ::DestroyIcon(icon_);
    icon_ = nullptr;
  }

  set_preferred_app_mode_ = nullptr;
  flush_menu_themes_ = nullptr;
  if (uxtheme_module_ != nullptr) {
    ::FreeLibrary(uxtheme_module_);
    uxtheme_module_ = nullptr;
  }

  hwnd_ = nullptr;
  initialized_ = false;
  icon_requested_ = false;
  is_available_ = false;
  taskbar_created_message_ = 0;
  rendered_icon_size_ = 0;
  menu_items_.clear();
}

void TrayManager::UpdateTooltip(const std::string& tooltip_utf8) {
  std::wstring wide = Utf8ToWide(tooltip_utf8);
  if (wide.empty()) {
    wide = L"FlSpeak";
  }
  if (wide == tooltip_) {
    return;
  }
  tooltip_ = std::move(wide);
  if (!is_available_ || hwnd_ == nullptr || !::IsWindow(hwnd_)) {
    return;
  }
  NOTIFYICONDATAW nid{};
  nid.cbSize = sizeof(nid);
  nid.hWnd = hwnd_;
  nid.uID = kTrayIconId;
  nid.uFlags = NIF_TIP;
  ::wcsncpy_s(nid.szTip, std::size(nid.szTip), tooltip_.c_str(), _TRUNCATE);
  ::Shell_NotifyIconW(NIM_MODIFY, &nid);
}

void TrayManager::UpdateMenu(std::vector<TrayMenuItem> items) {
  menu_items_ = std::move(items);
}

bool TrayManager::ApplyIcon(bool add) {
  if (hwnd_ == nullptr || !::IsWindow(hwnd_) || icon_ == nullptr) {
    return false;
  }
  NOTIFYICONDATAW nid{};
  nid.cbSize = sizeof(nid);
  nid.hWnd = hwnd_;
  nid.uID = kTrayIconId;
  nid.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
  nid.uCallbackMessage = kTrayCallbackMessage;
  nid.hIcon = icon_;
  ::wcsncpy_s(nid.szTip, std::size(nid.szTip), tooltip_.c_str(), _TRUNCATE);
  return ::Shell_NotifyIconW(add ? NIM_ADD : NIM_MODIFY, &nid) != FALSE;
}

void TrayManager::ScheduleRestore() {
  if (hwnd_ != nullptr && ::IsWindow(hwnd_)) {
    ::SetTimer(hwnd_, kRestoreTimerId, kRestoreIntervalMilliseconds, nullptr);
  }
}

void TrayManager::StopRestoreTimer() {
  if (hwnd_ != nullptr && ::IsWindow(hwnd_)) {
    ::KillTimer(hwnd_, kRestoreTimerId);
  }
}

void TrayManager::SetAvailable(bool available) {
  if (is_available_ == available) {
    return;
  }
  is_available_ = available;
  if (on_availability_changed_) {
    on_availability_changed_(is_available_);
  }
}

// 超时的 NIM_ADD 可能已在壳层生效，恢复与重试时先尝试 NIM_MODIFY 再回退 NIM_ADD。
bool TrayManager::RestoreIcon() {
  RebuildIcon(false);
  if (ApplyIcon(false) || ApplyIcon(true)) {
    StopRestoreTimer();
    SetAvailable(true);
    return true;
  }
  SetAvailable(false);
  ScheduleRestore();
  return false;
}

void TrayManager::ShowContextMenu() {
  if (hwnd_ == nullptr || !::IsWindow(hwnd_) || menu_items_.empty()) {
    return;
  }
  HMENU menu = ::CreatePopupMenu();
  if (menu == nullptr) {
    return;
  }

  for (size_t i = 0; i < menu_items_.size(); ++i) {
    const auto& item = menu_items_[i];
    if (item.separator) {
      ::AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
      continue;
    }
    const UINT flags =
        MF_STRING | (item.enabled ? MF_ENABLED : (MF_DISABLED | MF_GRAYED));
    const std::wstring label = Utf8ToWide(item.label);
    ::AppendMenuW(menu, flags, kTrayMenuCommandBase + static_cast<UINT>(i),
                  label.c_str());
  }

  POINT cursor{};
  ::GetCursorPos(&cursor);
  // 按 Win32 托盘菜单规范在 TrackPopupMenuEx 前置前宿主窗口，
  // 并在返回后投递 WM_NULL 以确保点击外部区域时菜单立即收起。
  ::SetForegroundWindow(hwnd_);
  const UINT align_flag = ::GetSystemMetrics(SM_MENUDROPALIGNMENT) != 0
                              ? TPM_RIGHTALIGN
                              : TPM_LEFTALIGN;
  const UINT flags =
      TPM_RIGHTBUTTON | TPM_RETURNCMD | TPM_NONOTIFY | align_flag;
  const UINT selected = static_cast<UINT>(
      ::TrackPopupMenuEx(menu, flags, cursor.x, cursor.y, hwnd_, nullptr));
  ::PostMessageW(hwnd_, WM_NULL, 0, 0);
  ::DestroyMenu(menu);

  if (selected >= kTrayMenuCommandBase) {
    const size_t index = static_cast<size_t>(selected - kTrayMenuCommandBase);
    if (index < menu_items_.size()) {
      const auto& chosen = menu_items_[index];
      if (!chosen.separator && chosen.enabled && !chosen.id.empty() &&
          on_action_) {
        on_action_(chosen.id);
      }
    }
  }
}

std::optional<LRESULT> TrayManager::HandleWindowMessage(HWND hwnd, UINT message,
                                                        WPARAM wparam,
                                                        LPARAM lparam) {
  if (!initialized_ || hwnd != hwnd_) {
    return std::nullopt;
  }

  if (IsColorSetChange(message, lparam)) {
    if (flush_menu_themes_ != nullptr) {
      ApplyMenuTheme();
    }
    if (RebuildIcon(false) && is_available_) {
      ApplyIcon(false);
    }
    return std::nullopt;
  }

  if (message == WM_DPICHANGED) {
    if (RebuildIcon(false, HIWORD(wparam)) && is_available_) {
      ApplyIcon(false);
    }
    return std::nullopt;
  }

  if (message == WM_TIMER && wparam == kRestoreTimerId) {
    if (icon_requested_) {
      RestoreIcon();
    } else {
      StopRestoreTimer();
    }
    return 0;
  }

  const bool should_restore =
      IsTaskbarCreatedMessage(message) ||
      (message == WM_POWERBROADCAST &&
       (wparam == PBT_APMRESUMEAUTOMATIC || wparam == PBT_APMRESUMESUSPEND));
  if (should_restore && icon_requested_) {
    RestoreIcon();
    return std::nullopt;
  }

  if (message == kTrayCallbackMessage) {
    switch (LOWORD(lparam)) {
      case WM_LBUTTONUP:
        if (on_action_) {
          on_action_("primaryClick");
        }
        return 0;
      case WM_RBUTTONUP:
      case WM_CONTEXTMENU:
        ShowContextMenu();
        return 0;
      default:
        return 0;
    }
  }

  return std::nullopt;
}

}  // namespace flspeak

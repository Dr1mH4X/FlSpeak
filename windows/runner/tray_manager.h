// Adapted from FlClash plugins/tray (be84736, MIT): windows/tray_plugin.cpp. See assets/THIRD_PARTY_NOTICES.txt.

#ifndef RUNNER_TRAY_MANAGER_H_
#define RUNNER_TRAY_MANAGER_H_

#include <windows.h>

#include <functional>
#include <optional>
#include <string>
#include <vector>

namespace flspeak {

enum class TrayIconState {
  kDisconnected,
  kOnline,
  kMuted,
  kDeafened,
  kAway,
};

struct TrayMenuItem {
  std::string id;
  std::string label;
  bool enabled = true;
  bool separator = false;
};

// 原生 Win32 系统托盘管理器：基于 Shell_NotifyIconW 与 HMENU 承接单色状态图标
// （随 SystemUsesLightTheme 与 DPI 实时重绘）、暗色右键菜单、Explorer 重启/
// 系统睡眠唤醒恢复与 2 秒定时重试。
class TrayManager {
 public:
  using ActionCallback = std::function<void(const std::string&)>;
  using AvailabilityCallback = std::function<void(bool)>;

  TrayManager() = default;
  ~TrayManager();

  TrayManager(const TrayManager&) = delete;
  TrayManager& operator=(const TrayManager&) = delete;

  bool Initialize(HWND hwnd, ActionCallback on_action,
                  AvailabilityCallback on_availability_changed);
  void Destroy();

  bool IsAvailable() const { return is_available_; }
  bool IsTaskbarCreatedMessage(UINT message) const {
    return taskbar_created_message_ != 0 && message == taskbar_created_message_;
  }

  void SetMenuDarkMode(std::optional<bool> dark_mode);
  void UpdateIconState(const std::string& state_id);
  void UpdateTooltip(const std::string& tooltip_utf8);
  void UpdateMenu(std::vector<TrayMenuItem> items);

  std::optional<LRESULT> HandleWindowMessage(HWND hwnd, UINT message,
                                             WPARAM wparam, LPARAM lparam);

 private:
  enum class PreferredAppMode {
    kDefault = 0,
    kAllowDark = 1,
    kForceDark = 2,
    kForceLight = 3,
  };
  using SetPreferredAppModeFn = PreferredAppMode(WINAPI*)(PreferredAppMode);
  using FlushMenuThemesFn = void(WINAPI*)();

  void InitMenuThemes();
  void ApplyMenuTheme();
  bool RebuildIcon(bool force, UINT dpi_override = 0);
  bool ApplyIcon(bool add);
  bool RestoreIcon();
  void ScheduleRestore();
  void StopRestoreTimer();
  void SetAvailable(bool available);
  void ShowContextMenu();

  HWND hwnd_ = nullptr;
  HICON icon_ = nullptr;
  bool initialized_ = false;
  bool icon_requested_ = false;
  bool is_available_ = false;
  UINT taskbar_created_message_ = 0;

  TrayIconState icon_state_ = TrayIconState::kDisconnected;
  bool taskbar_light_theme_ = false;
  int rendered_icon_size_ = 0;

  HMODULE uxtheme_module_ = nullptr;
  SetPreferredAppModeFn set_preferred_app_mode_ = nullptr;
  FlushMenuThemesFn flush_menu_themes_ = nullptr;
  std::optional<bool> menu_dark_mode_;

  std::wstring tooltip_ = L"FlSpeak";
  std::vector<TrayMenuItem> menu_items_;
  ActionCallback on_action_;
  AvailabilityCallback on_availability_changed_;
};

}  // namespace flspeak

#endif  // RUNNER_TRAY_MANAGER_H_

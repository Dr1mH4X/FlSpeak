// Adapted from FlClash plugins/window (7fd417f, MIT): windows/window_controller.h. See assets/THIRD_PARTY_NOTICES.txt.

#ifndef RUNNER_WINDOW_CONTROLLER_H_
#define RUNNER_WINDOW_CONTROLLER_H_

#include <windows.h>

#include <shobjidl_core.h>

#include <functional>
#include <optional>
#include <string>

#include "window_style.h"

namespace window {

struct WindowBounds {
  double x = 0;
  double y = 0;
  double width = 0;
  double height = 0;
};

// Owns the HWND, the WM_* handling for it, the placement of the Flutter view
// inside it and the state that handling depends on. WindowStyle::Apply is the
// only thing touching DWM or composition attributes; this class only reads
// title_bar_style and TopBorderHeight from it.
class WindowController {
 public:
  using EventEmitter = std::function<void(const std::string&)>;

  explicit WindowController(EventEmitter emit_event);
  ~WindowController();

  WindowController(const WindowController&) = delete;
  WindowController& operator=(const WindowController&) = delete;

  void Initialize(HWND hwnd, HWND view);
  void SetView(HWND view);
  HWND GetWindow() const { return hwnd_; }
  void SetStyle(const WindowStyle* style) { style_ = style; }

  std::optional<LRESULT> HandleWindowMessage(HWND hwnd, UINT message,
                                             WPARAM wparam, LPARAM lparam);

  void Show(bool inactive);
  void RestoreAndShow();
  void Hide();
  bool IsVisible() const;
  void Focus();
  void Close();
  void SetPreventClose(bool value) { is_prevent_close_ = value; }

  bool IsMaximized() const;
  void Maximize();
  void Unmaximize();
  bool IsMinimized() const;
  void Minimize();
  void Restore();

  bool IsFullScreen() const { return is_fullscreen_; }
  void SetFullScreen(bool value);
  bool ExitFullScreenForHide();

  WindowBounds GetBounds() const;
  void SetBounds(std::optional<double> x, std::optional<double> y,
                 std::optional<double> width, std::optional<double> height);
  void SetMinimumSize(double width, double height);

  bool IsAlwaysOnTop() const;
  void SetAlwaysOnTop(bool value);

  void SetSkipTaskbar(bool value);

  void StartDragging();

 private:
  enum class WindowState {
    kNormal,
    kMaximized,
    kMinimized,
  };

  struct FullScreenSavedState {
    bool maximized = false;
    LONG style = 0;
    RECT frame{};
  };

  double DpiScale() const;
  ITaskbarList3* GetTaskbarList();
  int TopBorderHeight() const;
  void PlaceView() const;

  HWND hwnd_ = nullptr;
  HWND view_ = nullptr;
  const WindowStyle* style_ = nullptr;
  EventEmitter emit_event_;

  WindowState last_state_ = WindowState::kNormal;
  bool has_shown_once_ = false;
  bool is_prevent_close_ = false;
  POINT minimum_size_{0, 0};

  bool is_fullscreen_ = false;
  FullScreenSavedState fullscreen_saved_{};

  ITaskbarList3* taskbar_ = nullptr;
  bool taskbar_creating_ = false;
  bool skip_taskbar_ = false;
};

}  // namespace window

#endif  // RUNNER_WINDOW_CONTROLLER_H_

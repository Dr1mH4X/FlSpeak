// Adapted from FlClash plugins/window (7fd417f, MIT): windows/window_plugin.cpp & window_controller.cpp. See assets/THIRD_PARTY_NOTICES.txt.

#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <memory>
#include <string>

#include "file_drop_target.h"
#include "headless_bridge.h"
#include "keyboard_hook.h"
#include "tray_manager.h"
#include "win32_window.h"
#include "window_controller.h"
#include "window_style.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new Flutter window hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  // 全局按住说话热键：低级键盘钩子 + 对应的平台通道。
  flspeak::KeyboardHook keyboard_hook_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      hotkey_channel_;

  // flspeak/window 窗口控制通道与沉浸式窗口样式/控制器。
  window::WindowStyle window_style_;
  window::WindowController window_controller_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      window_channel_;

  // flspeak/tray 系统托盘与关闭至托盘拦截状态。
  flspeak::TrayManager tray_manager_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      tray_channel_;
  // Screen-share audio loopback capability query channel.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      screen_audio_channel_;
  // Native OLE file drag-and-drop channel and target.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      file_drop_channel_;
  flspeak::FileDropTarget* file_drop_target_ = nullptr;
  HWND file_drop_hwnd_ = nullptr;
  bool close_to_tray_ = true;
  bool tray_hidden_ = false;
  bool restore_maximized_on_show_ = false;
  bool explicit_quit_ = false;

  // 无界面托盘驻留状态：引擎卸载时保留原生窗口与托盘，经动态绑定的 Rust C-ABI 续接状态。
  flspeak::HeadlessBridge headless_bridge_;
  bool engine_unloaded_ = false;
  bool engine_unloading_ = false;

  bool CreateFlutterControllerAndPlugins();
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
  CreateMethodChannel(const char* name);
  void ClearMethodChannels();
  void RegisterFileDropTarget(HWND view);
  void RevokeFileDropTarget();
  void EmitFileDropEvent(const flspeak::FileDropPayload& payload);
  void EmitHotkeyEvent(const std::string& id, bool down);
  bool CanUnloadEngineNow();
  bool CanUnloadEngine();
  void PerformEngineUnload();
  bool RebuildFlutterEngine();
  void RefreshTrayFromHeadless();
  void QuitFromHeadlessTray();
  static void OnHeadlessTrayChanged(void* user_data);

  // 处理 flspeak/global_hotkey 通道调用。
  void HandleHotkeyCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  // 处理 flspeak/window 通道调用。
  void HandleWindowCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  // 处理 flspeak/tray 通道调用。
  void HandleTrayCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  // Handles flspeak/screen_audio method channel calls.
  void HandleScreenAudioCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  bool ShouldHideOnClose() const;
  void HideToTray();
  void ShowFromTray();
  void SetTrayHidden(bool hidden);
  void EmitTrayAction(const std::string& action_id);
  void EmitTrayAvailability(bool available);
  void ApplyTrayMenuPayload(const flutter::EncodableMap& payload);
};

#endif  // RUNNER_FLUTTER_WINDOW_H_

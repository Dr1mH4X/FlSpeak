#ifndef FLUTTER_HEADLESS_BRIDGE_H_
#define FLUTTER_HEADLESS_BRIDGE_H_

#include <string>
#include <vector>

#include "tray_manager.h"

namespace flspeak {

// 引擎卸载期间由 Rust 托盘状态源提供的菜单与图标快照。
struct HeadlessTraySnapshot {
  std::string tooltip;
  std::string icon_state = "disconnected";
  std::vector<LinuxTrayMenuItem> items;
};

// 动态绑定已加载的 libflspeak_ffi.so，在 Flutter 引擎卸载后接管无界面托盘与按住说话热键派发。
class HeadlessBridge {
 public:
  using TrayChangedCallback = void (*)(void* user_data);

  HeadlessBridge() = default;
  ~HeadlessBridge() = default;

  HeadlessBridge(const HeadlessBridge&) = delete;
  HeadlessBridge& operator=(const HeadlessBridge&) = delete;

  // 在不增加链接期依赖的前提下解析并固定 libflspeak_ffi.so 中的无界面 C-ABI 符号。
  bool EnsureBound();

  void SetTrayCallback(TrayChangedCallback cb, void* user_data);
  void SetActive(bool active);
  bool FetchTraySnapshot(HeadlessTraySnapshot* out);
  bool DispatchHotkey(const std::string& action_id, bool pressed);
  bool DispatchTrayAction(const std::string& action_id);
  bool Shutdown();
  void ReclaimMemory();

  static std::string PreferredSystemLocale();
  static bool ParseTraySnapshotJson(const char* json_utf8,
                                    HeadlessTraySnapshot* out);

 private:
  using SetTrayCallbackFn = void (*)(void (*)(void*), void*);
  using SetActiveFn = void (*)(bool);
  using GetTraySnapshotJsonFn = char* (*)(const char*);
  using FreeStringFn = void (*)(char*);
  using DispatchHotkeyFn = bool (*)(const char*, bool);
  using DispatchTrayActionFn = bool (*)(const char*);
  using ShutdownFn = bool (*)();

  bool BindFromHandle(void* handle);

  void* handle_ = nullptr;
  bool bound_ = false;

  SetTrayCallbackFn set_tray_callback_ = nullptr;
  SetActiveFn set_active_ = nullptr;
  GetTraySnapshotJsonFn get_tray_snapshot_json_ = nullptr;
  FreeStringFn free_string_ = nullptr;
  DispatchHotkeyFn dispatch_hotkey_ = nullptr;
  DispatchTrayActionFn dispatch_tray_action_ = nullptr;
  ShutdownFn shutdown_ = nullptr;
};

}  // namespace flspeak

#endif  // FLUTTER_HEADLESS_BRIDGE_H_

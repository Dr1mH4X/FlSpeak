// Adapted from FlClash plugins/window (7fd417f, MIT): windows/window_plugin.cpp & window_controller.cpp. See assets/THIRD_PARTY_NOTICES.txt.

#include "flutter_window.h"

#include <flutter/standard_method_codec.h>

#include <algorithm>
#include <cstdint>
#include <optional>

#include "flutter/generated_plugin_registrant.h"
#include "running_instance.h"
#include "screen_audio/screen_audio_capabilities.h"

namespace {

constexpr UINT kUnloadEngineMessage = WM_APP + 0x43;
constexpr UINT kHeadlessTrayRefreshMessage = WM_APP + 0x44;

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project),
      window_controller_([this](const std::string& name) {
        if (window_channel_) {
          flutter::EncodableMap args;
          args[flutter::EncodableValue("name")] = flutter::EncodableValue(name);
          window_channel_->InvokeMethod(
              "onEvent", std::make_unique<flutter::EncodableValue>(args));
        }
      }) {
  window_controller_.SetStyle(&window_style_);
}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::CreateFlutterControllerAndPlugins() {
  RECT frame = GetClientArea();
  const int width = std::max<int>(1, static_cast<int>(frame.right - frame.left));
  const int height =
      std::max<int>(1, static_cast<int>(frame.bottom - frame.top));
  flutter_controller_ =
      std::make_unique<flutter::FlutterViewController>(width, height, project_);
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    flutter_controller_.reset();
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  return true;
}

std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
FlutterWindow::CreateMethodChannel(const char* name) {
  return std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), name,
      &flutter::StandardMethodCodec::GetInstance());
}

void FlutterWindow::ClearMethodChannels() {
  if (hotkey_channel_) {
    hotkey_channel_->SetMethodCallHandler(nullptr);
    hotkey_channel_.reset();
  }
  if (window_channel_) {
    window_channel_->SetMethodCallHandler(nullptr);
    window_channel_.reset();
  }
  if (tray_channel_) {
    tray_channel_->SetMethodCallHandler(nullptr);
    tray_channel_.reset();
  }
  if (screen_audio_channel_) {
    screen_audio_channel_->SetMethodCallHandler(nullptr);
    screen_audio_channel_.reset();
  }
  if (file_drop_channel_) {
    file_drop_channel_->SetMethodCallHandler(nullptr);
    file_drop_channel_.reset();
  }
}

void FlutterWindow::RegisterFileDropTarget(HWND view) {
  RevokeFileDropTarget();
  if (view == nullptr) {
    return;
  }
  auto* target = new flspeak::FileDropTarget(
      view, [this](const flspeak::FileDropPayload& payload) {
        EmitFileDropEvent(payload);
      });
  if (SUCCEEDED(::RegisterDragDrop(view, target))) {
    file_drop_target_ = target;
    file_drop_hwnd_ = view;
  } else {
    target->Release();
  }
}

void FlutterWindow::RevokeFileDropTarget() {
  if (file_drop_hwnd_ != nullptr) {
    ::RevokeDragDrop(file_drop_hwnd_);
    file_drop_hwnd_ = nullptr;
  }
  if (file_drop_target_ != nullptr) {
    file_drop_target_->Release();
    file_drop_target_ = nullptr;
  }
}

void FlutterWindow::EmitFileDropEvent(
    const flspeak::FileDropPayload& payload) {
  if (!file_drop_channel_) {
    return;
  }
  flutter::EncodableMap args;
  args[flutter::EncodableValue("type")] =
      flutter::EncodableValue(payload.type);
  args[flutter::EncodableValue("x")] = flutter::EncodableValue(payload.x);
  args[flutter::EncodableValue("y")] = flutter::EncodableValue(payload.y);
  flutter::EncodableList paths;
  paths.reserve(payload.paths.size());
  for (const auto& path : payload.paths) {
    paths.push_back(flutter::EncodableValue(path));
  }
  args[flutter::EncodableValue("paths")] = flutter::EncodableValue(paths);
  file_drop_channel_->InvokeMethod(
      "onDropEvent", std::make_unique<flutter::EncodableValue>(args));
}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  if (!CreateFlutterControllerAndPlugins()) {
    return false;
  }

  HWND hwnd = GetHandle();
  HWND view = flutter_controller_->view()->GetNativeWindow();
  window_controller_.Initialize(hwnd, view);

  // 尽早注册所有原生通道，避免启动期 Dart 侧调用时撞上 MissingPluginException。
  // 全局多动作热键。低级键盘与鼠标侧键钩子按需安装，只观察不吞输入。
  hotkey_channel_ = CreateMethodChannel("flspeak/global_hotkey");
  hotkey_channel_->SetMethodCallHandler(
      [this](const auto& call, auto result) {
        HandleHotkeyCall(call, std::move(result));
      });

  // flspeak/window 窗口控制通道
  window_channel_ = CreateMethodChannel("flspeak/window");
  window_channel_->SetMethodCallHandler(
      [this](const auto& call, auto result) {
        HandleWindowCall(call, std::move(result));
      });

  // flspeak/tray 系统托盘与关闭至托盘通道
  tray_channel_ = CreateMethodChannel("flspeak/tray");
  tray_channel_->SetMethodCallHandler(
      [this](const auto& call, auto result) {
        HandleTrayCall(call, std::move(result));
      });

  // flspeak/screen_audio capability query channel.
  screen_audio_channel_ = CreateMethodChannel("flspeak/screen_audio");
  screen_audio_channel_->SetMethodCallHandler(
      [this](const auto& call, auto result) {
        HandleScreenAudioCall(call, std::move(result));
      });

  // flspeak/file_drop native OLE drag-and-drop channel.
  file_drop_channel_ = CreateMethodChannel("flspeak/file_drop");
  file_drop_channel_->SetMethodCallHandler(
      [](const auto& call, auto result) {
        if (call.method_name() == "releasePaths") {
          result->Success();
          return;
        }
        result->NotImplemented();
      });
  RegisterFileDropTarget(view);

  SetChildContent(view);
  window::AllowRelaunchMessagesThroughUipi(hwnd);

  // 默认开启沉浸式隐藏标题栏
  window_style_.SetTitleBarStyle(window::TitleBarStyle::kHidden, false, hwnd);

  flutter_controller_->engine()->SetNextFrameCallback([this]() {
    this->Show();
  });

  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  engine_unloading_ = false;
  headless_bridge_.SetTrayCallback(nullptr, nullptr);
  headless_bridge_.Shutdown();
  tray_manager_.Destroy();
  keyboard_hook_.Stop();
  RevokeFileDropTarget();
  ClearMethodChannels();
  window_controller_.SetView(nullptr);
  ClearChildContent();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

void FlutterWindow::HandleHotkeyCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  if (call.method_name() == "syncBindings") {
    std::vector<flspeak::HookBinding> bindings;
    std::vector<std::string> ids;
    if (const auto* list = std::get_if<flutter::EncodableList>(call.arguments())) {
      for (const auto& item : *list) {
        const auto* map = std::get_if<flutter::EncodableMap>(&item);
        if (map == nullptr) {
          continue;
        }
        std::string id;
        int64_t code = -1;
        int64_t modifiers = 0;
        for (const auto& entry : *map) {
          const auto& key = entry.first;
          const auto& value = entry.second;
          if (!std::holds_alternative<std::string>(key)) {
            continue;
          }
          const std::string& name = std::get<std::string>(key);
          if (name == "id") {
            if (const auto* str = std::get_if<std::string>(&value)) {
              id = *str;
            }
          } else if (name == "code") {
            if (const auto* int32_value = std::get_if<int32_t>(&value)) {
              code = *int32_value;
            } else if (const auto* int64_value =
                           std::get_if<int64_t>(&value)) {
              code = *int64_value;
            }
          } else if (name == "modifiers") {
            if (const auto* int32_value = std::get_if<int32_t>(&value)) {
              modifiers = *int32_value;
            } else if (const auto* int64_value =
                           std::get_if<int64_t>(&value)) {
              modifiers = *int64_value;
            }
          }
        }
        if (id.empty() || code <= 0 || code > 0xFFFFFFFF) {
          continue;
        }
        ids.push_back(id);
        bindings.push_back(flspeak::HookBinding{
            id, static_cast<uint32_t>(code),
            static_cast<uint32_t>(modifiers) & 0xFU});
      }
    }

    const auto start_result = keyboard_hook_.Start(
        std::move(bindings),
        [this](const std::string& id, bool down) {
          EmitHotkeyEvent(id, down);
        });

    flutter::EncodableMap response;
    for (const auto& id : ids) {
      flutter::EncodableMap status;
      if (start_result.ok) {
        status[flutter::EncodableValue("ok")] = flutter::EncodableValue(true);
        status[flutter::EncodableValue("reason")] =
            flutter::EncodableValue("registered");
        status[flutter::EncodableValue("code")] = flutter::EncodableValue();
      } else {
        const char* reason = start_result.error_code == ERROR_ACCESS_DENIED
                                 ? "permissionDenied"
                                 : "failed";
        status[flutter::EncodableValue("ok")] = flutter::EncodableValue(false);
        status[flutter::EncodableValue("reason")] =
            flutter::EncodableValue(reason);
        status[flutter::EncodableValue("code")] = flutter::EncodableValue(
            static_cast<int64_t>(start_result.error_code));
      }
      response[flutter::EncodableValue(id)] =
          flutter::EncodableValue(status);
    }
    result->Success(flutter::EncodableValue(response));
  } else if (call.method_name() == "unregisterAll") {
    keyboard_hook_.Stop();
    result->Success(flutter::EncodableValue(true));
  } else {
    result->NotImplemented();
  }
}

void FlutterWindow::HandleWindowCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const std::string& method = call.method_name();
  if (method == "startDragging") {
    window_controller_.StartDragging();
    result->Success(flutter::EncodableValue(true));
  } else if (method == "toggleZoom") {
    if (window_controller_.IsFullScreen()) {
      window_controller_.SetFullScreen(false);
    } else if (window_controller_.IsMaximized()) {
      window_controller_.Unmaximize();
    } else {
      window_controller_.Maximize();
    }
    result->Success(flutter::EncodableValue(true));
  } else if (method == "isFullScreen") {
    result->Success(flutter::EncodableValue(window_controller_.IsFullScreen()));
  } else if (method == "setFullScreen") {
    if (call.arguments()) {
      if (const auto* val = std::get_if<bool>(call.arguments())) {
        window_controller_.SetFullScreen(*val);
        result->Success(flutter::EncodableValue(true));
        return;
      }
    }
    result->Error("bad_args", "setFullScreen: value");
  } else if (method == "isMaximized") {
    result->Success(flutter::EncodableValue(window_controller_.IsMaximized()));
  } else if (method == "isMinimized") {
    result->Success(flutter::EncodableValue(window_controller_.IsMinimized()));
  } else if (method == "isVisible") {
    result->Success(flutter::EncodableValue(window_controller_.IsVisible()));
  } else if (method == "maximize") {
    window_controller_.Maximize();
    result->Success(flutter::EncodableValue(true));
  } else if (method == "unmaximize") {
    window_controller_.Unmaximize();
    result->Success(flutter::EncodableValue(true));
  } else if (method == "minimize") {
    window_controller_.Minimize();
    result->Success(flutter::EncodableValue(true));
  } else if (method == "restore") {
    window_controller_.Restore();
    result->Success(flutter::EncodableValue(true));
  } else if (method == "close") {
    window_controller_.Close();
    result->Success(flutter::EncodableValue(true));
  } else if (method == "isAlwaysOnTop") {
    result->Success(flutter::EncodableValue(window_controller_.IsAlwaysOnTop()));
  } else if (method == "setAlwaysOnTop") {
    if (call.arguments()) {
      if (const auto* val = std::get_if<bool>(call.arguments())) {
        window_controller_.SetAlwaysOnTop(*val);
        result->Success(flutter::EncodableValue(true));
        return;
      }
    }
    result->Error("bad_args", "setAlwaysOnTop: value");
  } else if (method == "setBackgroundColor") {
    if (call.arguments()) {
      uint32_t argb = 0;
      if (const auto* val32 = std::get_if<int32_t>(call.arguments())) {
        argb = static_cast<uint32_t>(*val32);
      } else if (const auto* val64 = std::get_if<int64_t>(call.arguments())) {
        argb = static_cast<uint32_t>(*val64);
      }
      bool is_dark = (((argb >> 16) & 0xFF) + ((argb >> 8) & 0xFF) + (argb & 0xFF)) / 3 < 128;
      window_style_.dark_mode = is_dark;
      window_style_.Apply(window_controller_.GetWindow());
      tray_manager_.SetMenuDarkMode(is_dark);
      result->Success(flutter::EncodableValue(true));
      return;
    }
    result->Success(flutter::EncodableValue(true));
  } else if (method == "focus") {
    ShowFromTray();
    result->Success(flutter::EncodableValue(true));
  } else {
    result->NotImplemented();
  }
}

bool FlutterWindow::ShouldHideOnClose() const {
  return close_to_tray_ && !explicit_quit_ && tray_manager_.IsAvailable();
}

void FlutterWindow::HideToTray() {
  if (!tray_manager_.IsAvailable()) {
    return;
  }
  if (window_controller_.IsFullScreen()) {
    restore_maximized_on_show_ = window_controller_.ExitFullScreenForHide();
  }
  window_controller_.SetSkipTaskbar(true);
  window_controller_.Hide();
  SetTrayHidden(true);
}

void FlutterWindow::EmitHotkeyEvent(const std::string& id, bool down) {
  if (hotkey_channel_) {
    flutter::EncodableMap args;
    args[flutter::EncodableValue("id")] = flutter::EncodableValue(id);
    hotkey_channel_->InvokeMethod(
        down ? "onKeyDown" : "onKeyUp",
        std::make_unique<flutter::EncodableValue>(args));
    return;
  }
  if (engine_unloaded_) {
    headless_bridge_.DispatchHotkey(id, down);
  }
}

bool FlutterWindow::CanUnloadEngineNow() {
  return tray_hidden_ && !explicit_quit_ && tray_manager_.IsAvailable() &&
         !engine_unloaded_ && !keyboard_hook_.HasPressedKeys() &&
         headless_bridge_.EnsureBound();
}

bool FlutterWindow::CanUnloadEngine() {
  return !engine_unloading_ && CanUnloadEngineNow();
}

// static
void FlutterWindow::OnHeadlessTrayChanged(void* user_data) {
  HWND hwnd = static_cast<HWND>(user_data);
  if (hwnd != nullptr && ::IsWindow(hwnd)) {
    ::PostMessageW(hwnd, kHeadlessTrayRefreshMessage, 0, 0);
  }
}

void FlutterWindow::RefreshTrayFromHeadless() {
  if (!engine_unloaded_) {
    return;
  }
  flspeak::HeadlessTraySnapshot snapshot;
  if (!headless_bridge_.FetchTraySnapshot(&snapshot)) {
    return;
  }
  tray_manager_.UpdateIconState(snapshot.icon_state);
  tray_manager_.UpdateTooltip(snapshot.tooltip);
  tray_manager_.UpdateMenu(std::move(snapshot.items));
}

void FlutterWindow::PerformEngineUnload() {
  if (!engine_unloading_ || !CanUnloadEngineNow()) {
    engine_unloading_ = false;
    return;
  }

  RevokeFileDropTarget();
  ClearMethodChannels();
  window_controller_.SetView(nullptr);
  ClearChildContent();
  flutter_controller_.reset();

  engine_unloaded_ = true;
  engine_unloading_ = false;

  // 传递 HWND 而非 this 指针，确保窗口销毁后后台线程回调不会触发悬垂指针解引用。
  headless_bridge_.SetTrayCallback(&FlutterWindow::OnHeadlessTrayChanged,
                                   GetHandle());
  headless_bridge_.SetActive(true);
  RefreshTrayFromHeadless();
  headless_bridge_.ReclaimMemory();
}

bool FlutterWindow::RebuildFlutterEngine() {
  headless_bridge_.SetTrayCallback(nullptr, nullptr);
  headless_bridge_.SetActive(false);

  if (!CreateFlutterControllerAndPlugins()) {
    return false;
  }

  HWND view = flutter_controller_->view()->GetNativeWindow();
  window_controller_.SetView(view);

  hotkey_channel_ = CreateMethodChannel("flspeak/global_hotkey");
  hotkey_channel_->SetMethodCallHandler(
      [this](const auto& call, auto result) {
        HandleHotkeyCall(call, std::move(result));
      });

  window_channel_ = CreateMethodChannel("flspeak/window");
  window_channel_->SetMethodCallHandler(
      [this](const auto& call, auto result) {
        HandleWindowCall(call, std::move(result));
      });

  tray_channel_ = CreateMethodChannel("flspeak/tray");
  tray_channel_->SetMethodCallHandler(
      [this](const auto& call, auto result) {
        HandleTrayCall(call, std::move(result));
      });

  screen_audio_channel_ = CreateMethodChannel("flspeak/screen_audio");
  screen_audio_channel_->SetMethodCallHandler(
      [this](const auto& call, auto result) {
        HandleScreenAudioCall(call, std::move(result));
      });

  file_drop_channel_ = CreateMethodChannel("flspeak/file_drop");
  file_drop_channel_->SetMethodCallHandler(
      [](const auto& call, auto result) {
        if (call.method_name() == "releasePaths") {
          result->Success();
          return;
        }
        result->NotImplemented();
      });
  RegisterFileDropTarget(view);

  SetChildContent(view);
  flutter_controller_->ForceRedraw();
  engine_unloaded_ = false;
  return true;
}

void FlutterWindow::QuitFromHeadlessTray() {
  explicit_quit_ = true;
  engine_unloading_ = false;
  keyboard_hook_.Stop();
  tray_manager_.Destroy();
  headless_bridge_.SetTrayCallback(nullptr, nullptr);
  headless_bridge_.Shutdown();
  if (HWND hwnd = GetHandle()) {
    ::PostMessageW(hwnd, WM_CLOSE, 0, 0);
  }
}

void FlutterWindow::ShowFromTray() {
  engine_unloading_ = false;
  if (engine_unloaded_) {
    if (!RebuildFlutterEngine()) {
      return;
    }
  }
  window_controller_.RestoreAndShow();
  if (restore_maximized_on_show_) {
    restore_maximized_on_show_ = false;
    window_controller_.Maximize();
  }
  // 窗口具备 WS_VISIBLE 后再恢复任务栏按钮，避免 Explorer 忽略隐藏窗口的 AddTab。
  window_controller_.SetSkipTaskbar(false);
  window_style_.Apply(window_controller_.GetWindow());
  SetTrayHidden(false);
}

void FlutterWindow::SetTrayHidden(bool hidden) {
  if (tray_hidden_ == hidden) {
    return;
  }
  tray_hidden_ = hidden;
  if (tray_channel_) {
    flutter::EncodableMap args;
    args[flutter::EncodableValue("hidden")] = flutter::EncodableValue(hidden);
    tray_channel_->InvokeMethod(
        "onTrayHiddenChanged",
        std::make_unique<flutter::EncodableValue>(args));
  }
}

void FlutterWindow::EmitTrayAction(const std::string& action_id) {
  if (action_id.empty()) {
    return;
  }
  if (tray_channel_) {
    flutter::EncodableMap args;
    args[flutter::EncodableValue("id")] = flutter::EncodableValue(action_id);
    tray_channel_->InvokeMethod(
        "onAction", std::make_unique<flutter::EncodableValue>(args));
    return;
  }
  if (!engine_unloaded_) {
    return;
  }
  if (action_id == "primaryClick" || action_id == "showWindow") {
    ShowFromTray();
    return;
  }
  if (action_id == "quit") {
    QuitFromHeadlessTray();
    return;
  }
  headless_bridge_.DispatchTrayAction(action_id);
}

void FlutterWindow::EmitTrayAvailability(bool available) {
  if (!available && tray_hidden_ && !explicit_quit_) {
    ShowFromTray();
  }
  if (!tray_channel_) {
    return;
  }
  flutter::EncodableMap args;
  args[flutter::EncodableValue("available")] =
      flutter::EncodableValue(available);
  tray_channel_->InvokeMethod(
      "onAvailabilityChanged",
      std::make_unique<flutter::EncodableValue>(args));
}

void FlutterWindow::ApplyTrayMenuPayload(const flutter::EncodableMap& payload) {
  const auto icon_it = payload.find(flutter::EncodableValue("iconState"));
  if (icon_it != payload.end()) {
    if (const auto* icon_state = std::get_if<std::string>(&icon_it->second)) {
      tray_manager_.UpdateIconState(*icon_state);
    }
  }
  const auto tooltip_it = payload.find(flutter::EncodableValue("tooltip"));
  if (tooltip_it != payload.end()) {
    if (const auto* tooltip = std::get_if<std::string>(&tooltip_it->second)) {
      tray_manager_.UpdateTooltip(*tooltip);
    }
  }
  const auto items_it = payload.find(flutter::EncodableValue("items"));
  if (items_it == payload.end()) {
    return;
  }
  const auto* raw_items =
      std::get_if<flutter::EncodableList>(&items_it->second);
  if (raw_items == nullptr) {
    return;
  }
  std::vector<flspeak::TrayMenuItem> items;
  items.reserve(raw_items->size());
  for (const auto& entry : *raw_items) {
    const auto* map = std::get_if<flutter::EncodableMap>(&entry);
    if (map == nullptr) {
      continue;
    }
    flspeak::TrayMenuItem item;
    for (const auto& kv : *map) {
      const auto* key = std::get_if<std::string>(&kv.first);
      if (key == nullptr) {
        continue;
      }
      if (*key == "id") {
        if (const auto* value = std::get_if<std::string>(&kv.second)) {
          item.id = *value;
        }
      } else if (*key == "label") {
        if (const auto* value = std::get_if<std::string>(&kv.second)) {
          item.label = *value;
        }
      } else if (*key == "enabled") {
        if (const auto* value = std::get_if<bool>(&kv.second)) {
          item.enabled = *value;
        }
      } else if (*key == "separator") {
        if (const auto* value = std::get_if<bool>(&kv.second)) {
          item.separator = *value;
        }
      }
    }
    items.push_back(std::move(item));
  }
  tray_manager_.UpdateMenu(std::move(items));
}

void FlutterWindow::HandleTrayCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const std::string& method = call.method_name();
  if (method == "initialize") {
    const auto* map = std::get_if<flutter::EncodableMap>(call.arguments());
    if (map != nullptr) {
      const auto close_it = map->find(flutter::EncodableValue("closeToTray"));
      if (close_it != map->end()) {
        if (const auto* enabled = std::get_if<bool>(&close_it->second)) {
          close_to_tray_ = *enabled;
        }
      }
    }
    const bool available = tray_manager_.Initialize(
        GetHandle(),
        [this](const std::string& action_id) { EmitTrayAction(action_id); },
        [this](bool next_available) { EmitTrayAvailability(next_available); });
    if (map != nullptr) {
      ApplyTrayMenuPayload(*map);
    }
    result->Success(flutter::EncodableValue(available));
  } else if (method == "setCloseToTray") {
    if (call.arguments()) {
      if (const auto* val = std::get_if<bool>(call.arguments())) {
        close_to_tray_ = *val;
        result->Success(flutter::EncodableValue(true));
        return;
      }
    }
    result->Error("bad_args", "setCloseToTray: value");
  } else if (method == "updateMenu") {
    if (const auto* map =
            std::get_if<flutter::EncodableMap>(call.arguments())) {
      ApplyTrayMenuPayload(*map);
    }
    result->Success(flutter::EncodableValue(true));
  } else if (method == "isAvailable") {
    result->Success(flutter::EncodableValue(tray_manager_.IsAvailable()));
  } else if (method == "canUnloadEngine") {
    result->Success(flutter::EncodableValue(CanUnloadEngine()));
  } else if (method == "unloadEngine") {
    if (!CanUnloadEngine()) {
      result->Success(flutter::EncodableValue(false));
      return;
    }
    HWND hwnd = GetHandle();
    if (hwnd == nullptr) {
      result->Success(flutter::EncodableValue(false));
      return;
    }
    engine_unloading_ = true;
    if (!::PostMessageW(hwnd, kUnloadEngineMessage, 0, 0)) {
      engine_unloading_ = false;
      result->Success(flutter::EncodableValue(false));
      return;
    }
    result->Success(flutter::EncodableValue(true));
  } else if (method == "showWindow") {
    ShowFromTray();
    result->Success(flutter::EncodableValue(true));
  } else if (method == "quit") {
    explicit_quit_ = true;
    tray_manager_.Destroy();
    result->Success(flutter::EncodableValue(true));
    if (HWND hwnd = GetHandle()) {
      ::PostMessageW(hwnd, WM_CLOSE, 0, 0);
    }
  } else {
    result->NotImplemented();
  }
}

void FlutterWindow::HandleScreenAudioCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  if (call.method_name() == "getScreenAudioCapabilities") {
    const flspeak::ScreenAudioCapabilities caps =
        flspeak::GetScreenAudioCapabilities();
    flutter::EncodableMap response;
    response[flutter::EncodableValue("screenAudioSupported")] =
        flutter::EncodableValue(caps.screen_audio_supported);
    response[flutter::EncodableValue("screenAudioExcludesSelf")] =
        flutter::EncodableValue(caps.screen_audio_excludes_self);
    response[flutter::EncodableValue("windowAudioSupported")] =
        flutter::EncodableValue(caps.window_audio_supported);
    response[flutter::EncodableValue("windowAudioExcludesSelf")] =
        flutter::EncodableValue(caps.window_audio_excludes_self);
    response[flutter::EncodableValue("unsupportedReason")] =
        caps.unsupported_reason.empty()
            ? flutter::EncodableValue()
            : flutter::EncodableValue(caps.unsupported_reason);
    response[flutter::EncodableValue("windowUnsupportedReason")] =
        caps.window_unsupported_reason.empty()
            ? flutter::EncodableValue()
            : flutter::EncodableValue(caps.window_unsupported_reason);
    response[flutter::EncodableValue("hasAppCaptureRestriction")] =
        flutter::EncodableValue(caps.has_app_capture_restriction);
    response[flutter::EncodableValue("backend")] =
        flutter::EncodableValue(caps.backend);
    result->Success(flutter::EncodableValue(response));
    return;
  }
  result->NotImplemented();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (message == kUnloadEngineMessage) {
    PerformEngineUnload();
    return 0;
  }
  if (message == kHeadlessTrayRefreshMessage) {
    if (engine_unloaded_ && !explicit_quit_) {
      RefreshTrayFromHeadless();
    }
    return 0;
  }
  if (message == WM_QUERYENDSESSION) {
    return TRUE;
  }
  if (message == WM_ENDSESSION) {
    if (wparam != FALSE) {
      explicit_quit_ = true;
      engine_unloading_ = false;
      keyboard_hook_.Stop();
      headless_bridge_.SetTrayCallback(nullptr, nullptr);
      headless_bridge_.Shutdown();
      tray_manager_.Destroy();
      ::DestroyWindow(hwnd);
    }
    return 0;
  }

  if (auto tray_result =
          tray_manager_.HandleWindowMessage(hwnd, message, wparam, lparam)) {
    return *tray_result;
  }

  if (tray_manager_.IsTaskbarCreatedMessage(message) && !tray_hidden_ &&
      window_controller_.IsVisible()) {
    window_controller_.SetSkipTaskbar(false);
  }

  if (message == WM_CLOSE) {
    if (ShouldHideOnClose()) {
      HideToTray();
      return 0;
    }
    if (explicit_quit_) {
      tray_manager_.Destroy();
      ::DestroyWindow(hwnd);
      return 0;
    }
  }

  if (message != WM_NULL && message == window::GetActivateMessage()) {
    ShowFromTray();
    if (window_channel_) {
      flutter::EncodableMap args;
      args[flutter::EncodableValue("name")] =
          flutter::EncodableValue("activate");
      window_channel_->InvokeMethod(
          "onEvent", std::make_unique<flutter::EncodableValue>(args));
    }
    return 0;
  }

  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    if ((message == WM_SHOWWINDOW || message == WM_SIZE) &&
        flutter_controller_->engine() && flutter_controller_->view()) {
      flutter_controller_->engine()->ProcessExternalWindowMessage(
          flutter_controller_->view()->GetNativeWindow(), message, wparam,
          lparam);
    }
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  if (message == WM_SHOWWINDOW && lparam == 0 && wparam == TRUE &&
      tray_hidden_) {
    if (engine_unloaded_) {
      RebuildFlutterEngine();
    }
    SetTrayHidden(false);
  }

  if (auto result = window_controller_.HandleWindowMessage(hwnd, message,
                                                           wparam, lparam)) {
    return *result;
  }

  switch (message) {
    case WM_FONTCHANGE:
      if (flutter_controller_ && flutter_controller_->engine()) {
        flutter_controller_->engine()->ReloadSystemFonts();
      }
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}

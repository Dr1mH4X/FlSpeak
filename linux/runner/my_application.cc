#include "my_application.h"

#include <flutter_linux/flutter_linux.h>
#include <gio/gio.h>
#ifdef GDK_WINDOWING_WAYLAND
#include <gdk/gdkwayland.h>
#endif
#ifdef GDK_WINDOWING_X11
#include <X11/XKBlib.h>
#include <X11/Xlib.h>
#include <X11/extensions/XInput2.h>
#include <gdk/gdkx.h>
#endif

#include <string.h>

#include <atomic>
#include <memory>
#include <utility>

#include "flutter/generated_plugin_registrant.h"
#include "headless_bridge.h"
#include "screen_audio/screen_audio_capabilities.h"
#include "tray_manager.h"

namespace {

enum class LinuxSessionBackend {
  kPureX11,
  kWayland,
  kXWayland,
  kUnknown,
};

const gchar* const kPortalBusName = "org.freedesktop.portal.Desktop";
const gchar* const kPortalObjectPath = "/org/freedesktop/portal/desktop";
const gchar* const kPortalGlobalShortcutsIface =
    "org.freedesktop.portal.GlobalShortcuts";
const gchar* const kPortalRequestIface = "org.freedesktop.portal.Request";
const gchar* const kPortalSessionIface = "org.freedesktop.portal.Session";

constexpr guint kModifierCtrl = 1 << 0;
constexpr guint kModifierShift = 1 << 1;
constexpr guint kModifierAlt = 1 << 2;
constexpr guint kModifierMeta = 1 << 3;
constexpr guint kMouseCodeNamespace = 0x10000u;

struct HeadlessCallbackState {
  GMutex mutex;
  std::atomic<bool> alive;
  MyApplication* app;
  guint tray_refresh_idle_id;
  std::weak_ptr<HeadlessCallbackState> self_weak;

  explicit HeadlessCallbackState(MyApplication* application)
      : alive(true), app(application), tray_refresh_idle_id(0) {
    g_mutex_init(&mutex);
  }
  ~HeadlessCallbackState() { g_mutex_clear(&mutex); }
};

}  // namespace

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;

  // 窗口状态与可见性通道（最小化、隐藏/撤回与恢复）。
  GtkWindow* main_window;
  FlView* view;
  FlMethodChannel* window_channel;
  FlMethodCodec* window_codec;
  gboolean window_shown_once;
  gboolean window_minimized;
  gboolean window_withdrawn;
  gboolean window_reported_minimized;
  gboolean window_reported_visible;
  gboolean window_maximized;
  gboolean window_fullscreen;

  // 系统托盘与关闭至托盘状态（零外部依赖 GIO D-Bus SNI + DBusMenu）。
  FlMethodChannel* tray_channel;
  FlMethodCodec* tray_codec;
  flspeak::LinuxTrayManager* tray_manager;
  gboolean close_to_tray;
  gboolean tray_hidden;
  gboolean explicit_quit;

  // 无界面托盘驻留状态（引擎卸载后保留原生进程、托盘与热键监听）。
  gboolean engine_unloaded;
  gboolean engine_unloading;
  gboolean app_held_for_headless;
  flspeak::HeadlessBridge* headless_bridge;
  std::shared_ptr<HeadlessCallbackState>* headless_state;
  guint unload_idle_id;
  guint reclaim_idle_id;

  // Screen-share audio loopback capability query channel.
  FlMethodChannel* screen_audio_channel;
  FlMethodCodec* screen_audio_codec;
  GCancellable* screen_audio_cancellable;

  // Native GTK3 file drag-and-drop channel.
  FlMethodChannel* file_drop_channel;
  FlMethodCodec* file_drop_codec;
  gboolean file_drag_active;

  // 全局多动作热键：纯 X11 使用 XInput2（被动只观察）；Wayland / XWayland
  // 使用 org.freedesktop.portal.GlobalShortcuts。
  FlMethodChannel* hotkey_channel;
  FlMethodCodec* hotkey_codec;

  // 多动作绑定：动作标识 -> {keycode, modifiers}；按下与待释放定时器分别记录。
  GHashTable* hotkey_bindings;
  GHashTable* hotkey_pressed;
  GHashTable* hotkey_pressed_by_keycode;
  GHashTable* hotkey_pending_release;  // GUINT_TO_POINTER(keycode) -> GUINT_TO_POINTER(timer_id)
  FlMethodCall* portal_sync_pending_call;
  GHashTable* portal_sync_failures;  // 动作标识 -> 失败原因字符串。

  // X11 XInput2 状态。
  gboolean hotkey_x11_filter_installed;
  gboolean hotkey_x11_events_selected;
  int hotkey_xi_opcode;

  // Wayland / XWayland Portal 状态。
  GDBusConnection* portal_bus;
  gchar* portal_session_handle;
  guint portal_activated_sub_id;
  guint portal_deactivated_sub_id;
  guint portal_response_sub_id;
  GCancellable* portal_cancellable;
  guint portal_generation;
  guint portal_token_counter;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

static FlValue* make_hotkey_result(gboolean ok, const gchar* reason,
                                   gboolean has_code, int code) {
  FlValue* map = fl_value_new_map();
  fl_value_set_string_take(map, "ok", fl_value_new_bool(ok));
  fl_value_set_string_take(map, "reason", fl_value_new_string(reason));
  fl_value_set_string_take(
      map, "code", has_code ? fl_value_new_int(code) : fl_value_new_null());
  return map;
}

struct HotkeyBindingEntry {
  gchar* id;
  guint keycode;
  guint modifiers;
};

static void hotkey_binding_entry_free(gpointer raw) {
  auto* entry = static_cast<HotkeyBindingEntry*>(raw);
  if (entry == nullptr) {
    return;
  }
  g_free(entry->id);
  g_free(entry);
}

static void ensure_hotkey_tables(MyApplication* self) {
  if (self->hotkey_bindings != nullptr) {
    return;
  }
  self->hotkey_bindings =
      g_hash_table_new_full(g_str_hash, g_str_equal, g_free,
                            hotkey_binding_entry_free);
  self->hotkey_pressed =
      g_hash_table_new_full(g_str_hash, g_str_equal, g_free, nullptr);
  self->hotkey_pressed_by_keycode =
      g_hash_table_new_full(g_direct_hash, g_direct_equal, nullptr, g_free);
  self->hotkey_pending_release =
      g_hash_table_new(g_direct_hash, g_direct_equal);
}

static void emit_hotkey_event(MyApplication* self, const gchar* id,
                              gboolean is_down) {
  if (id == nullptr) {
    return;
  }
  if (self->hotkey_channel != nullptr) {
    g_autoptr(FlValue) args = fl_value_new_map();
    fl_value_set_string_take(args, "id", fl_value_new_string(id));
    fl_method_channel_invoke_method(self->hotkey_channel,
                                    is_down ? "onKeyDown" : "onKeyUp", args,
                                    nullptr, nullptr, nullptr);
    return;
  }
  if (self->engine_unloaded && self->headless_bridge != nullptr) {
    self->headless_bridge->DispatchHotkey(id, is_down != FALSE);
  }
}

static gboolean has_pressed_hotkeys(MyApplication* self) {
  return self->hotkey_pressed != nullptr &&
         g_hash_table_size(self->hotkey_pressed) > 0;
}

static void cancel_all_x11_release_timers(MyApplication* self) {
  if (self->hotkey_pending_release == nullptr) {
    return;
  }
  GHashTableIter iter;
  gpointer value = nullptr;
  g_hash_table_iter_init(&iter, self->hotkey_pending_release);
  while (g_hash_table_iter_next(&iter, nullptr, &value)) {
    const guint timer_id = GPOINTER_TO_UINT(value);
    if (timer_id != 0) {
      g_source_remove(timer_id);
    }
  }
  g_hash_table_remove_all(self->hotkey_pending_release);
}

static void release_pressed_hotkeys(MyApplication* self) {
  cancel_all_x11_release_timers(self);
  if (self->hotkey_pressed != nullptr) {
    GHashTableIter iter;
    gpointer key = nullptr;
    g_hash_table_iter_init(&iter, self->hotkey_pressed);
    while (g_hash_table_iter_next(&iter, &key, nullptr)) {
      emit_hotkey_event(self, static_cast<const gchar*>(key), FALSE);
    }
    g_hash_table_remove_all(self->hotkey_pressed);
  }
  if (self->hotkey_pressed_by_keycode != nullptr) {
    g_hash_table_remove_all(self->hotkey_pressed_by_keycode);
  }
  if (self->hotkey_bindings != nullptr) {
    g_hash_table_remove_all(self->hotkey_bindings);
  }
}

static FlValue* make_sync_status_map(MyApplication* self, const gchar* reason,
                                     gboolean ok, gboolean has_code, int code) {
  g_autoptr(FlValue) statuses = fl_value_new_map();
  if (self->hotkey_bindings == nullptr) {
    return fl_value_ref(statuses);
  }
  GHashTableIter iter;
  gpointer key = nullptr;
  g_hash_table_iter_init(&iter, self->hotkey_bindings);
  while (g_hash_table_iter_next(&iter, &key, nullptr)) {
    fl_value_set_string_take(
        statuses, static_cast<const gchar*>(key),
        make_hotkey_result(ok, reason, has_code, code));
  }
  return fl_value_ref(statuses);
}

static gboolean is_wayland_session_env() {
  const gchar* session_type = g_getenv("XDG_SESSION_TYPE");
  if (session_type != nullptr &&
      g_ascii_strcasecmp(session_type, "wayland") == 0) {
    return TRUE;
  }
  const gchar* wayland_display = g_getenv("WAYLAND_DISPLAY");
  return wayland_display != nullptr && wayland_display[0] != '\0';
}

static LinuxSessionBackend detect_session_backend() {
  GdkDisplay* display = gdk_display_get_default();
#ifdef GDK_WINDOWING_WAYLAND
  if (display != nullptr && GDK_IS_WAYLAND_DISPLAY(display)) {
    return LinuxSessionBackend::kWayland;
  }
#endif
#ifdef GDK_WINDOWING_X11
  if (display != nullptr && GDK_IS_X11_DISPLAY(display)) {
    return is_wayland_session_env() ? LinuxSessionBackend::kXWayland
                                    : LinuxSessionBackend::kPureX11;
  }
#endif
  return is_wayland_session_env() ? LinuxSessionBackend::kWayland
                                  : LinuxSessionBackend::kUnknown;
}

#ifdef GDK_WINDOWING_X11
namespace {

constexpr guint kX11MouseButton4 = 8u;
constexpr guint kX11MouseButton5 = 9u;

int g_hotkey_x11_error_code = 0;

int hotkey_x11_error_handler(Display*, XErrorEvent* event) {
  if (g_hotkey_x11_error_code == 0 && event != nullptr) {
    g_hotkey_x11_error_code = event->error_code;
  }
  return 0;
}

// 写入 root window 上 XIAllMasterDevices 的现有掩码（若存在），避免覆盖 GDK 自身的掩码。
void copy_existing_xi_master_mask(Display* xdisplay, Window root,
                                  unsigned char* out_mask, size_t out_len) {
  memset(out_mask, 0, out_len);
  int num_masks = 0;
  XIEventMask* existing = XIGetSelectedEvents(xdisplay, root, &num_masks);
  if (existing == nullptr) {
    return;
  }
  for (int i = 0; i < num_masks; ++i) {
    if (existing[i].deviceid == XIAllMasterDevices &&
        existing[i].mask != nullptr && existing[i].mask_len > 0) {
      const size_t copy_len =
          static_cast<size_t>(existing[i].mask_len) < out_len
              ? static_cast<size_t>(existing[i].mask_len)
              : out_len;
      memcpy(out_mask, existing[i].mask, copy_len);
      break;
    }
  }
  XFree(existing);
}

guint query_x11_modifier_mask(Display* xdisplay) {
  if (xdisplay == nullptr) {
    return 0;
  }
  XkbStateRec state;
  memset(&state, 0, sizeof(state));
  if (XkbGetState(xdisplay, XkbUseCoreKbd, &state) != Success) {
    return 0;
  }
  guint mask = 0;
  if ((state.mods & ControlMask) != 0) {
    mask |= kModifierCtrl;
  }
  if ((state.mods & ShiftMask) != 0) {
    mask |= kModifierShift;
  }
  if ((state.mods & Mod1Mask) != 0) {
    mask |= kModifierAlt;
  }
  if ((state.mods & Mod4Mask) != 0) {
    mask |= kModifierMeta;
  }
  return mask;
}

struct X11PendingReleaseData {
  MyApplication* app;
  guint keycode;
};

}  // namespace

static HotkeyBindingEntry* find_hotkey_binding(MyApplication* self,
                                               guint keycode,
                                               guint modifiers) {
  if (self->hotkey_bindings == nullptr) {
    return nullptr;
  }
  GHashTableIter iter;
  gpointer value = nullptr;
  g_hash_table_iter_init(&iter, self->hotkey_bindings);
  while (g_hash_table_iter_next(&iter, nullptr, &value)) {
    auto* entry = static_cast<HotkeyBindingEntry*>(value);
    if (entry->keycode == keycode && entry->modifiers == modifiers) {
      return entry;
    }
  }
  return nullptr;
}

static void cancel_x11_release_timer_for_keycode(MyApplication* self,
                                                 guint keycode) {
  if (self->hotkey_pending_release == nullptr) {
    return;
  }
  gpointer key_ptr = GUINT_TO_POINTER(keycode);
  gpointer val_ptr =
      g_hash_table_lookup(self->hotkey_pending_release, key_ptr);
  if (val_ptr != nullptr) {
    const guint timer_id = GPOINTER_TO_UINT(val_ptr);
    g_hash_table_remove(self->hotkey_pending_release, key_ptr);
    if (timer_id != 0) {
      g_source_remove(timer_id);
    }
  }
}

static gboolean hotkey_x11_release_timer_cb(gpointer user_data) {
  auto* data = static_cast<X11PendingReleaseData*>(user_data);
  MyApplication* self = data->app;
  const guint keycode = data->keycode;
  gpointer key_ptr = GUINT_TO_POINTER(keycode);
  if (self->hotkey_pending_release != nullptr) {
    g_hash_table_remove(self->hotkey_pending_release, key_ptr);
  }
  if (self->hotkey_pressed_by_keycode != nullptr) {
    g_autofree gchar* id = g_strdup(static_cast<const gchar*>(
        g_hash_table_lookup(self->hotkey_pressed_by_keycode, key_ptr)));
    if (id != nullptr) {
      g_hash_table_remove(self->hotkey_pressed_by_keycode, key_ptr);
      if (self->hotkey_pressed != nullptr) {
        g_hash_table_remove(self->hotkey_pressed, id);
      }
      emit_hotkey_event(self, id, FALSE);
    }
  }
  return G_SOURCE_REMOVE;
}

static GdkFilterReturn hotkey_x11_filter(GdkXEvent* xevent, GdkEvent*,
                                         gpointer data) {
  auto* self = MY_APPLICATION(data);
  if (self->hotkey_bindings == nullptr ||
      g_hash_table_size(self->hotkey_bindings) == 0 ||
      (self->hotkey_channel == nullptr && !self->engine_unloaded) ||
      self->hotkey_xi_opcode < 0) {
    return GDK_FILTER_CONTINUE;
  }
  auto* xev = static_cast<XEvent*>(xevent);
  if (xev->type != GenericEvent) {
    return GDK_FILTER_CONTINUE;
  }
  XGenericEventCookie* cookie = &xev->xcookie;
  if (cookie->extension != self->hotkey_xi_opcode ||
      (cookie->evtype != XI_RawKeyPress &&
       cookie->evtype != XI_RawKeyRelease &&
       cookie->evtype != XI_RawButtonPress &&
       cookie->evtype != XI_RawButtonRelease)) {
    return GDK_FILTER_CONTINUE;
  }

  Display* xdisplay = cookie->display;
  if (xdisplay == nullptr) {
    GdkDisplay* display = gdk_display_get_default();
    if (display != nullptr && GDK_IS_X11_DISPLAY(display)) {
      xdisplay = gdk_x11_display_get_xdisplay(display);
    }
  }
  gboolean owns_event_data = FALSE;
  if (cookie->data == nullptr) {
    if (xdisplay == nullptr || !XGetEventData(xdisplay, cookie)) {
      return GDK_FILTER_CONTINUE;
    }
    owns_event_data = TRUE;
  }

  const auto* raw = static_cast<const XIRawEvent*>(cookie->data);
  if (raw != nullptr) {
    if (cookie->evtype == XI_RawButtonPress ||
        cookie->evtype == XI_RawButtonRelease) {
      const guint button = static_cast<guint>(raw->detail);
      if (button == kX11MouseButton4 || button == kX11MouseButton5) {
        const guint code = kMouseCodeNamespace | button;
        gpointer code_ptr = GUINT_TO_POINTER(code);
        if (cookie->evtype == XI_RawButtonPress) {
          if (g_hash_table_lookup(self->hotkey_pressed_by_keycode, code_ptr) ==
              nullptr) {
            const guint modifiers = query_x11_modifier_mask(xdisplay);
            HotkeyBindingEntry* binding =
                find_hotkey_binding(self, code, modifiers);
            if (binding != nullptr &&
                !g_hash_table_contains(self->hotkey_pressed, binding->id)) {
              g_hash_table_insert(self->hotkey_pressed, g_strdup(binding->id),
                                  GINT_TO_POINTER(1));
              g_hash_table_insert(self->hotkey_pressed_by_keycode, code_ptr,
                                  g_strdup(binding->id));
              emit_hotkey_event(self, binding->id, TRUE);
            }
          }
        } else {
          // 鼠标按钮无键盘自动连发伪松开，直接清理状态并派发 onKeyUp。
          g_autofree gchar* id = g_strdup(static_cast<const gchar*>(
              g_hash_table_lookup(self->hotkey_pressed_by_keycode, code_ptr)));
          if (id != nullptr) {
            g_hash_table_remove(self->hotkey_pressed_by_keycode, code_ptr);
            if (self->hotkey_pressed != nullptr) {
              g_hash_table_remove(self->hotkey_pressed, id);
            }
            emit_hotkey_event(self, id, FALSE);
          }
        }
      }
    } else {
      const guint keycode = static_cast<guint>(raw->detail);
      if (cookie->evtype == XI_RawKeyPress) {
        const gchar* pressed = static_cast<const gchar*>(
            g_hash_table_lookup(self->hotkey_pressed_by_keycode,
                                GUINT_TO_POINTER(keycode)));
        if (pressed != nullptr) {
          // X11 连发在 Press 前可能紧跟伪 Release；取消待确认释放以吞掉伪松开。
          cancel_x11_release_timer_for_keycode(self, keycode);
        } else {
          const guint modifiers = query_x11_modifier_mask(xdisplay);
          HotkeyBindingEntry* binding =
              find_hotkey_binding(self, keycode, modifiers);
          if (binding != nullptr &&
              !g_hash_table_contains(self->hotkey_pressed, binding->id)) {
            g_hash_table_insert(self->hotkey_pressed, g_strdup(binding->id),
                                GINT_TO_POINTER(1));
            g_hash_table_insert(self->hotkey_pressed_by_keycode,
                                GUINT_TO_POINTER(keycode),
                                g_strdup(binding->id));
            emit_hotkey_event(self, binding->id, TRUE);
          }
        }
      } else if (cookie->evtype == XI_RawKeyRelease) {
        const gchar* pressed = static_cast<const gchar*>(
            g_hash_table_lookup(self->hotkey_pressed_by_keycode,
                                GUINT_TO_POINTER(keycode)));
        if (pressed != nullptr) {
          cancel_x11_release_timer_for_keycode(self, keycode);
          auto* pending = g_new0(X11PendingReleaseData, 1);
          pending->app = self;
          pending->keycode = keycode;
          const guint timer_id = g_timeout_add_full(
              G_PRIORITY_DEFAULT, 20, hotkey_x11_release_timer_cb, pending,
              g_free);
          g_hash_table_replace(self->hotkey_pending_release,
                               GUINT_TO_POINTER(keycode),
                               GUINT_TO_POINTER(timer_id));
        }
      }
    }
  }

  if (owns_event_data) {
    XFreeEventData(xdisplay, cookie);
  }
  return GDK_FILTER_CONTINUE;
}

static void unregister_x11_hotkey(MyApplication* self) {
  cancel_all_x11_release_timers(self);
  if (self->hotkey_x11_filter_installed) {
    gdk_window_remove_filter(nullptr, hotkey_x11_filter, self);
    self->hotkey_x11_filter_installed = FALSE;
  }
  if (self->hotkey_x11_events_selected) {
    GdkDisplay* display = gdk_display_get_default();
    if (display != nullptr && GDK_IS_X11_DISPLAY(display)) {
      Display* xdisplay = gdk_x11_display_get_xdisplay(display);
      Window root = XDefaultRootWindow(xdisplay);
      unsigned char mask_bytes[XIMaskLen(XI_LASTEVENT)];
      copy_existing_xi_master_mask(xdisplay, root, mask_bytes,
                                   sizeof(mask_bytes));
      XIClearMask(mask_bytes, XI_RawKeyPress);
      XIClearMask(mask_bytes, XI_RawKeyRelease);
      XIClearMask(mask_bytes, XI_RawButtonPress);
      XIClearMask(mask_bytes, XI_RawButtonRelease);

      XIEventMask evmask;
      evmask.deviceid = XIAllMasterDevices;
      evmask.mask_len = sizeof(mask_bytes);
      evmask.mask = mask_bytes;

      g_hotkey_x11_error_code = 0;
      XErrorHandler prev = XSetErrorHandler(hotkey_x11_error_handler);
      XISelectEvents(xdisplay, root, &evmask, 1);
      XSync(xdisplay, False);
      XSetErrorHandler(prev);
    }
    self->hotkey_x11_events_selected = FALSE;
  }
}

static FlValue* sync_x11_hotkeys(MyApplication* self) {
  GdkDisplay* display = gdk_display_get_default();
  if (display == nullptr || !GDK_IS_X11_DISPLAY(display)) {
    return make_sync_status_map(self, "unsupportedPlatform", FALSE, FALSE, 0);
  }
  Display* xdisplay = gdk_x11_display_get_xdisplay(display);

  int xi_opcode = -1;
  int xi_event = 0;
  int xi_error = 0;
  if (!XQueryExtension(xdisplay, "XInputExtension", &xi_opcode, &xi_event,
                       &xi_error)) {
    return make_sync_status_map(self, "unsupportedPlatform", FALSE, FALSE, 0);
  }
  int major = 2;
  int minor = 0;
  if (XIQueryVersion(xdisplay, &major, &minor) != Success || major < 2) {
    return make_sync_status_map(self, "unsupportedPlatform", FALSE, FALSE, 0);
  }

  gboolean has_keyboard = FALSE;
  gboolean has_mouse = FALSE;
  if (self->hotkey_bindings != nullptr) {
    GHashTableIter iter;
    gpointer value = nullptr;
    g_hash_table_iter_init(&iter, self->hotkey_bindings);
    while (g_hash_table_iter_next(&iter, nullptr, &value)) {
      const auto* entry = static_cast<const HotkeyBindingEntry*>(value);
      if (entry->keycode >= kMouseCodeNamespace) {
        has_mouse = TRUE;
      } else {
        has_keyboard = TRUE;
      }
    }
  }

  Window root = XDefaultRootWindow(xdisplay);
  unsigned char mask_bytes[XIMaskLen(XI_LASTEVENT)];
  copy_existing_xi_master_mask(xdisplay, root, mask_bytes, sizeof(mask_bytes));
  XIClearMask(mask_bytes, XI_RawKeyPress);
  XIClearMask(mask_bytes, XI_RawKeyRelease);
  XIClearMask(mask_bytes, XI_RawButtonPress);
  XIClearMask(mask_bytes, XI_RawButtonRelease);
  if (has_keyboard) {
    XISetMask(mask_bytes, XI_RawKeyPress);
    XISetMask(mask_bytes, XI_RawKeyRelease);
  }
  if (has_mouse) {
    XISetMask(mask_bytes, XI_RawButtonPress);
    XISetMask(mask_bytes, XI_RawButtonRelease);
  }

  XIEventMask evmask;
  evmask.deviceid = XIAllMasterDevices;
  evmask.mask_len = sizeof(mask_bytes);
  evmask.mask = mask_bytes;

  g_hotkey_x11_error_code = 0;
  XErrorHandler previous_handler = XSetErrorHandler(hotkey_x11_error_handler);
  XISelectEvents(xdisplay, root, &evmask, 1);
  XSync(xdisplay, False);
  XSetErrorHandler(previous_handler);
  if (g_hotkey_x11_error_code != 0) {
    return make_sync_status_map(self, "failed", FALSE, TRUE,
                                g_hotkey_x11_error_code);
  }

  self->hotkey_xi_opcode = xi_opcode;
  self->hotkey_x11_events_selected = TRUE;
  if (!self->hotkey_x11_filter_installed) {
    gdk_window_add_filter(nullptr, hotkey_x11_filter, self);
    self->hotkey_x11_filter_installed = TRUE;
  }
  return make_sync_status_map(self, "registered", TRUE, FALSE, 0);
}
#endif

// 将 lib/core/hotkeys.dart 中的 X11 keycode (evdev + 8) 映射为
// XDG GlobalShortcuts preferred_trigger 键名。
static const gchar* keycode_to_portal_trigger(guint keycode) {
  switch (keycode) {
    case 38: return "a";
    case 56: return "b";
    case 54: return "c";
    case 40: return "d";
    case 26: return "e";
    case 41: return "f";
    case 42: return "g";
    case 43: return "h";
    case 31: return "i";
    case 44: return "j";
    case 45: return "k";
    case 46: return "l";
    case 58: return "m";
    case 57: return "n";
    case 32: return "o";
    case 33: return "p";
    case 24: return "q";
    case 27: return "r";
    case 39: return "s";
    case 28: return "t";
    case 30: return "u";
    case 55: return "v";
    case 25: return "w";
    case 53: return "x";
    case 29: return "y";
    case 52: return "z";
    case 19: return "0";
    case 10: return "1";
    case 11: return "2";
    case 12: return "3";
    case 13: return "4";
    case 14: return "5";
    case 15: return "6";
    case 16: return "7";
    case 17: return "8";
    case 18: return "9";
    case 67: return "F1";
    case 68: return "F2";
    case 69: return "F3";
    case 70: return "F4";
    case 71: return "F5";
    case 72: return "F6";
    case 73: return "F7";
    case 74: return "F8";
    case 75: return "F9";
    case 76: return "F10";
    case 95: return "F11";
    case 96: return "F12";
    case 191: return "F13";
    case 192: return "F14";
    case 193: return "F15";
    case 194: return "F16";
    case 195: return "F17";
    case 196: return "F18";
    case 197: return "F19";
    case 198: return "F20";
    case 199: return "F21";
    case 200: return "F22";
    case 201: return "F23";
    case 202: return "F24";
    case 90: return "KP_0";
    case 87: return "KP_1";
    case 88: return "KP_2";
    case 89: return "KP_3";
    case 83: return "KP_4";
    case 84: return "KP_5";
    case 85: return "KP_6";
    case 79: return "KP_7";
    case 80: return "KP_8";
    case 81: return "KP_9";
    case 91: return "KP_Decimal";
    case 106: return "KP_Divide";
    case 63: return "KP_Multiply";
    case 82: return "KP_Subtract";
    case 86: return "KP_Add";
    case 104: return "KP_Enter";
    case 125: return "KP_Equal";
    case 65: return "space";
    case 66: return "Caps_Lock";
    case 118: return "Insert";
    case 127: return "Delete";
    case 110: return "Home";
    case 115: return "End";
    case 112: return "Prior";
    case 117: return "Next";
    case 49: return "grave";
    case 20: return "minus";
    case 21: return "equal";
    case 34: return "bracketleft";
    case 35: return "bracketright";
    case 51: return "backslash";
    case 47: return "semicolon";
    case 48: return "apostrophe";
    case 59: return "comma";
    case 60: return "period";
    case 61: return "slash";
    default: return nullptr;
  }
}

static gchar* portal_trigger_with_modifiers(guint keycode, guint modifiers) {
  const gchar* trigger = keycode_to_portal_trigger(keycode);
  if (trigger == nullptr) {
    return nullptr;
  }
  GString* text = g_string_new(nullptr);
  if ((modifiers & kModifierCtrl) != 0) {
    g_string_append(text, "CTRL+");
  }
  if ((modifiers & kModifierAlt) != 0) {
    g_string_append(text, "ALT+");
  }
  if ((modifiers & kModifierShift) != 0) {
    g_string_append(text, "SHIFT+");
  }
  if ((modifiers & kModifierMeta) != 0) {
    g_string_append(text, "LOGO+");
  }
  g_string_append(text, trigger);
  return g_string_free(text, FALSE);
}

struct PortalOpData {
  GWeakRef app_ref;
  guint generation;
  gchar* expected_request_path;
};

static PortalOpData* portal_op_data_new(MyApplication* self, guint generation) {
  auto* data = g_new0(PortalOpData, 1);
  g_weak_ref_init(&data->app_ref, self);
  data->generation = generation;
  return data;
}

static void portal_op_data_free(gpointer ptr) {
  auto* data = static_cast<PortalOpData*>(ptr);
  if (data == nullptr) {
    return;
  }
  g_weak_ref_clear(&data->app_ref);
  g_free(data->expected_request_path);
  g_free(data);
}

static void unsubscribe_portal_signals(MyApplication* self) {
  if (self->portal_bus != nullptr) {
    if (self->portal_response_sub_id != 0) {
      g_dbus_connection_signal_unsubscribe(self->portal_bus,
                                           self->portal_response_sub_id);
      self->portal_response_sub_id = 0;
    }
    if (self->portal_activated_sub_id != 0) {
      g_dbus_connection_signal_unsubscribe(self->portal_bus,
                                           self->portal_activated_sub_id);
      self->portal_activated_sub_id = 0;
    }
    if (self->portal_deactivated_sub_id != 0) {
      g_dbus_connection_signal_unsubscribe(self->portal_bus,
                                           self->portal_deactivated_sub_id);
      self->portal_deactivated_sub_id = 0;
    }
  } else {
    self->portal_response_sub_id = 0;
    self->portal_activated_sub_id = 0;
    self->portal_deactivated_sub_id = 0;
  }
}

static void respond_hotkey_call(FlMethodCall* call, FlValue* value) {
  g_autoptr(FlValue) owned_value = value;
  g_autoptr(FlMethodResponse) response =
      FL_METHOD_RESPONSE(fl_method_success_response_new(owned_value));
  if (!fl_method_call_respond(call, response, nullptr)) {
    g_warning("flspeak/global_hotkey: failed to respond to method call");
  }
}

static void unregister_portal_hotkey(MyApplication* self,
                                     gboolean cancel_pending) {
  self->portal_generation++;
  if (self->portal_cancellable != nullptr) {
    g_cancellable_cancel(self->portal_cancellable);
    g_clear_object(&self->portal_cancellable);
  }
  unsubscribe_portal_signals(self);
  if (cancel_pending && self->portal_sync_pending_call != nullptr) {
    FlMethodCall* pending = self->portal_sync_pending_call;
    self->portal_sync_pending_call = nullptr;
    g_autoptr(FlValue) statuses =
        make_sync_status_map(self, "failed", FALSE, FALSE, 0);
    if (!self->engine_unloaded && self->hotkey_channel != nullptr) {
      respond_hotkey_call(pending, fl_value_ref(statuses));
    }
    g_object_unref(pending);
  }
  if (self->portal_session_handle != nullptr) {
    if (self->portal_bus != nullptr) {
      g_dbus_connection_call(
          self->portal_bus, kPortalBusName, self->portal_session_handle,
          kPortalSessionIface, "Close", nullptr, nullptr,
          G_DBUS_CALL_FLAGS_NONE, -1, nullptr, nullptr, nullptr);
    }
    g_clear_pointer(&self->portal_session_handle, g_free);
  }
  g_clear_object(&self->portal_bus);
}

static void finish_portal_registration(MyApplication* self, gboolean ok,
                                       const gchar* reason, gboolean has_code,
                                       int code) {
  FlMethodCall* sync_pending = self->portal_sync_pending_call;
  self->portal_sync_pending_call = nullptr;
  if (!ok) {
    unregister_portal_hotkey(self, FALSE);
  }
  if (sync_pending != nullptr) {
    g_autoptr(FlValue) statuses = fl_value_new_map();
    if (self->hotkey_bindings != nullptr) {
      GHashTableIter iter;
      gpointer key = nullptr;
      g_hash_table_iter_init(&iter, self->hotkey_bindings);
      while (g_hash_table_iter_next(&iter, &key, nullptr)) {
        const gchar* id = static_cast<const gchar*>(key);
        const gchar* failure =
            self->portal_sync_failures != nullptr
                ? static_cast<const gchar*>(
                      g_hash_table_lookup(self->portal_sync_failures, id))
                : nullptr;
        if (failure != nullptr) {
          fl_value_set_string_take(
              statuses, id, make_hotkey_result(FALSE, failure, FALSE, 0));
        } else if (ok) {
          fl_value_set_string_take(
              statuses, id, make_hotkey_result(TRUE, "registered", FALSE, 0));
        } else {
          fl_value_set_string_take(
              statuses, id,
              make_hotkey_result(FALSE, reason, has_code, code));
        }
      }
    }
    if (!self->engine_unloaded && self->hotkey_channel != nullptr) {
      respond_hotkey_call(sync_pending, fl_value_ref(statuses));
    }
    g_object_unref(sync_pending);
  }
}

static void unregister_hotkey(MyApplication* self) {
#ifdef GDK_WINDOWING_X11
  unregister_x11_hotkey(self);
#endif
  unregister_portal_hotkey(self, TRUE);
  release_pressed_hotkeys(self);
}

static gchar* make_portal_request_path(GDBusConnection* bus,
                                       const gchar* handle_token) {
  const gchar* unique = g_dbus_connection_get_unique_name(bus);
  if (unique == nullptr || handle_token == nullptr) {
    return nullptr;
  }
  const gchar* raw = unique[0] == ':' ? unique + 1 : unique;
  g_autofree gchar* sender = g_strdup(raw);
  for (gchar* p = sender; *p != '\0'; ++p) {
    if (*p == '.') {
      *p = '_';
    }
  }
  return g_strdup_printf("/org/freedesktop/portal/desktop/request/%s/%s",
                         sender, handle_token);
}

static MyApplication* acquire_app_weak(GWeakRef* ref) {
  gpointer raw = g_weak_ref_get(ref);
  return raw != nullptr ? MY_APPLICATION(raw) : nullptr;
}

static void portal_shortcut_signal_cb(GDBusConnection*, const gchar*,
                                      const gchar*, const gchar*,
                                      const gchar* signal_name,
                                      GVariant* parameters,
                                      gpointer user_data) {
  auto* self = MY_APPLICATION(user_data);
  if (self->portal_session_handle == nullptr ||
      (self->hotkey_channel == nullptr && !self->engine_unloaded) ||
      parameters == nullptr ||
      !g_variant_is_of_type(parameters, G_VARIANT_TYPE("(osta{sv})"))) {
    return;
  }
  const gchar* session_handle = nullptr;
  const gchar* shortcut_id = nullptr;
  g_variant_get(parameters, "(&o&st@a{sv})", &session_handle, &shortcut_id,
                nullptr, nullptr);
  if (g_strcmp0(session_handle, self->portal_session_handle) != 0) {
    return;
  }
  if (self->hotkey_bindings == nullptr ||
      !g_hash_table_contains(self->hotkey_bindings, shortcut_id)) {
    return;
  }
  if (g_strcmp0(signal_name, "Activated") == 0) {
    if (self->hotkey_pressed != nullptr) {
      if (g_hash_table_contains(self->hotkey_pressed, shortcut_id)) {
        return;
      }
      g_hash_table_insert(self->hotkey_pressed, g_strdup(shortcut_id),
                          GINT_TO_POINTER(1));
    }
    emit_hotkey_event(self, shortcut_id, TRUE);
  } else if (g_strcmp0(signal_name, "Deactivated") == 0) {
    if (self->hotkey_pressed == nullptr ||
        !g_hash_table_remove(self->hotkey_pressed, shortcut_id)) {
      return;
    }
    emit_hotkey_event(self, shortcut_id, FALSE);
  }
}

static void portal_bind_shortcuts_response_cb(GDBusConnection*, const gchar*,
                                              const gchar*, const gchar*,
                                              const gchar*,
                                              GVariant* parameters,
                                              gpointer user_data) {
  auto* op = static_cast<PortalOpData*>(user_data);
  g_autoptr(MyApplication) self = acquire_app_weak(&op->app_ref);
  if (self == nullptr || op->generation != self->portal_generation) {
    return;
  }
  if (self->portal_bus != nullptr && self->portal_response_sub_id != 0) {
    g_dbus_connection_signal_unsubscribe(self->portal_bus,
                                         self->portal_response_sub_id);
    self->portal_response_sub_id = 0;
  }
  if (parameters == nullptr ||
      !g_variant_is_of_type(parameters, G_VARIANT_TYPE("(ua{sv})"))) {
    finish_portal_registration(self, FALSE, "failed", FALSE, 0);
    return;
  }
  guint32 response_code = 2;
  g_variant_get(parameters, "(u@a{sv})", &response_code, nullptr);
  if (response_code == 0) {
    finish_portal_registration(self, TRUE, "registered", FALSE, 0);
  } else if (response_code == 1) {
    finish_portal_registration(self, FALSE, "permissionDenied", TRUE, 1);
  } else {
    finish_portal_registration(self, FALSE, "failed", TRUE,
                               static_cast<int>(response_code));
  }
}

static void portal_bind_shortcuts_reply_cb(GObject* source_object,
                                           GAsyncResult* res,
                                           gpointer user_data) {
  PortalOpData* op = static_cast<PortalOpData*>(user_data);
  g_autoptr(MyApplication) self = acquire_app_weak(&op->app_ref);
  g_autoptr(GError) error = nullptr;
  g_autoptr(GVariant) reply = g_dbus_connection_call_finish(
      G_DBUS_CONNECTION(source_object), res, &error);
  if (self == nullptr || op->generation != self->portal_generation) {
    portal_op_data_free(op);
    return;
  }
  if (error != nullptr) {
    const int code = error->code;
    portal_op_data_free(op);
    finish_portal_registration(self, FALSE, "failed", TRUE, code);
    return;
  }
  if (reply != nullptr && self->portal_sync_pending_call != nullptr) {
    const gchar* actual_path = nullptr;
    g_variant_get(reply, "(&o)", &actual_path);
    if (actual_path != nullptr &&
        g_strcmp0(actual_path, op->expected_request_path) != 0 &&
        self->portal_bus != nullptr) {
      if (self->portal_response_sub_id != 0) {
        g_dbus_connection_signal_unsubscribe(self->portal_bus,
                                             self->portal_response_sub_id);
      }
      auto* sig_op = portal_op_data_new(self, op->generation);
      self->portal_response_sub_id = g_dbus_connection_signal_subscribe(
          self->portal_bus, kPortalBusName, kPortalRequestIface, "Response",
          actual_path, nullptr, G_DBUS_SIGNAL_FLAGS_NO_MATCH_RULE,
          portal_bind_shortcuts_response_cb, sig_op, portal_op_data_free);
    }
  }
  portal_op_data_free(op);
}

static void portal_send_bind_shortcuts(MyApplication* self, guint generation) {
  if (self->portal_session_handle == nullptr || self->portal_bus == nullptr) {
    finish_portal_registration(self, FALSE, "failed", FALSE, 0);
    return;
  }

  GVariantBuilder shortcuts;
  g_variant_builder_init(&shortcuts, G_VARIANT_TYPE("a(sa{sv})"));
  guint valid_count = 0;
  if (self->hotkey_bindings != nullptr) {
    GHashTableIter iter;
    gpointer key = nullptr;
    gpointer value = nullptr;
    g_hash_table_iter_init(&iter, self->hotkey_bindings);
    while (g_hash_table_iter_next(&iter, &key, &value)) {
      auto* entry = static_cast<HotkeyBindingEntry*>(value);
      if (entry->keycode >= kMouseCodeNamespace) {
        if (self->portal_sync_failures != nullptr) {
          g_hash_table_replace(self->portal_sync_failures, g_strdup(entry->id),
                               g_strdup("unsupportedPlatform"));
        }
        continue;
      }
      g_autofree gchar* action_trigger =
          portal_trigger_with_modifiers(entry->keycode, entry->modifiers);
      if (action_trigger == nullptr) {
        if (self->portal_sync_failures != nullptr) {
          g_hash_table_replace(self->portal_sync_failures, g_strdup(entry->id),
                               g_strdup("unsupportedKey"));
        }
        continue;
      }
      GVariantBuilder shortcut_opts;
      g_variant_builder_init(&shortcut_opts, G_VARIANT_TYPE_VARDICT);
      g_variant_builder_add(&shortcut_opts, "{sv}", "description",
                            g_variant_new_string(entry->id));
      g_variant_builder_add(&shortcut_opts, "{sv}", "preferred_trigger",
                            g_variant_new_string(action_trigger));
      g_variant_builder_add(&shortcuts, "(sa{sv})", entry->id, &shortcut_opts);
      valid_count++;
    }
  }
  if (valid_count == 0) {
    g_variant_builder_clear(&shortcuts);
    // finish_portal_registration(!ok) 会关闭既有 portal_session_handle 并按逐动作失败原因返回。
    finish_portal_registration(self, FALSE, "unsupportedPlatform", FALSE, 0);
    return;
  }

  g_autofree gchar* req_token =
      g_strdup_printf("flspeak_req_%u", ++self->portal_token_counter);
  g_autofree gchar* expected_path =
      make_portal_request_path(self->portal_bus, req_token);
  if (expected_path == nullptr) {
    g_variant_builder_clear(&shortcuts);
    finish_portal_registration(self, FALSE, "failed", FALSE, 0);
    return;
  }

  auto* sig_op = portal_op_data_new(self, generation);
  sig_op->expected_request_path = g_strdup(expected_path);
  self->portal_response_sub_id = g_dbus_connection_signal_subscribe(
      self->portal_bus, kPortalBusName, kPortalRequestIface, "Response",
      expected_path, nullptr, G_DBUS_SIGNAL_FLAGS_NO_MATCH_RULE,
      portal_bind_shortcuts_response_cb, sig_op, portal_op_data_free);

  GVariantBuilder options;
  g_variant_builder_init(&options, G_VARIANT_TYPE_VARDICT);
  g_variant_builder_add(&options, "{sv}", "handle_token",
                        g_variant_new_string(req_token));

  auto* call_op = portal_op_data_new(self, generation);
  call_op->expected_request_path = g_strdup(expected_path);
  g_dbus_connection_call(
      self->portal_bus, kPortalBusName, kPortalObjectPath,
      kPortalGlobalShortcutsIface, "BindShortcuts",
      g_variant_new("(oa(sa{sv})sa{sv})", self->portal_session_handle,
                    &shortcuts, "", &options),
      G_VARIANT_TYPE("(o)"), G_DBUS_CALL_FLAGS_NONE, -1,
      self->portal_cancellable, portal_bind_shortcuts_reply_cb, call_op);
}

static void portal_create_session_response_cb(GDBusConnection*, const gchar*,
                                              const gchar*, const gchar*,
                                              const gchar*,
                                              GVariant* parameters,
                                              gpointer user_data) {
  auto* op = static_cast<PortalOpData*>(user_data);
  g_autoptr(MyApplication) self = acquire_app_weak(&op->app_ref);
  if (self == nullptr || op->generation != self->portal_generation) {
    return;
  }
  if (self->portal_bus != nullptr && self->portal_response_sub_id != 0) {
    g_dbus_connection_signal_unsubscribe(self->portal_bus,
                                         self->portal_response_sub_id);
    self->portal_response_sub_id = 0;
  }
  if (parameters == nullptr ||
      !g_variant_is_of_type(parameters, G_VARIANT_TYPE("(ua{sv})"))) {
    finish_portal_registration(self, FALSE, "failed", FALSE, 0);
    return;
  }
  guint32 response_code = 2;
  g_autoptr(GVariant) results = nullptr;
  g_variant_get(parameters, "(u@a{sv})", &response_code, &results);
  if (response_code == 1) {
    finish_portal_registration(self, FALSE, "permissionDenied", TRUE, 1);
    return;
  }
  if (response_code != 0) {
    finish_portal_registration(self, FALSE, "failed", TRUE,
                               static_cast<int>(response_code));
    return;
  }

  g_autoptr(GVariant) session_val =
      results != nullptr
          ? g_variant_lookup_value(results, "session_handle", nullptr)
          : nullptr;
  const gchar* session_handle = nullptr;
  if (session_val != nullptr &&
      (g_variant_is_of_type(session_val, G_VARIANT_TYPE_STRING) ||
       g_variant_is_of_type(session_val, G_VARIANT_TYPE_OBJECT_PATH))) {
    session_handle = g_variant_get_string(session_val, nullptr);
  }
  if (session_handle == nullptr || !g_variant_is_object_path(session_handle)) {
    finish_portal_registration(self, FALSE, "failed", FALSE, 0);
    return;
  }
  g_free(self->portal_session_handle);
  self->portal_session_handle = g_strdup(session_handle);
  portal_send_bind_shortcuts(self, op->generation);
}

static void portal_create_session_reply_cb(GObject* source_object,
                                           GAsyncResult* res,
                                           gpointer user_data) {
  PortalOpData* op = static_cast<PortalOpData*>(user_data);
  g_autoptr(MyApplication) self = acquire_app_weak(&op->app_ref);
  g_autoptr(GError) error = nullptr;
  g_autoptr(GVariant) reply = g_dbus_connection_call_finish(
      G_DBUS_CONNECTION(source_object), res, &error);
  if (self == nullptr || op->generation != self->portal_generation) {
    portal_op_data_free(op);
    return;
  }
  if (error != nullptr) {
    const int code = error->code;
    portal_op_data_free(op);
    finish_portal_registration(self, FALSE, "failed", TRUE, code);
    return;
  }
  if (reply != nullptr && self->portal_session_handle == nullptr &&
      self->portal_sync_pending_call != nullptr) {
    const gchar* actual_path = nullptr;
    g_variant_get(reply, "(&o)", &actual_path);
    if (actual_path != nullptr &&
        g_strcmp0(actual_path, op->expected_request_path) != 0 &&
        self->portal_bus != nullptr) {
      if (self->portal_response_sub_id != 0) {
        g_dbus_connection_signal_unsubscribe(self->portal_bus,
                                             self->portal_response_sub_id);
      }
      auto* sig_op = portal_op_data_new(self, op->generation);
      self->portal_response_sub_id = g_dbus_connection_signal_subscribe(
          self->portal_bus, kPortalBusName, kPortalRequestIface, "Response",
          actual_path, nullptr, G_DBUS_SIGNAL_FLAGS_NO_MATCH_RULE,
          portal_create_session_response_cb, sig_op, portal_op_data_free);
    }
  }
  portal_op_data_free(op);
}

static void portal_probe_done_cb(GObject* source_object, GAsyncResult* res,
                                 gpointer user_data) {
  PortalOpData* op = static_cast<PortalOpData*>(user_data);
  g_autoptr(MyApplication) self = acquire_app_weak(&op->app_ref);
  g_autoptr(GError) error = nullptr;
  g_autoptr(GVariant) reply = g_dbus_connection_call_finish(
      G_DBUS_CONNECTION(source_object), res, &error);
  if (self == nullptr || op->generation != self->portal_generation) {
    portal_op_data_free(op);
    return;
  }
  guint32 version = 0;
  if (reply != nullptr) {
    g_autoptr(GVariant) inner = nullptr;
    g_variant_get(reply, "(v)", &inner);
    if (inner != nullptr &&
        g_variant_is_of_type(inner, G_VARIANT_TYPE_UINT32)) {
      version = g_variant_get_uint32(inner);
    }
  }
  if (error != nullptr || version < 1 || self->portal_bus == nullptr) {
    portal_op_data_free(op);
    finish_portal_registration(self, FALSE, "unsupportedPlatform", FALSE, 0);
    return;
  }

  self->portal_activated_sub_id = g_dbus_connection_signal_subscribe(
      self->portal_bus, kPortalBusName, kPortalGlobalShortcutsIface,
      "Activated", kPortalObjectPath, nullptr, G_DBUS_SIGNAL_FLAGS_NONE,
      portal_shortcut_signal_cb, self, nullptr);
  self->portal_deactivated_sub_id = g_dbus_connection_signal_subscribe(
      self->portal_bus, kPortalBusName, kPortalGlobalShortcutsIface,
      "Deactivated", kPortalObjectPath, nullptr, G_DBUS_SIGNAL_FLAGS_NONE,
      portal_shortcut_signal_cb, self, nullptr);

  g_autofree gchar* req_token =
      g_strdup_printf("flspeak_req_%u", ++self->portal_token_counter);
  g_autofree gchar* sess_token =
      g_strdup_printf("flspeak_sess_%u", ++self->portal_token_counter);
  g_autofree gchar* expected_path =
      make_portal_request_path(self->portal_bus, req_token);
  if (expected_path == nullptr) {
    portal_op_data_free(op);
    finish_portal_registration(self, FALSE, "failed", FALSE, 0);
    return;
  }

  auto* sig_op = portal_op_data_new(self, op->generation);
  sig_op->expected_request_path = g_strdup(expected_path);
  self->portal_response_sub_id = g_dbus_connection_signal_subscribe(
      self->portal_bus, kPortalBusName, kPortalRequestIface, "Response",
      expected_path, nullptr, G_DBUS_SIGNAL_FLAGS_NO_MATCH_RULE,
      portal_create_session_response_cb, sig_op, portal_op_data_free);

  GVariantBuilder options;
  g_variant_builder_init(&options, G_VARIANT_TYPE_VARDICT);
  g_variant_builder_add(&options, "{sv}", "handle_token",
                        g_variant_new_string(req_token));
  g_variant_builder_add(&options, "{sv}", "session_handle_token",
                        g_variant_new_string(sess_token));

  auto* call_op = portal_op_data_new(self, op->generation);
  call_op->expected_request_path = g_strdup(expected_path);
  portal_op_data_free(op);

  g_dbus_connection_call(
      self->portal_bus, kPortalBusName, kPortalObjectPath,
      kPortalGlobalShortcutsIface, "CreateSession",
      g_variant_new("(a{sv})", &options), G_VARIANT_TYPE("(o)"),
      G_DBUS_CALL_FLAGS_NONE, -1, self->portal_cancellable,
      portal_create_session_reply_cb, call_op);
}

static void portal_bus_ready_cb(GObject*, GAsyncResult* res,
                                gpointer user_data) {
  PortalOpData* op = static_cast<PortalOpData*>(user_data);
  g_autoptr(MyApplication) self = acquire_app_weak(&op->app_ref);
  g_autoptr(GError) error = nullptr;
  g_autoptr(GDBusConnection) bus = g_bus_get_finish(res, &error);
  if (self == nullptr || op->generation != self->portal_generation) {
    portal_op_data_free(op);
    return;
  }
  if (bus == nullptr || error != nullptr) {
    portal_op_data_free(op);
    finish_portal_registration(self, FALSE, "unsupportedPlatform", FALSE, 0);
    return;
  }

  self->portal_bus = G_DBUS_CONNECTION(g_object_ref(bus));
  g_dbus_connection_call(
      self->portal_bus, kPortalBusName, kPortalObjectPath,
      "org.freedesktop.DBus.Properties", "Get",
      g_variant_new("(ss)", kPortalGlobalShortcutsIface, "version"),
      G_VARIANT_TYPE("(v)"), G_DBUS_CALL_FLAGS_NONE, -1,
      self->portal_cancellable, portal_probe_done_cb, op);
}

static void start_portal_sync_registration(MyApplication* self,
                                           FlMethodCall* call) {
  self->portal_cancellable = g_cancellable_new();
  self->portal_sync_pending_call = FL_METHOD_CALL(g_object_ref(call));
  if (self->portal_sync_failures == nullptr) {
    self->portal_sync_failures =
        g_hash_table_new_full(g_str_hash, g_str_equal, g_free, g_free);
  } else {
    g_hash_table_remove_all(self->portal_sync_failures);
  }
  guint portal_bindable_count = 0;
  if (self->hotkey_bindings != nullptr) {
    GHashTableIter iter;
    gpointer value = nullptr;
    g_hash_table_iter_init(&iter, self->hotkey_bindings);
    while (g_hash_table_iter_next(&iter, nullptr, &value)) {
      const auto* entry = static_cast<const HotkeyBindingEntry*>(value);
      if (entry->keycode >= kMouseCodeNamespace) {
        g_hash_table_replace(self->portal_sync_failures, g_strdup(entry->id),
                             g_strdup("unsupportedPlatform"));
      } else if (keycode_to_portal_trigger(entry->keycode) == nullptr) {
        g_hash_table_replace(self->portal_sync_failures, g_strdup(entry->id),
                             g_strdup("unsupportedKey"));
      } else {
        portal_bindable_count++;
      }
    }
  }
  if (portal_bindable_count == 0) {
    // 全部绑定均无法走 Portal（如仅绑定鼠标侧键）：关闭任何残留会话并直接返回逐动作失败映射。
    finish_portal_registration(self, FALSE, "unsupportedPlatform", FALSE, 0);
    return;
  }
  auto* op = portal_op_data_new(self, self->portal_generation);
  g_bus_get(G_BUS_TYPE_SESSION, self->portal_cancellable, portal_bus_ready_cb,
            op);
}

static void hotkey_method_call_cb(FlMethodChannel*, FlMethodCall* call,
                                  gpointer data) {
  auto* self = MY_APPLICATION(data);
  const gchar* name = fl_method_call_get_name(call);
  FlValue* args = fl_method_call_get_args(call);
  if (strcmp(name, "syncBindings") == 0) {
    unregister_hotkey(self);
    ensure_hotkey_tables(self);
    if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_LIST) {
      const size_t count = fl_value_get_length(args);
      for (size_t i = 0; i < count; ++i) {
        FlValue* item = fl_value_get_list_value(args, i);
        if (item == nullptr || fl_value_get_type(item) != FL_VALUE_TYPE_MAP) {
          continue;
        }
        FlValue* id_value = fl_value_lookup_string(item, "id");
        FlValue* code_value = fl_value_lookup_string(item, "code");
        FlValue* modifier_value = fl_value_lookup_string(item, "modifiers");
        if (id_value == nullptr || code_value == nullptr ||
            fl_value_get_type(id_value) != FL_VALUE_TYPE_STRING ||
            fl_value_get_type(code_value) != FL_VALUE_TYPE_INT) {
          continue;
        }
        const int64_t raw_code = fl_value_get_int(code_value);
        if (raw_code <= 0 || raw_code > G_MAXUINT) {
          continue;
        }
        const gchar* id = fl_value_get_string(id_value);
        if (id == nullptr || id[0] == '\0') {
          continue;
        }
        auto* entry = g_new0(HotkeyBindingEntry, 1);
        entry->id = g_strdup(id);
        entry->keycode = static_cast<guint>(raw_code);
        entry->modifiers =
            modifier_value != nullptr &&
                    fl_value_get_type(modifier_value) == FL_VALUE_TYPE_INT
                ? static_cast<guint>(fl_value_get_int(modifier_value)) & 0xFU
                : 0;
        g_hash_table_replace(self->hotkey_bindings, g_strdup(id), entry);
      }
    }
    if (g_hash_table_size(self->hotkey_bindings) == 0) {
      respond_hotkey_call(call, fl_value_new_map());
      return;
    }
    switch (detect_session_backend()) {
      case LinuxSessionBackend::kPureX11:
#ifdef GDK_WINDOWING_X11
        respond_hotkey_call(call, sync_x11_hotkeys(self));
#else
        respond_hotkey_call(
            call, make_sync_status_map(self, "unsupportedPlatform", FALSE,
                                       FALSE, 0));
#endif
        break;
      case LinuxSessionBackend::kWayland:
      case LinuxSessionBackend::kXWayland:
        start_portal_sync_registration(self, call);
        break;
      case LinuxSessionBackend::kUnknown:
        respond_hotkey_call(
            call, make_sync_status_map(self, "unsupportedPlatform", FALSE,
                                       FALSE, 0));
        break;
    }
    return;
  }
  if (strcmp(name, "unregisterAll") == 0) {
    unregister_hotkey(self);
    respond_hotkey_call(call, fl_value_new_bool(TRUE));
    return;
  }
  g_autoptr(FlMethodResponse) response =
      FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  if (!fl_method_call_respond(call, response, nullptr)) {
    g_warning("flspeak/global_hotkey: failed to respond to method call");
  }
}

static void emit_window_event(MyApplication* self, const gchar* name) {
  if (self->window_channel == nullptr || name == nullptr) {
    return;
  }
  g_autoptr(FlValue) args = fl_value_new_map();
  fl_value_set_string_take(args, "name", fl_value_new_string(name));
  fl_method_channel_invoke_method(self->window_channel, "onEvent", args,
                                  nullptr, nullptr, nullptr);
}

static gboolean compute_linux_window_visible(MyApplication* self) {
  if (!self->window_shown_once) {
    return TRUE;
  }
  if (self->main_window == nullptr) {
    return FALSE;
  }
  GtkWidget* widget = GTK_WIDGET(self->main_window);
  if (!gtk_widget_get_visible(widget) || !gtk_widget_get_mapped(widget)) {
    return FALSE;
  }
  GdkWindow* gdk_window = gtk_widget_get_window(widget);
  const gboolean withdrawn =
      gdk_window != nullptr
          ? (gdk_window_get_state(gdk_window) & GDK_WINDOW_STATE_WITHDRAWN) != 0
          : self->window_withdrawn;
  return !withdrawn;
}

static void sync_linux_window_visibility(MyApplication* self) {
  const gboolean minimized = self->window_minimized;
  if (minimized != self->window_reported_minimized) {
    self->window_reported_minimized = minimized;
    emit_window_event(self, minimized ? "minimize" : "restore");
  }
  if (!self->window_shown_once) {
    return;
  }
  const gboolean visible = compute_linux_window_visible(self);
  if (visible != self->window_reported_visible) {
    self->window_reported_visible = visible;
    emit_window_event(self, visible ? "show" : "hide");
  }
}

static gboolean window_state_event_cb(GtkWidget*, GdkEventWindowState* event,
                                      gpointer user_data) {
  auto* self = MY_APPLICATION(user_data);
  self->window_minimized =
      (event->new_window_state & GDK_WINDOW_STATE_ICONIFIED) != 0;
  self->window_withdrawn =
      (event->new_window_state & GDK_WINDOW_STATE_WITHDRAWN) != 0;
  const gboolean maximized =
      (event->new_window_state & GDK_WINDOW_STATE_MAXIMIZED) != 0;
  const gboolean fullscreen =
      (event->new_window_state & GDK_WINDOW_STATE_FULLSCREEN) != 0;
  if (maximized != self->window_maximized) {
    self->window_maximized = maximized;
    emit_window_event(self, maximized ? "maximize" : "unmaximize");
  }
  if (fullscreen != self->window_fullscreen) {
    self->window_fullscreen = fullscreen;
    emit_window_event(
        self, fullscreen ? "enter-full-screen" : "leave-full-screen");
  }
  sync_linux_window_visibility(self);
  return FALSE;
}

static void set_linux_tray_hidden(MyApplication* self, gboolean hidden) {
  if (self->tray_hidden == hidden) {
    return;
  }
  self->tray_hidden = hidden;
  if (self->tray_channel != nullptr) {
    g_autoptr(FlValue) args = fl_value_new_map();
    fl_value_set_string_take(args, "hidden", fl_value_new_bool(hidden));
    fl_method_channel_invoke_method(self->tray_channel, "onTrayHiddenChanged",
                                    args, nullptr, nullptr, nullptr);
  }
}

static void attach_flutter_view(MyApplication* self);
static void show_linux_window_from_tray(MyApplication* self);

static void invalidate_headless_tray_callback(MyApplication* self) {
  if (self->headless_state == nullptr || *self->headless_state == nullptr) {
    return;
  }
  auto state = *self->headless_state;
  g_mutex_lock(&state->mutex);
  state->alive.store(false, std::memory_order_release);
  state->app = nullptr;
  const guint tray_idle = state->tray_refresh_idle_id;
  state->tray_refresh_idle_id = 0;
  g_mutex_unlock(&state->mutex);
  if (tray_idle != 0) {
    g_source_remove(tray_idle);
  }
}

static void clear_method_channel(FlMethodChannel** channel,
                                 FlMethodCodec** codec) {
  if (*channel != nullptr) {
    fl_method_channel_set_method_call_handler(*channel, nullptr, nullptr,
                                              nullptr);
    g_clear_object(channel);
  }
  g_clear_object(codec);
}

static void clear_linux_flutter_channels(MyApplication* self) {
  if (self->screen_audio_cancellable != nullptr) {
    g_cancellable_cancel(self->screen_audio_cancellable);
    g_clear_object(&self->screen_audio_cancellable);
  }
  clear_method_channel(&self->screen_audio_channel, &self->screen_audio_codec);
  clear_method_channel(&self->file_drop_channel, &self->file_drop_codec);
  self->file_drag_active = FALSE;
  clear_method_channel(&self->tray_channel, &self->tray_codec);
  clear_method_channel(&self->window_channel, &self->window_codec);
  clear_method_channel(&self->hotkey_channel, &self->hotkey_codec);
}

static void refresh_linux_tray_from_headless(MyApplication* self) {
  if (!self->engine_unloaded || self->tray_manager == nullptr ||
      self->headless_bridge == nullptr) {
    return;
  }
  flspeak::HeadlessTraySnapshot snapshot;
  if (!self->headless_bridge->FetchTraySnapshot(&snapshot)) {
    return;
  }
  self->tray_manager->UpdateIconState(snapshot.icon_state);
  self->tray_manager->UpdateTooltip(snapshot.tooltip);
  self->tray_manager->UpdateMenu(std::move(snapshot.items));
}

static void delete_headless_state_holder(gpointer data) {
  delete static_cast<std::shared_ptr<HeadlessCallbackState>*>(data);
}

static gboolean headless_tray_refresh_idle_cb(gpointer user_data) {
  auto* holder =
      static_cast<std::shared_ptr<HeadlessCallbackState>*>(user_data);
  std::shared_ptr<HeadlessCallbackState> state = *holder;
  MyApplication* self = nullptr;
  g_mutex_lock(&state->mutex);
  state->tray_refresh_idle_id = 0;
  if (state->alive.load(std::memory_order_acquire)) {
    self = state->app;
  }
  g_mutex_unlock(&state->mutex);
  if (self != nullptr && self->engine_unloaded && !self->explicit_quit) {
    refresh_linux_tray_from_headless(self);
  }
  return G_SOURCE_REMOVE;
}

static void on_headless_tray_changed(void* user_data) {
  auto* raw_state = static_cast<HeadlessCallbackState*>(user_data);
  if (raw_state == nullptr ||
      !raw_state->alive.load(std::memory_order_acquire)) {
    return;
  }
  g_mutex_lock(&raw_state->mutex);
  if (!raw_state->alive.load(std::memory_order_acquire) ||
      raw_state->app == nullptr) {
    g_mutex_unlock(&raw_state->mutex);
    return;
  }
  if (raw_state->tray_refresh_idle_id != 0) {
    g_mutex_unlock(&raw_state->mutex);
    return;
  }
  std::shared_ptr<HeadlessCallbackState> locked = raw_state->self_weak.lock();
  if (!locked) {
    g_mutex_unlock(&raw_state->mutex);
    return;
  }
  auto* holder = new std::shared_ptr<HeadlessCallbackState>(std::move(locked));
  raw_state->tray_refresh_idle_id = g_idle_add_full(
      G_PRIORITY_DEFAULT_IDLE, headless_tray_refresh_idle_cb, holder,
      delete_headless_state_holder);
  g_mutex_unlock(&raw_state->mutex);
}

static gboolean is_linux_tray_available(MyApplication* self) {
  return self->tray_manager != nullptr && self->tray_manager->IsAvailable();
}

static gboolean can_unload_linux_engine_now(MyApplication* self) {
  return self->tray_hidden && !self->explicit_quit &&
         is_linux_tray_available(self) && !self->engine_unloaded &&
         self->view != nullptr && self->main_window != nullptr &&
         !has_pressed_hotkeys(self) && self->headless_bridge != nullptr &&
         self->headless_bridge->EnsureBound();
}

static gboolean can_unload_linux_engine(MyApplication* self) {
  return !self->engine_unloading && can_unload_linux_engine_now(self);
}

static gboolean deferred_reclaim_memory_idle_cb(gpointer user_data) {
  auto* self = MY_APPLICATION(user_data);
  self->reclaim_idle_id = 0;
  if (self->engine_unloaded && !self->explicit_quit &&
      self->headless_bridge != nullptr) {
    self->headless_bridge->ReclaimMemory();
  }
  return G_SOURCE_REMOVE;
}

static void perform_linux_engine_unload(MyApplication* self) {
  if (!self->engine_unloading || !can_unload_linux_engine_now(self)) {
    self->engine_unloading = FALSE;
    return;
  }

  // 持住 GApplication 引用，避免移除 FlView 后主循环认为无活动窗口而退出。
  if (!self->app_held_for_headless) {
    g_application_hold(G_APPLICATION(self));
    self->app_held_for_headless = TRUE;
  }

  clear_linux_flutter_channels(self);

  FlView* view = self->view;
  self->view = nullptr;
  if (view != nullptr && self->main_window != nullptr) {
    gtk_container_remove(GTK_CONTAINER(self->main_window), GTK_WIDGET(view));
  }

  self->engine_unloaded = TRUE;
  self->engine_unloading = FALSE;

  if (self->headless_state != nullptr && *self->headless_state != nullptr) {
    auto state = *self->headless_state;
    g_mutex_lock(&state->mutex);
    state->alive.store(true, std::memory_order_release);
    state->app = self;
    g_mutex_unlock(&state->mutex);
    self->headless_bridge->SetTrayCallback(&on_headless_tray_changed,
                                           state.get());
  }
  self->headless_bridge->SetActive(true);
  refresh_linux_tray_from_headless(self);

  self->headless_bridge->ReclaimMemory();
  if (self->reclaim_idle_id != 0) {
    g_source_remove(self->reclaim_idle_id);
    self->reclaim_idle_id = 0;
  }
  self->reclaim_idle_id = g_idle_add_full(
      G_PRIORITY_LOW, deferred_reclaim_memory_idle_cb, g_object_ref(self),
      g_object_unref);
}

static gboolean perform_linux_engine_unload_idle_cb(gpointer user_data) {
  auto* self = MY_APPLICATION(user_data);
  self->unload_idle_id = 0;
  perform_linux_engine_unload(self);
  return G_SOURCE_REMOVE;
}

static void quit_from_linux_headless_tray(MyApplication* self) {
  self->explicit_quit = TRUE;
  self->engine_unloading = FALSE;
  self->engine_unloaded = FALSE;
  if (self->unload_idle_id != 0) {
    g_source_remove(self->unload_idle_id);
    self->unload_idle_id = 0;
  }
  if (self->reclaim_idle_id != 0) {
    g_source_remove(self->reclaim_idle_id);
    self->reclaim_idle_id = 0;
  }
  unregister_hotkey(self);
  if (self->tray_manager != nullptr) {
    self->tray_manager->Destroy();
  }
  invalidate_headless_tray_callback(self);
  if (self->headless_bridge != nullptr) {
    self->headless_bridge->SetTrayCallback(nullptr, nullptr);
    self->headless_bridge->Shutdown();
  }
  if (self->app_held_for_headless) {
    self->app_held_for_headless = FALSE;
    g_application_release(G_APPLICATION(self));
  }
  g_application_quit(G_APPLICATION(self));
}

static void emit_linux_tray_action(MyApplication* self,
                                   std::string action_id) {
  if (action_id.empty()) {
    return;
  }
  if (self->tray_channel != nullptr) {
    g_autoptr(FlValue) args = fl_value_new_map();
    fl_value_set_string_take(args, "id",
                             fl_value_new_string(action_id.c_str()));
    fl_method_channel_invoke_method(self->tray_channel, "onAction", args,
                                    nullptr, nullptr, nullptr);
    return;
  }
  if (!self->engine_unloaded) {
    return;
  }
  if (action_id == "primaryClick" || action_id == "showWindow") {
    show_linux_window_from_tray(self);
    return;
  }
  if (action_id == "quit") {
    quit_from_linux_headless_tray(self);
    return;
  }
  if (self->headless_bridge != nullptr) {
    self->headless_bridge->DispatchTrayAction(action_id);
  }
}

static gboolean should_hide_linux_window_on_close(MyApplication* self) {
  return self->close_to_tray && !self->explicit_quit &&
         is_linux_tray_available(self);
}

static void hide_linux_window_to_tray(MyApplication* self) {
  if (self->main_window == nullptr || !is_linux_tray_available(self)) {
    return;
  }
  if (self->window_fullscreen) {
    gtk_window_unfullscreen(self->main_window);
  }
  gtk_widget_hide(GTK_WIDGET(self->main_window));
  set_linux_tray_hidden(self, TRUE);
  sync_linux_window_visibility(self);
}

static void show_linux_window_from_tray(MyApplication* self) {
  if (self->main_window == nullptr) {
    return;
  }
  if (self->engine_unloaded && self->view == nullptr) {
    attach_flutter_view(self);
  } else {
    self->engine_unloading = FALSE;
  }
  gtk_widget_show(GTK_WIDGET(self->main_window));
  gtk_window_deiconify(self->main_window);
  gtk_window_present(self->main_window);
  set_linux_tray_hidden(self, FALSE);
  sync_linux_window_visibility(self);
}

static void emit_linux_tray_availability(MyApplication* self, bool available) {
  if (!available && self->tray_hidden && !self->explicit_quit) {
    show_linux_window_from_tray(self);
  }
  if (self->tray_channel == nullptr) {
    return;
  }
  g_autoptr(FlValue) args = fl_value_new_map();
  fl_value_set_string_take(args, "available",
                           fl_value_new_bool(available ? TRUE : FALSE));
  fl_method_channel_invoke_method(self->tray_channel, "onAvailabilityChanged",
                                  args, nullptr, nullptr, nullptr);
}

static void apply_linux_tray_menu_payload(MyApplication* self, FlValue* args) {
  if (self->tray_manager == nullptr || args == nullptr ||
      fl_value_get_type(args) != FL_VALUE_TYPE_MAP) {
    return;
  }
  FlValue* icon_val = fl_value_lookup_string(args, "iconState");
  if (icon_val != nullptr &&
      fl_value_get_type(icon_val) == FL_VALUE_TYPE_STRING) {
    const gchar* icon_id = fl_value_get_string(icon_val);
    if (icon_id != nullptr) {
      self->tray_manager->UpdateIconState(icon_id);
    }
  }
  FlValue* tooltip_val = fl_value_lookup_string(args, "tooltip");
  if (tooltip_val != nullptr &&
      fl_value_get_type(tooltip_val) == FL_VALUE_TYPE_STRING) {
    const gchar* text = fl_value_get_string(tooltip_val);
    if (text != nullptr) {
      self->tray_manager->UpdateTooltip(text);
    }
  }
  FlValue* items_val = fl_value_lookup_string(args, "items");
  if (items_val == nullptr ||
      fl_value_get_type(items_val) != FL_VALUE_TYPE_LIST) {
    return;
  }
  const size_t count = fl_value_get_length(items_val);
  std::vector<flspeak::LinuxTrayMenuItem> items;
  items.reserve(count);
  for (size_t i = 0; i < count; ++i) {
    FlValue* entry = fl_value_get_list_value(items_val, i);
    if (entry == nullptr || fl_value_get_type(entry) != FL_VALUE_TYPE_MAP) {
      continue;
    }
    flspeak::LinuxTrayMenuItem item;
    FlValue* id_val = fl_value_lookup_string(entry, "id");
    if (id_val != nullptr &&
        fl_value_get_type(id_val) == FL_VALUE_TYPE_STRING) {
      const gchar* s = fl_value_get_string(id_val);
      if (s != nullptr) item.id = s;
    }
    FlValue* label_val = fl_value_lookup_string(entry, "label");
    if (label_val != nullptr &&
        fl_value_get_type(label_val) == FL_VALUE_TYPE_STRING) {
      const gchar* s = fl_value_get_string(label_val);
      if (s != nullptr) item.label = s;
    }
    FlValue* enabled_val = fl_value_lookup_string(entry, "enabled");
    if (enabled_val != nullptr &&
        fl_value_get_type(enabled_val) == FL_VALUE_TYPE_BOOL) {
      item.enabled = fl_value_get_bool(enabled_val) != FALSE;
    }
    FlValue* sep_val = fl_value_lookup_string(entry, "separator");
    if (sep_val != nullptr &&
        fl_value_get_type(sep_val) == FL_VALUE_TYPE_BOOL) {
      item.separator = fl_value_get_bool(sep_val) != FALSE;
    }
    items.push_back(std::move(item));
  }
  self->tray_manager->UpdateMenu(std::move(items));
}

static void respond_tray_bool(FlMethodCall* call, gboolean value) {
  g_autoptr(FlValue) result = fl_value_new_bool(value);
  g_autoptr(FlMethodResponse) response =
      FL_METHOD_RESPONSE(fl_method_success_response_new(result));
  if (!fl_method_call_respond(call, response, nullptr)) {
    g_warning("flspeak/tray: failed to respond to method call");
  }
}

static void tray_method_call_cb(FlMethodChannel*, FlMethodCall* call,
                                gpointer data) {
  auto* self = MY_APPLICATION(data);
  const gchar* name = fl_method_call_get_name(call);
  FlValue* args = fl_method_call_get_args(call);
  if (strcmp(name, "initialize") == 0) {
    if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_MAP) {
      FlValue* close_val = fl_value_lookup_string(args, "closeToTray");
      if (close_val != nullptr &&
          fl_value_get_type(close_val) == FL_VALUE_TYPE_BOOL) {
        self->close_to_tray = fl_value_get_bool(close_val);
      }
    }
    if (self->tray_manager == nullptr) {
      self->tray_manager = new flspeak::LinuxTrayManager();
    }
    self->tray_manager->Initialize(
        [self](const std::string& action_id) {
          emit_linux_tray_action(self, action_id);
        },
        [self](bool available) {
          emit_linux_tray_availability(self, available);
        });
    apply_linux_tray_menu_payload(self, args);
    if (self->main_window != nullptr &&
        self->tray_manager->GetWindowIcon() != nullptr) {
      gtk_window_set_icon(self->main_window,
                          self->tray_manager->GetWindowIcon());
    }
    respond_tray_bool(call, is_linux_tray_available(self));
    return;
  }
  if (strcmp(name, "setCloseToTray") == 0) {
    if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_BOOL) {
      self->close_to_tray = fl_value_get_bool(args);
      respond_tray_bool(call, TRUE);
      return;
    }
    g_autoptr(FlMethodResponse) response = FL_METHOD_RESPONSE(
        fl_method_error_response_new("bad_args", "setCloseToTray: value",
                                     nullptr));
    if (!fl_method_call_respond(call, response, nullptr)) {
      g_warning("flspeak/tray: failed to respond to method call");
    }
    return;
  }
  if (strcmp(name, "updateMenu") == 0) {
    apply_linux_tray_menu_payload(self, args);
    respond_tray_bool(call, TRUE);
    return;
  }
  if (strcmp(name, "isAvailable") == 0) {
    respond_tray_bool(call, is_linux_tray_available(self));
    return;
  }
  if (strcmp(name, "canUnloadEngine") == 0) {
    respond_tray_bool(call, can_unload_linux_engine(self));
    return;
  }
  if (strcmp(name, "unloadEngine") == 0) {
    if (!can_unload_linux_engine(self)) {
      respond_tray_bool(call, FALSE);
      return;
    }
    self->engine_unloading = TRUE;
    if (self->unload_idle_id == 0) {
      self->unload_idle_id = g_idle_add_full(
          G_PRIORITY_DEFAULT_IDLE, perform_linux_engine_unload_idle_cb,
          g_object_ref(self), g_object_unref);
    }
    respond_tray_bool(call, TRUE);
    return;
  }
  if (strcmp(name, "showWindow") == 0) {
    show_linux_window_from_tray(self);
    respond_tray_bool(call, TRUE);
    return;
  }
  if (strcmp(name, "quit") == 0) {
    self->explicit_quit = TRUE;
    if (self->tray_manager != nullptr) {
      self->tray_manager->Destroy();
    }
    respond_tray_bool(call, TRUE);
    g_application_quit(G_APPLICATION(self));
    return;
  }
  g_autoptr(FlMethodResponse) response =
      FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  if (!fl_method_call_respond(call, response, nullptr)) {
    g_warning("flspeak/tray: failed to respond to method call");
  }
}

static gboolean window_delete_event_cb(GtkWidget*, GdkEvent*,
                                       gpointer user_data) {
  auto* self = MY_APPLICATION(user_data);
  if (should_hide_linux_window_on_close(self)) {
    hide_linux_window_to_tray(self);
    return TRUE;
  }
  return FALSE;
}

static void window_map_cb(GtkWidget* widget, gpointer user_data) {
  auto* self = MY_APPLICATION(user_data);
  self->window_shown_once = TRUE;
  if (self->engine_unloaded && self->view == nullptr) {
    attach_flutter_view(self);
  }
  if (self->tray_hidden) {
    set_linux_tray_hidden(self, FALSE);
  }
  GdkWindow* gdk_window = gtk_widget_get_window(widget);
  if (gdk_window != nullptr) {
    const GdkWindowState state = gdk_window_get_state(gdk_window);
    self->window_minimized = (state & GDK_WINDOW_STATE_ICONIFIED) != 0;
    self->window_withdrawn = (state & GDK_WINDOW_STATE_WITHDRAWN) != 0;
  }
  sync_linux_window_visibility(self);
}

static void window_visibility_cb(GtkWidget*, gpointer user_data) {
  auto* self = MY_APPLICATION(user_data);
  sync_linux_window_visibility(self);
}

static void window_destroy_cb(GtkWidget*, gpointer user_data) {
  auto* self = MY_APPLICATION(user_data);
  self->engine_unloaded = FALSE;
  self->engine_unloading = FALSE;
  invalidate_headless_tray_callback(self);
  if (self->tray_manager != nullptr) {
    self->tray_manager->Destroy();
  }
  self->view = nullptr;
  self->main_window = nullptr;
  if (self->app_held_for_headless) {
    self->app_held_for_headless = FALSE;
    g_application_release(G_APPLICATION(self));
  }
  sync_linux_window_visibility(self);
}

static void respond_window_bool(FlMethodCall* call, gboolean value) {
  g_autoptr(FlValue) result = fl_value_new_bool(value);
  g_autoptr(FlMethodResponse) response =
      FL_METHOD_RESPONSE(fl_method_success_response_new(result));
  if (!fl_method_call_respond(call, response, nullptr)) {
    g_warning("flspeak/window: failed to respond to method call");
  }
}

static void window_method_call_cb(FlMethodChannel*, FlMethodCall* call,
                                  gpointer data) {
  auto* self = MY_APPLICATION(data);
  const gchar* name = fl_method_call_get_name(call);
  if (strcmp(name, "isMinimized") == 0) {
    respond_window_bool(call, self->window_minimized);
    return;
  }
  if (strcmp(name, "isVisible") == 0) {
    respond_window_bool(call, compute_linux_window_visible(self));
    return;
  }
  if (strcmp(name, "isMaximized") == 0) {
    respond_window_bool(call, self->window_maximized);
    return;
  }
  if (strcmp(name, "isFullScreen") == 0) {
    respond_window_bool(call, self->window_fullscreen);
    return;
  }
  if (strcmp(name, "setFullScreen") == 0) {
    FlValue* args = fl_method_call_get_args(call);
    if (args == nullptr || fl_value_get_type(args) != FL_VALUE_TYPE_BOOL) {
      g_autoptr(FlMethodResponse) response =
          FL_METHOD_RESPONSE(fl_method_error_response_new(
              "bad_args", "setFullScreen: value", nullptr));
      if (!fl_method_call_respond(call, response, nullptr)) {
        g_warning("flspeak/window: failed to respond to method call");
      }
      return;
    }
    const gboolean full_screen = fl_value_get_bool(args);
    if (self->main_window != nullptr) {
      if (full_screen) {
        gtk_window_fullscreen(self->main_window);
      } else {
        gtk_window_unfullscreen(self->main_window);
      }
    }
    respond_window_bool(call, TRUE);
    return;
  }
  if (strcmp(name, "isAlwaysOnTop") == 0) {
    respond_window_bool(call, FALSE);
    return;
  }
  if (strcmp(name, "close") == 0) {
    if (self->main_window != nullptr) {
      gtk_window_close(self->main_window);
    }
    respond_window_bool(call, TRUE);
    return;
  }
  if (strcmp(name, "focus") == 0) {
    show_linux_window_from_tray(self);
    respond_window_bool(call, TRUE);
    return;
  }
  g_autoptr(FlMethodResponse) response =
      FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  if (!fl_method_call_respond(call, response, nullptr)) {
    g_warning("flspeak/window: failed to respond to method call");
  }
}

static void screen_audio_caps_free(gpointer data) {
  delete static_cast<flspeak::ScreenAudioCapabilities*>(data);
}

static void screen_audio_caps_thread_cb(GTask* task, gpointer, gpointer,
                                        GCancellable*) {
  auto* caps =
      new flspeak::ScreenAudioCapabilities(flspeak::GetScreenAudioCapabilities());
  g_task_return_pointer(task, caps, screen_audio_caps_free);
}

static void screen_audio_caps_ready_cb(GObject*, GAsyncResult* res,
                                       gpointer user_data) {
  FlMethodCall* call = FL_METHOD_CALL(user_data);
  GCancellable* cancellable = g_task_get_cancellable(G_TASK(res));
  if (cancellable != nullptr && g_cancellable_is_cancelled(cancellable)) {
    g_object_unref(call);
    return;
  }
  g_autoptr(GError) error = nullptr;
  auto* caps = static_cast<flspeak::ScreenAudioCapabilities*>(
      g_task_propagate_pointer(G_TASK(res), &error));
  if (caps == nullptr) {
    g_object_unref(call);
    return;
  }

  g_autoptr(FlValue) map = fl_value_new_map();
  fl_value_set_string_take(map, "screenAudioSupported",
                           fl_value_new_bool(caps->screen_audio_supported));
  fl_value_set_string_take(map, "screenAudioExcludesSelf",
                           fl_value_new_bool(caps->screen_audio_excludes_self));
  fl_value_set_string_take(map, "windowAudioSupported",
                           fl_value_new_bool(caps->window_audio_supported));
  fl_value_set_string_take(map, "windowAudioExcludesSelf",
                           fl_value_new_bool(caps->window_audio_excludes_self));
  fl_value_set_string_take(
      map, "unsupportedReason",
      caps->unsupported_reason.empty()
          ? fl_value_new_null()
          : fl_value_new_string(caps->unsupported_reason.c_str()));
  fl_value_set_string_take(
      map, "windowUnsupportedReason",
      caps->window_unsupported_reason.empty()
          ? fl_value_new_null()
          : fl_value_new_string(caps->window_unsupported_reason.c_str()));
  fl_value_set_string_take(
      map, "hasAppCaptureRestriction",
      fl_value_new_bool(caps->has_app_capture_restriction));
  fl_value_set_string_take(map, "backend",
                           fl_value_new_string(caps->backend.c_str()));
  delete caps;

  g_autoptr(FlMethodResponse) response =
      FL_METHOD_RESPONSE(fl_method_success_response_new(map));
  if (!fl_method_call_respond(call, response, nullptr)) {
    g_warning("flspeak/screen_audio: failed to respond to method call");
  }
  g_object_unref(call);
}

static void screen_audio_method_call_cb(FlMethodChannel*, FlMethodCall* call,
                                        gpointer data) {
  auto* self = MY_APPLICATION(data);
  const gchar* name = fl_method_call_get_name(call);
  if (strcmp(name, "getScreenAudioCapabilities") == 0) {
    GTask* task = g_task_new(nullptr, self->screen_audio_cancellable,
                             screen_audio_caps_ready_cb,
                             FL_METHOD_CALL(g_object_ref(call)));
    g_task_run_in_thread(task, screen_audio_caps_thread_cb);
    g_object_unref(task);
    return;
  }
  g_autoptr(FlMethodResponse) response =
      FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  if (!fl_method_call_respond(call, response, nullptr)) {
    g_warning("flspeak/screen_audio: failed to respond to method call");
  }
}

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  if (self != nullptr && self->tray_hidden) {
    return;
  }
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

static void emit_file_drop_event(MyApplication* self,
                                 const char* type,
                                 double x,
                                 double y,
                                 const std::vector<std::string>* paths) {
  if (self == nullptr || self->file_drop_channel == nullptr) {
    return;
  }
  g_autoptr(FlValue) args = fl_value_new_map();
  fl_value_set_string_take(args, "type", fl_value_new_string(type));
  fl_value_set_string_take(args, "x", fl_value_new_float(x));
  fl_value_set_string_take(args, "y", fl_value_new_float(y));
  if (paths != nullptr && !paths->empty()) {
    g_autoptr(FlValue) list = fl_value_new_list();
    for (const auto& path : *paths) {
      fl_value_append_take(list, fl_value_new_string(path.c_str()));
    }
    fl_value_set_string(args, "paths", list);
  }
  fl_method_channel_invoke_method(self->file_drop_channel, "onDropEvent", args,
                                  nullptr, nullptr, nullptr);
}

static void file_drop_method_call_cb(FlMethodChannel*,
                                     FlMethodCall* call,
                                     gpointer) {
  const gchar* method = fl_method_call_get_name(call);
  g_autoptr(FlMethodResponse) response = nullptr;
  if (g_strcmp0(method, "releasePaths") == 0) {
    g_autoptr(FlValue) result = fl_value_new_bool(TRUE);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(result));
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }
  fl_method_call_respond(call, response, nullptr);
}

static gboolean file_drop_motion_cb(GtkWidget* widget,
                                    GdkDragContext* context,
                                    gint x,
                                    gint y,
                                    guint time,
                                    gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  GdkAtom target = gtk_drag_dest_find_target(widget, context, nullptr);
  if (target == GDK_NONE) {
    gdk_drag_status(context, static_cast<GdkDragAction>(0), time);
    return FALSE;
  }
  gdk_drag_status(context, GDK_ACTION_COPY, time);
  const char* event_type = self->file_drag_active ? "update" : "enter";
  self->file_drag_active = TRUE;
  emit_file_drop_event(self, event_type, static_cast<double>(x),
                       static_cast<double>(y), nullptr);
  return TRUE;
}

static void file_drop_leave_cb(GtkWidget*,
                               GdkDragContext*,
                               guint,
                               gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  if (!self->file_drag_active) {
    return;
  }
  self->file_drag_active = FALSE;
  emit_file_drop_event(self, "leave", 0.0, 0.0, nullptr);
}

static gboolean file_drop_drop_cb(GtkWidget* widget,
                                  GdkDragContext* context,
                                  gint,
                                  gint,
                                  guint time,
                                  gpointer) {
  GdkAtom target = gtk_drag_dest_find_target(widget, context, nullptr);
  if (target == GDK_NONE) {
    return FALSE;
  }
  gtk_drag_get_data(widget, context, target, time);
  return TRUE;
}

static void file_drop_data_received_cb(GtkWidget*,
                                       GdkDragContext* context,
                                       gint x,
                                       gint y,
                                       GtkSelectionData* selection_data,
                                       guint,
                                       guint time,
                                       gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  self->file_drag_active = FALSE;
  std::vector<std::string> paths;
  const guchar* raw = gtk_selection_data_get_data(selection_data);
  const gint len = gtk_selection_data_get_length(selection_data);
  if (raw != nullptr && len > 0) {
    std::string body(reinterpret_cast<const char*>(raw),
                     static_cast<size_t>(len));
    size_t start = 0;
    while (start <= body.size()) {
      size_t end = body.find('\n', start);
      if (end == std::string::npos) {
        end = body.size();
      }
      std::string line = body.substr(start, end - start);
      while (!line.empty() && (line.back() == '\r' || line.back() == ' ' ||
                               line.back() == '\t')) {
        line.pop_back();
      }
      size_t first = 0;
      while (first < line.size() &&
             (line[first] == ' ' || line[first] == '\t')) {
        ++first;
      }
      if (first > 0) {
        line.erase(0, first);
      }
      if (!line.empty() && line[0] != '#' &&
          g_str_has_prefix(line.c_str(), "file://")) {
        gchar* decoded = g_filename_from_uri(line.c_str(), nullptr, nullptr);
        if (decoded != nullptr) {
          if (decoded[0] != '\0') {
            paths.emplace_back(decoded);
          }
          g_free(decoded);
        }
      }
      if (end == body.size()) {
        break;
      }
      start = end + 1;
    }
  }
  const gboolean success = !paths.empty();
  if (success) {
    emit_file_drop_event(self, "drop", static_cast<double>(x),
                         static_cast<double>(y), &paths);
  }
  gtk_drag_finish(context, success, FALSE, time);
}

static void attach_flutter_view(MyApplication* self) {
  if (self->main_window == nullptr || self->view != nullptr) {
    return;
  }
  self->engine_unloading = FALSE;
  if (self->unload_idle_id != 0) {
    g_source_remove(self->unload_idle_id);
    self->unload_idle_id = 0;
  }
  if (self->reclaim_idle_id != 0) {
    g_source_remove(self->reclaim_idle_id);
    self->reclaim_idle_id = 0;
  }
  invalidate_headless_tray_callback(self);
  if (self->headless_bridge != nullptr) {
    self->headless_bridge->SetTrayCallback(nullptr, nullptr);
    self->headless_bridge->SetActive(false);
  }

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  GdkRGBA background_color;
  // Background defaults to black, override it here if necessary, e.g. #00000000
  // for transparent.
  gdk_rgba_parse(&background_color, "#000000");
  fl_view_set_background_color(view, &background_color);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(self->main_window), GTK_WIDGET(view));
  self->view = view;

  // Show the window when Flutter renders.
  // Requires the view to be realized so we can start rendering.
  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                           self);
  gtk_widget_realize(GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  // 全局多动作热键通道：纯 X11 走 XInput2 被动观察；Wayland/XWayland 走
  // GlobalShortcuts Portal，不可用时退回应用内按键。
  FlEngine* engine = fl_view_get_engine(view);
  FlBinaryMessenger* messenger = fl_engine_get_binary_messenger(engine);

  self->window_codec = FL_METHOD_CODEC(fl_standard_method_codec_new());
  self->window_channel = fl_method_channel_new(
      messenger, "flspeak/window", self->window_codec);
  fl_method_channel_set_method_call_handler(
      self->window_channel, window_method_call_cb, self, nullptr);

  self->tray_codec = FL_METHOD_CODEC(fl_standard_method_codec_new());
  self->tray_channel = fl_method_channel_new(
      messenger, "flspeak/tray", self->tray_codec);
  fl_method_channel_set_method_call_handler(
      self->tray_channel, tray_method_call_cb, self, nullptr);

  self->hotkey_codec = FL_METHOD_CODEC(fl_standard_method_codec_new());
  self->hotkey_channel = fl_method_channel_new(
      messenger, "flspeak/global_hotkey", self->hotkey_codec);
  fl_method_channel_set_method_call_handler(
      self->hotkey_channel, hotkey_method_call_cb, self, nullptr);

  self->screen_audio_cancellable = g_cancellable_new();
  self->screen_audio_codec = FL_METHOD_CODEC(fl_standard_method_codec_new());
  self->screen_audio_channel = fl_method_channel_new(
      messenger, "flspeak/screen_audio", self->screen_audio_codec);
  fl_method_channel_set_method_call_handler(
      self->screen_audio_channel, screen_audio_method_call_cb, self, nullptr);

  self->file_drag_active = FALSE;
  self->file_drop_codec = FL_METHOD_CODEC(fl_standard_method_codec_new());
  self->file_drop_channel = fl_method_channel_new(
      messenger, "flspeak/file_drop", self->file_drop_codec);
  fl_method_channel_set_method_call_handler(
      self->file_drop_channel, file_drop_method_call_cb, self, nullptr);
  static GtkTargetEntry file_drop_targets[] = {
      {const_cast<gchar*>("text/uri-list"), 0, 0},
  };
  gtk_drag_dest_set(GTK_WIDGET(view), static_cast<GtkDestDefaults>(0),
                    file_drop_targets, G_N_ELEMENTS(file_drop_targets),
                    GDK_ACTION_COPY);
  g_signal_connect(view, "drag-motion", G_CALLBACK(file_drop_motion_cb), self);
  g_signal_connect(view, "drag-leave", G_CALLBACK(file_drop_leave_cb), self);
  g_signal_connect(view, "drag-drop", G_CALLBACK(file_drop_drop_cb), self);
  g_signal_connect(view, "drag-data-received",
                   G_CALLBACK(file_drop_data_received_cb), self);

  gtk_widget_grab_focus(GTK_WIDGET(view));

  if (self->app_held_for_headless) {
    self->app_held_for_headless = FALSE;
    g_application_release(G_APPLICATION(self));
  }
  self->engine_unloaded = FALSE;
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);
  if (self->main_window != nullptr) {
    show_linux_window_from_tray(self);
    emit_window_event(self, "activate");
    return;
  }
  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));

  // Use a header bar when running in GNOME as this is the common style used
  // by applications and is the setup most users will be using (e.g. Ubuntu
  // desktop).
  // If running on X and not using GNOME then just use a traditional title bar
  // in case the window manager does more exotic layout, e.g. tiling.
  // If running on Wayland assume the header bar will work (may need changing
  // if future cases occur).
  gboolean use_header_bar = TRUE;
#ifdef GDK_WINDOWING_X11
  GdkScreen* screen = gtk_window_get_screen(window);
  if (GDK_IS_X11_SCREEN(screen)) {
    const gchar* wm_name = gdk_x11_screen_get_window_manager_name(screen);
    if (g_strcmp0(wm_name, "GNOME Shell") != 0) {
      use_header_bar = FALSE;
    }
  }
#endif
  if (use_header_bar) {
    GtkHeaderBar* header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
    gtk_widget_show(GTK_WIDGET(header_bar));
    gtk_header_bar_set_title(header_bar, "FlSpeak");
    gtk_header_bar_set_show_close_button(header_bar, TRUE);
    gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));
  } else {
    gtk_window_set_title(window, "FlSpeak");
  }

  gtk_window_set_default_size(window, 1280, 720);

  self->main_window = window;
  g_signal_connect(window, "delete-event", G_CALLBACK(window_delete_event_cb),
                   self);
  g_signal_connect(window, "window-state-event",
                   G_CALLBACK(window_state_event_cb), self);
  g_signal_connect(window, "map", G_CALLBACK(window_map_cb), self);
  g_signal_connect(window, "show", G_CALLBACK(window_visibility_cb), self);
  g_signal_connect(window, "hide", G_CALLBACK(window_visibility_cb), self);
  g_signal_connect(window, "unmap", G_CALLBACK(window_visibility_cb), self);
  g_signal_connect(window, "destroy", G_CALLBACK(window_destroy_cb), self);

  attach_flutter_view(self);
}

// Implements GApplication::local_command_line.
static gboolean my_application_local_command_line(GApplication* application,
                                                  gchar*** arguments,
                                                  int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  // Strip out the first argument as it is the binary name.
  self->dart_entrypoint_arguments = g_strdupv(*arguments + 1);

  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
    g_warning("Failed to register: %s", error->message);
    *exit_status = 1;
    return TRUE;
  }

  g_application_activate(application);
  *exit_status = 0;

  return TRUE;
}

// Implements GApplication::startup.
static void my_application_startup(GApplication* application) {
  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
}

// Implements GApplication::shutdown.
static void my_application_shutdown(GApplication* application) {
  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  self->engine_unloading = FALSE;
  self->engine_unloaded = FALSE;
  if (self->unload_idle_id != 0) {
    g_source_remove(self->unload_idle_id);
    self->unload_idle_id = 0;
  }
  if (self->reclaim_idle_id != 0) {
    g_source_remove(self->reclaim_idle_id);
    self->reclaim_idle_id = 0;
  }
  invalidate_headless_tray_callback(self);
  if (self->headless_bridge != nullptr) {
    self->headless_bridge->SetTrayCallback(nullptr, nullptr);
    self->headless_bridge->Shutdown();
    delete self->headless_bridge;
    self->headless_bridge = nullptr;
  }
  if (self->app_held_for_headless) {
    self->app_held_for_headless = FALSE;
    g_application_release(G_APPLICATION(self));
  }
  self->view = nullptr;
  self->main_window = nullptr;
  if (self->tray_manager != nullptr) {
    delete self->tray_manager;
    self->tray_manager = nullptr;
  }
  clear_linux_flutter_channels(self);
  unregister_hotkey(self);
  g_clear_pointer(&self->hotkey_bindings, g_hash_table_unref);
  g_clear_pointer(&self->hotkey_pressed, g_hash_table_unref);
  g_clear_pointer(&self->hotkey_pressed_by_keycode, g_hash_table_unref);
  g_clear_pointer(&self->hotkey_pending_release, g_hash_table_unref);
  g_clear_pointer(&self->portal_sync_failures, g_hash_table_unref);
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_finalize(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  delete self->headless_state;
  self->headless_state = nullptr;
  G_OBJECT_CLASS(my_application_parent_class)->finalize(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->local_command_line =
      my_application_local_command_line;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
  G_OBJECT_CLASS(klass)->finalize = my_application_finalize;
}

static void my_application_init(MyApplication* self) {
  self->hotkey_xi_opcode = -1;
  self->window_reported_visible = TRUE;
  self->close_to_tray = TRUE;
  self->headless_bridge = new flspeak::HeadlessBridge();
  auto state = std::make_shared<HeadlessCallbackState>(self);
  state->self_weak = state;
  self->headless_state =
      new std::shared_ptr<HeadlessCallbackState>(std::move(state));
}

MyApplication* my_application_new() {
  // Set the program name to the application ID, which helps various systems
  // like GTK and desktop environments map this running application to its
  // corresponding .desktop file. This ensures better integration by allowing
  // the application to be recognized beyond its binary name.
  g_set_prgname(APPLICATION_ID);

  // 默认启用单实例唯一标识，使隐藏至托盘后再次从桌面启动器激活时唤醒已有窗口；
  // 本地多实例调试可通过 FLSPEAK_ALLOW_MULTIPLE_INSTANCES=1 显式放开。
  GApplicationFlags flags =
#if GLIB_CHECK_VERSION(2, 74, 0)
      G_APPLICATION_DEFAULT_FLAGS;
#else
      G_APPLICATION_FLAGS_NONE;
#endif
  const gchar* allow_multiple = g_getenv("FLSPEAK_ALLOW_MULTIPLE_INSTANCES");
  if (allow_multiple != nullptr && g_strcmp0(allow_multiple, "1") == 0) {
    flags = static_cast<GApplicationFlags>(flags | G_APPLICATION_NON_UNIQUE);
  }

  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID, "flags",
                                     flags, nullptr));
}

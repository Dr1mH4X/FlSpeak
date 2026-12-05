#include "tray_manager.h"

#include <gtk/gtk.h>
#include <limits.h>
#include <string.h>
#include <unistd.h>

#include <algorithm>
#include <cmath>
#include <initializer_list>
#include <utility>

namespace flspeak {

namespace {

const gchar* const kSniObjectPath = "/StatusNotifierItem";
const gchar* const kSniInterface = "org.kde.StatusNotifierItem";
const gchar* const kWatcherBusName = "org.kde.StatusNotifierWatcher";
const gchar* const kWatcherObjectPath = "/StatusNotifierWatcher";
const gchar* const kWatcherInterface = "org.kde.StatusNotifierWatcher";
const gchar* const kMenuObjectPath = "/MenuBar";
const gchar* const kDbusMenuInterface = "com.canonical.dbusmenu";
const gchar* const kDbusPropsInterface = "org.freedesktop.DBus.Properties";

const gchar* const kSniIntrospectionXml =
    "<node>"
    "  <interface name='org.kde.StatusNotifierItem'>"
    "    <property name='Category' type='s' access='read'/>"
    "    <property name='Id' type='s' access='read'/>"
    "    <property name='Title' type='s' access='read'/>"
    "    <property name='Status' type='s' access='read'/>"
    "    <property name='WindowId' type='u' access='read'/>"
    "    <property name='IconName' type='s' access='read'/>"
    "    <property name='IconPixmap' type='a(iiay)' access='read'/>"
    "    <property name='OverlayIconName' type='s' access='read'/>"
    "    <property name='OverlayIconPixmap' type='a(iiay)' access='read'/>"
    "    <property name='AttentionIconName' type='s' access='read'/>"
    "    <property name='AttentionIconPixmap' type='a(iiay)' access='read'/>"
    "    <property name='AttentionMovieName' type='s' access='read'/>"
    "    <property name='ToolTip' type='(sa(iiay)ss)' access='read'/>"
    "    <property name='ItemIsMenu' type='b' access='read'/>"
    "    <property name='Menu' type='o' access='read'/>"
    "    <method name='ContextMenu'>"
    "      <arg name='x' type='i' direction='in'/>"
    "      <arg name='y' type='i' direction='in'/>"
    "    </method>"
    "    <method name='Activate'>"
    "      <arg name='x' type='i' direction='in'/>"
    "      <arg name='y' type='i' direction='in'/>"
    "    </method>"
    "    <method name='SecondaryActivate'>"
    "      <arg name='x' type='i' direction='in'/>"
    "      <arg name='y' type='i' direction='in'/>"
    "    </method>"
    "    <method name='Scroll'>"
    "      <arg name='delta' type='i' direction='in'/>"
    "      <arg name='orientation' type='s' direction='in'/>"
    "    </method>"
    "    <signal name='NewTitle'/>"
    "    <signal name='NewIcon'/>"
    "    <signal name='NewAttentionIcon'/>"
    "    <signal name='NewOverlayIcon'/>"
    "    <signal name='NewToolTip'/>"
    "    <signal name='NewStatus'>"
    "      <arg name='status' type='s'/>"
    "    </signal>"
    "  </interface>"
    "</node>";

const gchar* const kDbusMenuIntrospectionXml =
    "<node>"
    "  <interface name='com.canonical.dbusmenu'>"
    "    <property name='Version' type='u' access='read'/>"
    "    <property name='TextDirection' type='s' access='read'/>"
    "    <property name='Status' type='s' access='read'/>"
    "    <property name='IconThemePath' type='as' access='read'/>"
    "    <method name='GetLayout'>"
    "      <arg name='parentId' type='i' direction='in'/>"
    "      <arg name='recursionDepth' type='i' direction='in'/>"
    "      <arg name='propertyNames' type='as' direction='in'/>"
    "      <arg name='revision' type='u' direction='out'/>"
    "      <arg name='layout' type='(ia{sv}av)' direction='out'/>"
    "    </method>"
    "    <method name='GetGroupProperties'>"
    "      <arg name='ids' type='ai' direction='in'/>"
    "      <arg name='propertyNames' type='as' direction='in'/>"
    "      <arg name='properties' type='a(ia{sv})' direction='out'/>"
    "    </method>"
    "    <method name='GetProperty'>"
    "      <arg name='id' type='i' direction='in'/>"
    "      <arg name='name' type='s' direction='in'/>"
    "      <arg name='value' type='v' direction='out'/>"
    "    </method>"
    "    <method name='Event'>"
    "      <arg name='id' type='i' direction='in'/>"
    "      <arg name='eventId' type='s' direction='in'/>"
    "      <arg name='data' type='v' direction='in'/>"
    "      <arg name='timestamp' type='u' direction='in'/>"
    "    </method>"
    "    <method name='EventGroup'>"
    "      <arg name='events' type='a(isvu)' direction='in'/>"
    "      <arg name='idErrors' type='ai' direction='out'/>"
    "    </method>"
    "    <method name='AboutToShow'>"
    "      <arg name='id' type='i' direction='in'/>"
    "      <arg name='needUpdate' type='b' direction='out'/>"
    "    </method>"
    "    <method name='AboutToShowGroup'>"
    "      <arg name='ids' type='ai' direction='in'/>"
    "      <arg name='updatesNeeded' type='ai' direction='out'/>"
    "      <arg name='idErrors' type='ai' direction='out'/>"
    "    </method>"
    "    <signal name='ItemsPropertiesUpdated'>"
    "      <arg name='updatedProps' type='a(ia{sv})'/>"
    "      <arg name='removedProps' type='a(ias)'/>"
    "    </signal>"
    "    <signal name='LayoutUpdated'>"
    "      <arg name='revision' type='u'/>"
    "      <arg name='parent' type='i'/>"
    "    </signal>"
    "    <signal name='ItemActivationRequested'>"
    "      <arg name='id' type='i'/>"
    "      <arg name='timestamp' type='u'/>"
    "    </signal>"
    "  </interface>"
    "</node>";

std::string EscapeMenuLabel(const std::string& label) {
  std::string escaped;
  escaped.reserve(label.size());
  for (char ch : label) {
    if (ch == '_') {
      escaped.push_back('_');
    }
    escaped.push_back(ch);
  }
  return escaped;
}

GVariant* MakeEmptyPixmapArray() {
  GVariantBuilder builder;
  g_variant_builder_init(&builder, G_VARIANT_TYPE("a(iiay)"));
  return g_variant_builder_end(&builder);
}

std::string ResolveExecutableDirectory() {
  char buf[PATH_MAX];
  const ssize_t len = readlink("/proc/self/exe", buf, sizeof(buf) - 1);
  if (len <= 0) {
    return {};
  }
  buf[len] = '\0';
  g_autofree gchar* dir = g_path_get_dirname(buf);
  return dir != nullptr ? std::string(dir) : std::string();
}

LinuxTrayIconState ParseLinuxTrayIconState(const std::string& state_id) {
  if (state_id == "online") return LinuxTrayIconState::kOnline;
  if (state_id == "muted") return LinuxTrayIconState::kMuted;
  if (state_id == "deafened") return LinuxTrayIconState::kDeafened;
  if (state_id == "away") return LinuxTrayIconState::kAway;
  return LinuxTrayIconState::kDisconnected;
}

float ClampUnit(float value, float lo, float hi) {
  return value < lo ? lo : (value > hi ? hi : value);
}

float SdSegment(float px, float py, float ax, float ay, float bx, float by) {
  const float pax = px - ax;
  const float pay = py - ay;
  const float bax = bx - ax;
  const float bay = by - ay;
  const float denom = bax * bax + bay * bay;
  const float h =
      denom > 0.0f ? ClampUnit((pax * bax + pay * bay) / denom, 0.0f, 1.0f)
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

float EvalLinuxGlyphSdf(LinuxTrayIconState state, float x, float y) {
  switch (state) {
    case LinuxTrayIconState::kDisconnected: {
      const float arch = SdTopSemicircle(x, y, 12.0f, 12.5f, 7.8f) - 1.0f;
      const float left_cup =
          std::fabs(SdRoundedBox(x, y, 6.2f, 15.8f, 2.0f, 3.3f, 1.4f)) - 0.9f;
      const float right_cup =
          std::fabs(SdRoundedBox(x, y, 17.8f, 15.8f, 2.0f, 3.3f, 1.4f)) - 0.9f;
      return std::min({arch, left_cup, right_cup});
    }
    case LinuxTrayIconState::kOnline:
      return EvalMicrophoneSdf(x, y);
    case LinuxTrayIconState::kMuted: {
      const float base = EvalMicrophoneSdf(x, y);
      const float gap = SdSegment(x, y, 3.8f, 3.8f, 20.2f, 20.2f) - 2.2f;
      const float slash = SdSegment(x, y, 4.2f, 4.2f, 19.8f, 19.8f) - 1.05f;
      return std::min(std::max(base, -gap), slash);
    }
    case LinuxTrayIconState::kDeafened: {
      const float arch = SdTopSemicircle(x, y, 12.0f, 12.5f, 7.8f) - 1.05f;
      const float left_cup = SdRoundedBox(x, y, 6.2f, 15.8f, 2.3f, 3.6f, 1.6f);
      const float right_cup =
          SdRoundedBox(x, y, 17.8f, 15.8f, 2.3f, 3.6f, 1.6f);
      const float base = std::min({arch, left_cup, right_cup});
      const float gap = SdSegment(x, y, 3.8f, 3.8f, 20.2f, 20.2f) - 2.2f;
      const float slash = SdSegment(x, y, 4.2f, 4.2f, 19.8f, 19.8f) - 1.05f;
      return std::min(std::max(base, -gap), slash);
    }
    case LinuxTrayIconState::kAway: {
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

guint8 DetectLinuxTrayForeground() {
  const gchar* desktop = g_getenv("XDG_CURRENT_DESKTOP");
  if (desktop != nullptr && g_strstr_len(desktop, -1, "KDE") != nullptr) {
    GtkSettings* settings = gtk_settings_get_default();
    if (settings != nullptr) {
      gboolean prefer_dark = FALSE;
      g_autofree gchar* theme_name = nullptr;
      g_object_get(settings, "gtk-application-prefer-dark-theme", &prefer_dark,
                   "gtk-theme-name", &theme_name, nullptr);
      const bool theme_is_dark =
          prefer_dark != FALSE ||
          (theme_name != nullptr &&
           (g_strstr_len(theme_name, -1, "dark") != nullptr ||
            g_strstr_len(theme_name, -1, "Dark") != nullptr));
      if (!theme_is_dark) {
        return 0x22u;
      }
    }
  }
  return 0xF2u;
}

void AppendMonochromeIconPixmap(GVariantBuilder* builder,
                                LinuxTrayIconState state, int size, guint8 fg) {
  std::vector<guint8> argb(static_cast<size_t>(size) *
                           static_cast<size_t>(size) * 4u);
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
          const float dist = EvalLinuxGlyphSdf(state, u, v);
          coverage += ClampUnit(0.5f - dist / aa_width, 0.0f, 1.0f);
        }
      }
      const float alpha_f = ClampUnit(coverage * kInvSamples, 0.0f, 1.0f);
      const guint8 alpha = static_cast<guint8>(std::lround(alpha_f * 255.0f));
      const size_t dst =
          (static_cast<size_t>(py) * static_cast<size_t>(size) +
           static_cast<size_t>(px)) *
          4u;
      // SNI IconPixmap 采用网络字节序（大端 ARGB32：A, R, G, B）。
      const guint8 rgb = alpha == 0 ? 0u : fg;
      argb[dst + 0] = alpha;
      argb[dst + 1] = rgb;
      argb[dst + 2] = rgb;
      argb[dst + 3] = rgb;
    }
  }

  GBytes* bytes = g_bytes_new(argb.data(), argb.size());
  GVariant* byte_array =
      g_variant_new_from_bytes(G_VARIANT_TYPE("ay"), bytes, TRUE);
  g_bytes_unref(bytes);
  g_variant_builder_add(builder, "(ii@ay)", static_cast<gint32>(size),
                        static_cast<gint32>(size), byte_array);
}

}  // namespace

LinuxTrayManager::~LinuxTrayManager() { Destroy(); }

void LinuxTrayManager::LoadWindowIcon() {
  if (window_icon_pixbuf_ != nullptr) {
    return;
  }

  std::vector<std::string> candidates;
  const std::string exe_dir = ResolveExecutableDirectory();
  if (!exe_dir.empty()) {
    candidates.push_back(
        exe_dir +
        "/data/flutter_assets/macos/Runner/Assets.xcassets/AppIcon.appiconset/"
        "app_icon_256.png");
  }
  candidates.push_back(
      "data/flutter_assets/macos/Runner/Assets.xcassets/AppIcon.appiconset/"
      "app_icon_256.png");
  candidates.push_back(
      "macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_256.png");

  for (const auto& path : candidates) {
    if (!g_file_test(path.c_str(), G_FILE_TEST_IS_REGULAR)) {
      continue;
    }
    GdkPixbuf* loaded = gdk_pixbuf_new_from_file(path.c_str(), nullptr);
    if (loaded != nullptr) {
      window_icon_pixbuf_ = loaded;
      return;
    }
  }
}

void LinuxTrayManager::RebuildIconPixmap() {
  g_clear_pointer(&icon_pixmap_variant_, g_variant_unref);
  const guint8 fg = DetectLinuxTrayForeground();
  GVariantBuilder builder;
  g_variant_builder_init(&builder, G_VARIANT_TYPE("a(iiay)"));
  AppendMonochromeIconPixmap(&builder, icon_state_, 24, fg);
  AppendMonochromeIconPixmap(&builder, icon_state_, 48, fg);
  icon_pixmap_variant_ = g_variant_ref_sink(g_variant_builder_end(&builder));
}

void LinuxTrayManager::UpdateIconState(const std::string& state_id) {
  const LinuxTrayIconState next_state = ParseLinuxTrayIconState(state_id);
  if (next_state == icon_state_ && icon_pixmap_variant_ != nullptr) {
    return;
  }
  icon_state_ = next_state;
  RebuildIconPixmap();
  if (bus_ != nullptr && sni_object_id_ != 0) {
    g_dbus_connection_emit_signal(bus_, nullptr, kSniObjectPath, kSniInterface,
                                  "NewIcon", nullptr, nullptr);
  }
}

void LinuxTrayManager::Initialize(
    ActionCallback on_action, AvailabilityCallback on_availability_changed) {
  on_action_ = std::move(on_action);
  on_availability_changed_ = std::move(on_availability_changed);
  if (initialized_) {
    return;
  }
  initialized_ = true;
  alive_ = std::make_shared<bool>(true);
  cancellable_ = g_cancellable_new();
  LoadWindowIcon();
  RebuildIconPixmap();

  sni_node_info_ = g_dbus_node_info_new_for_xml(kSniIntrospectionXml, nullptr);
  menu_node_info_ =
      g_dbus_node_info_new_for_xml(kDbusMenuIntrospectionXml, nullptr);
  if (sni_node_info_ == nullptr || menu_node_info_ == nullptr) {
    return;
  }

  g_autofree gchar* bus_name =
      g_strdup_printf("org.kde.StatusNotifierItem-%d-1", static_cast<int>(getpid()));
  sni_bus_name_ = bus_name;

  auto* token = new AsyncToken{this, alive_, 0};
  g_bus_get(G_BUS_TYPE_SESSION, cancellable_, OnBusReady, token);
}

void LinuxTrayManager::Destroy() {
  if (alive_) {
    *alive_ = false;
    alive_.reset();
  }
  if (cancellable_ != nullptr) {
    g_cancellable_cancel(cancellable_);
    g_clear_object(&cancellable_);
  }
  if (bus_ != nullptr) {
    if (host_registered_sub_id_ != 0) {
      g_dbus_connection_signal_unsubscribe(bus_, host_registered_sub_id_);
      host_registered_sub_id_ = 0;
    }
    if (host_unregistered_sub_id_ != 0) {
      g_dbus_connection_signal_unsubscribe(bus_, host_unregistered_sub_id_);
      host_unregistered_sub_id_ = 0;
    }
    if (watcher_props_sub_id_ != 0) {
      g_dbus_connection_signal_unsubscribe(bus_, watcher_props_sub_id_);
      watcher_props_sub_id_ = 0;
    }
    if (sni_object_id_ != 0) {
      g_dbus_connection_unregister_object(bus_, sni_object_id_);
      sni_object_id_ = 0;
    }
    if (menu_object_id_ != 0) {
      g_dbus_connection_unregister_object(bus_, menu_object_id_);
      menu_object_id_ = 0;
    }
  }
  if (watcher_watch_id_ != 0) {
    g_bus_unwatch_name(watcher_watch_id_);
    watcher_watch_id_ = 0;
  }
  if (owned_name_id_ != 0) {
    g_bus_unown_name(owned_name_id_);
    owned_name_id_ = 0;
  }
  g_clear_object(&bus_);
  g_clear_pointer(&sni_node_info_, g_dbus_node_info_unref);
  g_clear_pointer(&menu_node_info_, g_dbus_node_info_unref);
  g_clear_pointer(&icon_pixmap_variant_, g_variant_unref);
  g_clear_object(&window_icon_pixbuf_);

  initialized_ = false;
  bus_name_owned_ = false;
  watcher_present_ = false;
  register_in_flight_ = false;
  registered_with_watcher_ = false;
  host_registered_ = false;
  is_available_ = false;
  host_query_seq_ = 0;
  menu_items_.clear();
}

void LinuxTrayManager::UpdateTooltip(const std::string& tooltip_utf8) {
  tooltip_ = tooltip_utf8.empty() ? "FlSpeak" : tooltip_utf8;
  if (bus_ == nullptr || sni_object_id_ == 0) {
    return;
  }
  g_dbus_connection_emit_signal(bus_, nullptr, kSniObjectPath, kSniInterface,
                                "NewTitle", nullptr, nullptr);
  g_dbus_connection_emit_signal(bus_, nullptr, kSniObjectPath, kSniInterface,
                                "NewToolTip", nullptr, nullptr);
}

void LinuxTrayManager::UpdateMenu(std::vector<LinuxTrayMenuItem> items) {
  menu_items_ = std::move(items);
  ++menu_revision_;
  if (bus_ == nullptr || menu_object_id_ == 0) {
    return;
  }
  g_dbus_connection_emit_signal(
      bus_, nullptr, kMenuObjectPath, kDbusMenuInterface, "LayoutUpdated",
      g_variant_new("(ui)", menu_revision_, static_cast<gint32>(0)), nullptr);
}

void LinuxTrayManager::OnBusReady(GObject*, GAsyncResult* res,
                                  gpointer user_data) {
  std::unique_ptr<AsyncToken> token(static_cast<AsyncToken*>(user_data));
  g_autoptr(GError) error = nullptr;
  g_autoptr(GDBusConnection) connection = g_bus_get_finish(res, &error);
  if (token->alive.expired() || connection == nullptr || error != nullptr) {
    return;
  }
  token->self->SetupBus(connection);
}

void LinuxTrayManager::SetupBus(GDBusConnection* connection) {
  bus_ = G_DBUS_CONNECTION(g_object_ref(connection));

  static const GDBusInterfaceVTable kSniVTable = {
      OnSniMethodCall,
      OnSniGetProperty,
      nullptr,
      {nullptr, nullptr, nullptr, nullptr, nullptr, nullptr, nullptr, nullptr},
  };
  static const GDBusInterfaceVTable kMenuVTable = {
      OnMenuMethodCall,
      OnMenuGetProperty,
      nullptr,
      {nullptr, nullptr, nullptr, nullptr, nullptr, nullptr, nullptr, nullptr},
  };

  sni_object_id_ = g_dbus_connection_register_object(
      bus_, kSniObjectPath, sni_node_info_->interfaces[0], &kSniVTable, this,
      nullptr, nullptr);
  menu_object_id_ = g_dbus_connection_register_object(
      bus_, kMenuObjectPath, menu_node_info_->interfaces[0], &kMenuVTable, this,
      nullptr, nullptr);
  if (sni_object_id_ == 0 || menu_object_id_ == 0) {
    RecomputeAvailability();
    return;
  }

  owned_name_id_ = g_bus_own_name_on_connection(
      bus_, sni_bus_name_.c_str(), G_BUS_NAME_OWNER_FLAGS_NONE,
      OnBusNameAcquired, OnBusNameLost, this, nullptr);

  host_registered_sub_id_ = g_dbus_connection_signal_subscribe(
      bus_, kWatcherBusName, kWatcherInterface, "StatusNotifierHostRegistered",
      kWatcherObjectPath, nullptr, G_DBUS_SIGNAL_FLAGS_NONE, OnWatcherSignal,
      this, nullptr);
  host_unregistered_sub_id_ = g_dbus_connection_signal_subscribe(
      bus_, kWatcherBusName, kWatcherInterface,
      "StatusNotifierHostUnregistered", kWatcherObjectPath, nullptr,
      G_DBUS_SIGNAL_FLAGS_NONE, OnWatcherSignal, this, nullptr);
  watcher_props_sub_id_ = g_dbus_connection_signal_subscribe(
      bus_, kWatcherBusName, kDbusPropsInterface, "PropertiesChanged",
      kWatcherObjectPath, kWatcherInterface, G_DBUS_SIGNAL_FLAGS_NONE,
      OnWatcherPropsChanged, this, nullptr);

  watcher_watch_id_ = g_bus_watch_name_on_connection(
      bus_, kWatcherBusName, G_BUS_NAME_WATCHER_FLAGS_NONE, OnWatcherAppeared,
      OnWatcherVanished, this, nullptr);
}

void LinuxTrayManager::OnBusNameAcquired(GDBusConnection*, const gchar*,
                                         gpointer user_data) {
  auto* self = static_cast<LinuxTrayManager*>(user_data);
  self->bus_name_owned_ = true;
  self->RegisterWithWatcherIfReady();
  self->RecomputeAvailability();
}

void LinuxTrayManager::OnBusNameLost(GDBusConnection*, const gchar*,
                                     gpointer user_data) {
  auto* self = static_cast<LinuxTrayManager*>(user_data);
  self->bus_name_owned_ = false;
  self->registered_with_watcher_ = false;
  self->RecomputeAvailability();
}

void LinuxTrayManager::OnWatcherAppeared(GDBusConnection*, const gchar*,
                                         const gchar*, gpointer user_data) {
  auto* self = static_cast<LinuxTrayManager*>(user_data);
  self->watcher_present_ = true;
  self->registered_with_watcher_ = false;
  self->register_in_flight_ = false;
  self->QueryHostRegistered();
  self->RegisterWithWatcherIfReady();
  self->RecomputeAvailability();
}

void LinuxTrayManager::OnWatcherVanished(GDBusConnection*, const gchar*,
                                         gpointer user_data) {
  auto* self = static_cast<LinuxTrayManager*>(user_data);
  self->watcher_present_ = false;
  self->registered_with_watcher_ = false;
  self->register_in_flight_ = false;
  self->host_registered_ = false;
  self->RecomputeAvailability();
}

void LinuxTrayManager::OnWatcherSignal(GDBusConnection*, const gchar*,
                                       const gchar*, const gchar*,
                                       const gchar* signal_name, GVariant*,
                                       gpointer user_data) {
  auto* self = static_cast<LinuxTrayManager*>(user_data);
  if (g_strcmp0(signal_name, "StatusNotifierHostRegistered") == 0) {
    // 多宿主环境下不凭单一信号假设在线状态，统一向 Watcher 查询权威属性值。
    self->RegisterWithWatcherIfReady();
    self->QueryHostRegistered();
  } else if (g_strcmp0(signal_name, "StatusNotifierHostUnregistered") == 0) {
    self->QueryHostRegistered();
  }
}

void LinuxTrayManager::OnWatcherPropsChanged(GDBusConnection*, const gchar*,
                                             const gchar*, const gchar*,
                                             const gchar*,
                                             GVariant* parameters,
                                             gpointer user_data) {
  auto* self = static_cast<LinuxTrayManager*>(user_data);
  if (parameters == nullptr ||
      !g_variant_is_of_type(parameters, G_VARIANT_TYPE("(sa{sv}as)"))) {
    return;
  }
  const gchar* iface = nullptr;
  g_autoptr(GVariant) changed = nullptr;
  g_autoptr(GVariant) invalidated = nullptr;
  g_variant_get(parameters, "(&s@a{sv}@as)", &iface, &changed, &invalidated);
  if (g_strcmp0(iface, kWatcherInterface) != 0) {
    return;
  }
  gboolean registered = FALSE;
  if (changed != nullptr &&
      g_variant_lookup(changed, "IsStatusNotifierHostRegistered", "b",
                       &registered)) {
    // 推进序号使更早发出的在途 Get 查询回包作废，避免旧值覆盖更新后的属性变更。
    ++self->host_query_seq_;
    self->host_registered_ = registered != FALSE;
    if (self->host_registered_) {
      self->RegisterWithWatcherIfReady();
    }
    self->RecomputeAvailability();
    return;
  }
  if (invalidated != nullptr) {
    GVariantIter iter;
    const gchar* prop_name = nullptr;
    g_variant_iter_init(&iter, invalidated);
    while (g_variant_iter_next(&iter, "&s", &prop_name)) {
      if (g_strcmp0(prop_name, "IsStatusNotifierHostRegistered") == 0) {
        self->QueryHostRegistered();
        return;
      }
    }
  }
}

void LinuxTrayManager::RegisterWithWatcherIfReady() {
  if (bus_ == nullptr || !bus_name_owned_ || !watcher_present_ ||
      registered_with_watcher_ || register_in_flight_ ||
      sni_bus_name_.empty()) {
    return;
  }
  register_in_flight_ = true;
  auto* token = new AsyncToken{this, alive_, 0};
  g_dbus_connection_call(
      bus_, kWatcherBusName, kWatcherObjectPath, kWatcherInterface,
      "RegisterStatusNotifierItem", g_variant_new("(s)", sni_bus_name_.c_str()),
      nullptr, G_DBUS_CALL_FLAGS_NONE, -1, cancellable_, OnRegisterItemReply,
      token);
}

void LinuxTrayManager::OnRegisterItemReply(GObject* source_object,
                                           GAsyncResult* res,
                                           gpointer user_data) {
  std::unique_ptr<AsyncToken> token(static_cast<AsyncToken*>(user_data));
  g_autoptr(GError) error = nullptr;
  g_autoptr(GVariant) reply = g_dbus_connection_call_finish(
      G_DBUS_CONNECTION(source_object), res, &error);
  if (token->alive.expired()) {
    return;
  }
  LinuxTrayManager* self = token->self;
  self->register_in_flight_ = false;
  self->registered_with_watcher_ = (error == nullptr);
  self->RecomputeAvailability();
}

void LinuxTrayManager::QueryHostRegistered() {
  if (bus_ == nullptr || !watcher_present_) {
    return;
  }
  const uint64_t seq = ++host_query_seq_;
  auto* token = new AsyncToken{this, alive_, seq};
  g_dbus_connection_call(
      bus_, kWatcherBusName, kWatcherObjectPath, kDbusPropsInterface, "Get",
      g_variant_new("(ss)", kWatcherInterface,
                    "IsStatusNotifierHostRegistered"),
      G_VARIANT_TYPE("(v)"), G_DBUS_CALL_FLAGS_NONE, -1, cancellable_,
      OnHostRegisteredReply, token);
}

void LinuxTrayManager::OnHostRegisteredReply(GObject* source_object,
                                             GAsyncResult* res,
                                             gpointer user_data) {
  std::unique_ptr<AsyncToken> token(static_cast<AsyncToken*>(user_data));
  g_autoptr(GError) error = nullptr;
  g_autoptr(GVariant) reply = g_dbus_connection_call_finish(
      G_DBUS_CONNECTION(source_object), res, &error);
  if (token->alive.expired()) {
    return;
  }
  LinuxTrayManager* self = token->self;
  if (token->seq != self->host_query_seq_ || !self->watcher_present_) {
    return;
  }
  bool registered = false;
  if (error == nullptr && reply != nullptr) {
    g_autoptr(GVariant) inner = nullptr;
    g_variant_get(reply, "(v)", &inner);
    if (inner != nullptr &&
        g_variant_is_of_type(inner, G_VARIANT_TYPE_BOOLEAN)) {
      registered = g_variant_get_boolean(inner) != FALSE;
    }
  }
  self->host_registered_ = registered;
  if (self->host_registered_) {
    self->RegisterWithWatcherIfReady();
  }
  self->RecomputeAvailability();
}

void LinuxTrayManager::RecomputeAvailability() {
  const bool next = bus_ != nullptr && sni_object_id_ != 0 &&
                    menu_object_id_ != 0 && bus_name_owned_ &&
                    watcher_present_ && registered_with_watcher_ &&
                    host_registered_;
  if (next == is_available_) {
    return;
  }
  is_available_ = next;
  if (on_availability_changed_) {
    on_availability_changed_(is_available_);
  }
}

void LinuxTrayManager::OnSniMethodCall(GDBusConnection*, const gchar*,
                                       const gchar*, const gchar*,
                                       const gchar* method_name, GVariant*,
                                       GDBusMethodInvocation* invocation,
                                       gpointer user_data) {
  auto* self = static_cast<LinuxTrayManager*>(user_data);
  if (g_strcmp0(method_name, "Activate") == 0) {
    if (self->on_action_) {
      self->on_action_("primaryClick");
    }
    g_dbus_method_invocation_return_value(invocation, nullptr);
    return;
  }
  if (g_strcmp0(method_name, "ContextMenu") == 0 ||
      g_strcmp0(method_name, "SecondaryActivate") == 0 ||
      g_strcmp0(method_name, "Scroll") == 0) {
    g_dbus_method_invocation_return_value(invocation, nullptr);
    return;
  }
  g_dbus_method_invocation_return_error(
      invocation, G_DBUS_ERROR, G_DBUS_ERROR_UNKNOWN_METHOD,
      "Unknown StatusNotifierItem method: %s", method_name);
}

GVariant* LinuxTrayManager::OnSniGetProperty(GDBusConnection*, const gchar*,
                                             const gchar*, const gchar*,
                                             const gchar* property_name,
                                             GError** error,
                                             gpointer user_data) {
  auto* self = static_cast<LinuxTrayManager*>(user_data);
  if (g_strcmp0(property_name, "Category") == 0) {
    return g_variant_new_string("Communications");
  }
  if (g_strcmp0(property_name, "Id") == 0) {
    return g_variant_new_string(APPLICATION_ID);
  }
  if (g_strcmp0(property_name, "Title") == 0) {
    return g_variant_new_string(self->tooltip_.c_str());
  }
  if (g_strcmp0(property_name, "Status") == 0) {
    return g_variant_new_string("Active");
  }
  if (g_strcmp0(property_name, "WindowId") == 0) {
    return g_variant_new_uint32(0);
  }
  if (g_strcmp0(property_name, "IconName") == 0) {
    return g_variant_new_string("");
  }
  if (g_strcmp0(property_name, "IconPixmap") == 0) {
    return self->icon_pixmap_variant_ != nullptr
               ? g_variant_ref(self->icon_pixmap_variant_)
               : MakeEmptyPixmapArray();
  }
  if (g_strcmp0(property_name, "OverlayIconName") == 0 ||
      g_strcmp0(property_name, "AttentionIconName") == 0 ||
      g_strcmp0(property_name, "AttentionMovieName") == 0) {
    return g_variant_new_string("");
  }
  if (g_strcmp0(property_name, "OverlayIconPixmap") == 0 ||
      g_strcmp0(property_name, "AttentionIconPixmap") == 0) {
    return MakeEmptyPixmapArray();
  }
  if (g_strcmp0(property_name, "ToolTip") == 0) {
    return g_variant_new("(s@a(iiay)ss)", "", MakeEmptyPixmapArray(),
                         self->tooltip_.c_str(), "");
  }
  if (g_strcmp0(property_name, "ItemIsMenu") == 0) {
    return g_variant_new_boolean(FALSE);
  }
  if (g_strcmp0(property_name, "Menu") == 0) {
    return g_variant_new_object_path(kMenuObjectPath);
  }
  g_set_error(error, G_DBUS_ERROR, G_DBUS_ERROR_UNKNOWN_PROPERTY,
              "Unknown StatusNotifierItem property: %s", property_name);
  return nullptr;
}

GVariant* LinuxTrayManager::BuildMenuItemProperties(
    const LinuxTrayMenuItem& item) const {
  GVariantBuilder props;
  g_variant_builder_init(&props, G_VARIANT_TYPE("a{sv}"));
  if (item.separator) {
    g_variant_builder_add(&props, "{sv}", "type",
                          g_variant_new_string("separator"));
    g_variant_builder_add(&props, "{sv}", "visible",
                          g_variant_new_boolean(TRUE));
    return g_variant_builder_end(&props);
  }
  const std::string escaped = EscapeMenuLabel(item.label);
  g_variant_builder_add(&props, "{sv}", "label",
                        g_variant_new_string(escaped.c_str()));
  g_variant_builder_add(&props, "{sv}", "enabled",
                        g_variant_new_boolean(item.enabled ? TRUE : FALSE));
  g_variant_builder_add(&props, "{sv}", "visible", g_variant_new_boolean(TRUE));
  return g_variant_builder_end(&props);
}

GVariant* LinuxTrayManager::BuildMenuLayout(gint32 parent_id,
                                            gint32 recursion_depth) const {
  if (parent_id == 0) {
    GVariantBuilder props;
    g_variant_builder_init(&props, G_VARIANT_TYPE("a{sv}"));
    g_variant_builder_add(&props, "{sv}", "children-display",
                          g_variant_new_string("submenu"));

    GVariantBuilder children;
    g_variant_builder_init(&children, G_VARIANT_TYPE("av"));
    if (recursion_depth != 0) {
      for (size_t i = 0; i < menu_items_.size(); ++i) {
        GVariantBuilder grand_children;
        g_variant_builder_init(&grand_children, G_VARIANT_TYPE("av"));
        GVariant* child = g_variant_new(
            "(i@a{sv}@av)", static_cast<gint32>(i + 1),
            BuildMenuItemProperties(menu_items_[i]),
            g_variant_builder_end(&grand_children));
        g_variant_builder_add(&children, "v", child);
      }
    }
    return g_variant_new("(i@a{sv}@av)", static_cast<gint32>(0),
                         g_variant_builder_end(&props),
                         g_variant_builder_end(&children));
  }

  GVariantBuilder empty_children;
  g_variant_builder_init(&empty_children, G_VARIANT_TYPE("av"));
  if (parent_id > 0 &&
      static_cast<size_t>(parent_id) <= menu_items_.size()) {
    return g_variant_new(
        "(i@a{sv}@av)", parent_id,
        BuildMenuItemProperties(menu_items_[static_cast<size_t>(parent_id - 1)]),
        g_variant_builder_end(&empty_children));
  }

  GVariantBuilder empty_props;
  g_variant_builder_init(&empty_props, G_VARIANT_TYPE("a{sv}"));
  return g_variant_new("(i@a{sv}@av)", parent_id,
                       g_variant_builder_end(&empty_props),
                       g_variant_builder_end(&empty_children));
}

void LinuxTrayManager::HandleMenuEvent(gint32 id, const gchar* event_id) {
  if (g_strcmp0(event_id, "clicked") != 0 || id <= 0) {
    return;
  }
  const size_t index = static_cast<size_t>(id - 1);
  if (index >= menu_items_.size()) {
    return;
  }
  const auto& item = menu_items_[index];
  if (!item.separator && item.enabled && !item.id.empty() && on_action_) {
    on_action_(item.id);
  }
}

void LinuxTrayManager::OnMenuMethodCall(GDBusConnection*, const gchar*,
                                        const gchar*, const gchar*,
                                        const gchar* method_name,
                                        GVariant* parameters,
                                        GDBusMethodInvocation* invocation,
                                        gpointer user_data) {
  auto* self = static_cast<LinuxTrayManager*>(user_data);
  if (g_strcmp0(method_name, "GetLayout") == 0) {
    gint32 parent_id = 0;
    gint32 recursion_depth = -1;
    g_variant_get(parameters, "(ii@as)", &parent_id, &recursion_depth, nullptr);
    GVariant* layout = self->BuildMenuLayout(parent_id, recursion_depth);
    g_dbus_method_invocation_return_value(
        invocation, g_variant_new("(u@(ia{sv}av))", self->menu_revision_, layout));
    return;
  }
  if (g_strcmp0(method_name, "GetGroupProperties") == 0) {
    g_autoptr(GVariant) ids_var = nullptr;
    g_variant_get(parameters, "(@ai@as)", &ids_var, nullptr);
    GVariantBuilder out;
    g_variant_builder_init(&out, G_VARIANT_TYPE("a(ia{sv})"));
    if (ids_var != nullptr) {
      GVariantIter iter;
      gint32 id = 0;
      g_variant_iter_init(&iter, ids_var);
      while (g_variant_iter_next(&iter, "i", &id)) {
        if (id == 0) {
          GVariantBuilder root_props;
          g_variant_builder_init(&root_props, G_VARIANT_TYPE("a{sv}"));
          g_variant_builder_add(&root_props, "{sv}", "children-display",
                                g_variant_new_string("submenu"));
          g_variant_builder_add(&out, "(i@a{sv})", id,
                                g_variant_builder_end(&root_props));
        } else if (id > 0 &&
                   static_cast<size_t>(id) <= self->menu_items_.size()) {
          g_variant_builder_add(
              &out, "(i@a{sv})", id,
              self->BuildMenuItemProperties(
                  self->menu_items_[static_cast<size_t>(id - 1)]));
        }
      }
    }
    g_dbus_method_invocation_return_value(
        invocation, g_variant_new("(@a(ia{sv}))", g_variant_builder_end(&out)));
    return;
  }
  if (g_strcmp0(method_name, "GetProperty") == 0) {
    gint32 id = 0;
    const gchar* name = nullptr;
    g_variant_get(parameters, "(i&s)", &id, &name);
    if (id == 0 && g_strcmp0(name, "children-display") == 0) {
      g_dbus_method_invocation_return_value(
          invocation, g_variant_new("(v)", g_variant_new_string("submenu")));
      return;
    }
    if (id > 0 && static_cast<size_t>(id) <= self->menu_items_.size()) {
      const auto& item = self->menu_items_[static_cast<size_t>(id - 1)];
      if (g_strcmp0(name, "visible") == 0) {
        g_dbus_method_invocation_return_value(
            invocation, g_variant_new("(v)", g_variant_new_boolean(TRUE)));
        return;
      }
      if (item.separator && g_strcmp0(name, "type") == 0) {
        g_dbus_method_invocation_return_value(
            invocation,
            g_variant_new("(v)", g_variant_new_string("separator")));
        return;
      }
      if (!item.separator && g_strcmp0(name, "label") == 0) {
        const std::string escaped = EscapeMenuLabel(item.label);
        g_dbus_method_invocation_return_value(
            invocation,
            g_variant_new("(v)", g_variant_new_string(escaped.c_str())));
        return;
      }
      if (!item.separator && g_strcmp0(name, "enabled") == 0) {
        g_dbus_method_invocation_return_value(
            invocation,
            g_variant_new("(v)",
                          g_variant_new_boolean(item.enabled ? TRUE : FALSE)));
        return;
      }
    }
    g_dbus_method_invocation_return_error(
        invocation, G_DBUS_ERROR, G_DBUS_ERROR_INVALID_ARGS,
        "Unknown DBusMenu property %s for id %d", name != nullptr ? name : "",
        id);
    return;
  }
  if (g_strcmp0(method_name, "Event") == 0) {
    gint32 id = 0;
    const gchar* event_id = nullptr;
    g_variant_get(parameters, "(i&s@vu)", &id, &event_id, nullptr, nullptr);
    self->HandleMenuEvent(id, event_id);
    g_dbus_method_invocation_return_value(invocation, nullptr);
    return;
  }
  if (g_strcmp0(method_name, "EventGroup") == 0) {
    g_autoptr(GVariant) events = nullptr;
    g_variant_get(parameters, "(@a(isvu))", &events);
    if (events != nullptr) {
      GVariantIter iter;
      gint32 id = 0;
      const gchar* event_id = nullptr;
      g_variant_iter_init(&iter, events);
      while (g_variant_iter_next(&iter, "(i&s@vu)", &id, &event_id, nullptr,
                                 nullptr)) {
        self->HandleMenuEvent(id, event_id);
      }
    }
    GVariantBuilder errors;
    g_variant_builder_init(&errors, G_VARIANT_TYPE("ai"));
    g_dbus_method_invocation_return_value(
        invocation, g_variant_new("(@ai)", g_variant_builder_end(&errors)));
    return;
  }
  if (g_strcmp0(method_name, "AboutToShow") == 0) {
    g_dbus_method_invocation_return_value(invocation,
                                          g_variant_new("(b)", FALSE));
    return;
  }
  if (g_strcmp0(method_name, "AboutToShowGroup") == 0) {
    GVariantBuilder updates;
    GVariantBuilder errors;
    g_variant_builder_init(&updates, G_VARIANT_TYPE("ai"));
    g_variant_builder_init(&errors, G_VARIANT_TYPE("ai"));
    g_dbus_method_invocation_return_value(
        invocation, g_variant_new("(@ai@ai)", g_variant_builder_end(&updates),
                                  g_variant_builder_end(&errors)));
    return;
  }
  g_dbus_method_invocation_return_error(
      invocation, G_DBUS_ERROR, G_DBUS_ERROR_UNKNOWN_METHOD,
      "Unknown DBusMenu method: %s", method_name);
}

GVariant* LinuxTrayManager::OnMenuGetProperty(GDBusConnection*, const gchar*,
                                              const gchar*, const gchar*,
                                              const gchar* property_name,
                                              GError** error, gpointer) {
  if (g_strcmp0(property_name, "Version") == 0) {
    return g_variant_new_uint32(3);
  }
  if (g_strcmp0(property_name, "TextDirection") == 0) {
    return g_variant_new_string("ltr");
  }
  if (g_strcmp0(property_name, "Status") == 0) {
    return g_variant_new_string("normal");
  }
  if (g_strcmp0(property_name, "IconThemePath") == 0) {
    GVariantBuilder empty;
    g_variant_builder_init(&empty, G_VARIANT_TYPE("as"));
    return g_variant_builder_end(&empty);
  }
  g_set_error(error, G_DBUS_ERROR, G_DBUS_ERROR_UNKNOWN_PROPERTY,
              "Unknown DBusMenu property: %s", property_name);
  return nullptr;
}

}  // namespace flspeak

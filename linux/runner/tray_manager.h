#ifndef FLUTTER_TRAY_MANAGER_H_
#define FLUTTER_TRAY_MANAGER_H_

#include <gdk-pixbuf/gdk-pixbuf.h>
#include <gio/gio.h>

#include <cstdint>
#include <functional>
#include <memory>
#include <string>
#include <vector>

namespace flspeak {

enum class LinuxTrayIconState {
  kDisconnected,
  kOnline,
  kMuted,
  kDeafened,
  kAway,
};

struct LinuxTrayMenuItem {
  std::string id;
  std::string label;
  bool enabled = true;
  bool separator = false;
};

// Linux 零额外构建依赖的原生系统托盘管理器：直接基于 GIO GDBusConnection
// 实现 org.kde.StatusNotifierItem 与 com.canonical.dbusmenu，并实时监测
// org.kde.StatusNotifierWatcher 及 IsStatusNotifierHostRegistered 以保证无托盘
// 宿主环境（如原生 GNOME）下安全降级，绝不隐藏为不可达后台进程。
class LinuxTrayManager {
 public:
  using ActionCallback = std::function<void(const std::string&)>;
  using AvailabilityCallback = std::function<void(bool)>;

  LinuxTrayManager() = default;
  ~LinuxTrayManager();

  LinuxTrayManager(const LinuxTrayManager&) = delete;
  LinuxTrayManager& operator=(const LinuxTrayManager&) = delete;

  void Initialize(ActionCallback on_action,
                  AvailabilityCallback on_availability_changed);
  void Destroy();

  bool IsAvailable() const { return is_available_; }
  GdkPixbuf* GetWindowIcon() const { return window_icon_pixbuf_; }

  void UpdateIconState(const std::string& state_id);
  void UpdateTooltip(const std::string& tooltip_utf8);
  void UpdateMenu(std::vector<LinuxTrayMenuItem> items);

 private:
  struct AsyncToken {
    LinuxTrayManager* self;
    std::weak_ptr<bool> alive;
    uint64_t seq;
  };

  void LoadWindowIcon();
  void RebuildIconPixmap();
  void SetupBus(GDBusConnection* connection);
  void RegisterWithWatcherIfReady();
  void QueryHostRegistered();
  void RecomputeAvailability();

  GVariant* BuildMenuLayout(gint32 parent_id, gint32 recursion_depth) const;
  GVariant* BuildMenuItemProperties(const LinuxTrayMenuItem& item) const;
  void HandleMenuEvent(gint32 id, const gchar* event_id);

  static void OnBusReady(GObject* source_object, GAsyncResult* res,
                         gpointer user_data);
  static void OnBusNameAcquired(GDBusConnection* connection, const gchar* name,
                                gpointer user_data);
  static void OnBusNameLost(GDBusConnection* connection, const gchar* name,
                            gpointer user_data);
  static void OnWatcherAppeared(GDBusConnection* connection, const gchar* name,
                                const gchar* name_owner, gpointer user_data);
  static void OnWatcherVanished(GDBusConnection* connection, const gchar* name,
                                gpointer user_data);
  static void OnWatcherSignal(GDBusConnection* connection,
                              const gchar* sender_name,
                              const gchar* object_path,
                              const gchar* interface_name,
                              const gchar* signal_name, GVariant* parameters,
                              gpointer user_data);
  static void OnWatcherPropsChanged(GDBusConnection* connection,
                                    const gchar* sender_name,
                                    const gchar* object_path,
                                    const gchar* interface_name,
                                    const gchar* signal_name,
                                    GVariant* parameters, gpointer user_data);
  static void OnRegisterItemReply(GObject* source_object, GAsyncResult* res,
                                  gpointer user_data);
  static void OnHostRegisteredReply(GObject* source_object, GAsyncResult* res,
                                    gpointer user_data);

  static void OnSniMethodCall(GDBusConnection* connection, const gchar* sender,
                              const gchar* object_path,
                              const gchar* interface_name,
                              const gchar* method_name, GVariant* parameters,
                              GDBusMethodInvocation* invocation,
                              gpointer user_data);
  static GVariant* OnSniGetProperty(GDBusConnection* connection,
                                    const gchar* sender,
                                    const gchar* object_path,
                                    const gchar* interface_name,
                                    const gchar* property_name, GError** error,
                                    gpointer user_data);

  static void OnMenuMethodCall(GDBusConnection* connection, const gchar* sender,
                               const gchar* object_path,
                               const gchar* interface_name,
                               const gchar* method_name, GVariant* parameters,
                               GDBusMethodInvocation* invocation,
                               gpointer user_data);
  static GVariant* OnMenuGetProperty(GDBusConnection* connection,
                                     const gchar* sender,
                                     const gchar* object_path,
                                     const gchar* interface_name,
                                     const gchar* property_name, GError** error,
                                     gpointer user_data);

  std::shared_ptr<bool> alive_;
  GCancellable* cancellable_ = nullptr;
  GDBusConnection* bus_ = nullptr;
  GDBusNodeInfo* sni_node_info_ = nullptr;
  GDBusNodeInfo* menu_node_info_ = nullptr;

  guint sni_object_id_ = 0;
  guint menu_object_id_ = 0;
  guint owned_name_id_ = 0;
  guint watcher_watch_id_ = 0;
  guint host_registered_sub_id_ = 0;
  guint host_unregistered_sub_id_ = 0;
  guint watcher_props_sub_id_ = 0;

  std::string sni_bus_name_;
  bool initialized_ = false;
  bool bus_name_owned_ = false;
  bool watcher_present_ = false;
  bool register_in_flight_ = false;
  bool registered_with_watcher_ = false;
  bool host_registered_ = false;
  bool is_available_ = false;
  uint64_t host_query_seq_ = 0;

  GdkPixbuf* window_icon_pixbuf_ = nullptr;
  GVariant* icon_pixmap_variant_ = nullptr;
  LinuxTrayIconState icon_state_ = LinuxTrayIconState::kDisconnected;

  std::string tooltip_ = "FlSpeak";
  std::vector<LinuxTrayMenuItem> menu_items_;
  guint32 menu_revision_ = 1;

  ActionCallback on_action_;
  AvailabilityCallback on_availability_changed_;
};

}  // namespace flspeak

#endif  // FLUTTER_TRAY_MANAGER_H_

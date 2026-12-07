#if defined(__linux__) && defined(HAVE_LIBPIPEWIRE)

#include "pipewire_loopback_capturer.h"

#include <dlfcn.h>
#include <unistd.h>

#include <cerrno>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <iostream>
#include <mutex>

#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Wmissing-field-initializers"
#include <pipewire/keys.h>
#include <pipewire/link.h>
#include <pipewire/pipewire.h>
#include <spa/param/audio/format-utils.h>
#include <spa/pod/builder.h>
#include <spa/utils/dict.h>
#include <spa/utils/hook.h>
#pragma GCC diagnostic pop

namespace flutter_webrtc_plugin {

namespace {

constexpr int kBitsPerSample = 16;
constexpr int kSampleRate = 48000;
constexpr size_t kChannels = 2;
constexpr size_t kFramesPer10ms = kSampleRate / 100;  // 480
constexpr size_t kFrameBytes = kFramesPer10ms * kChannels * sizeof(int16_t);
constexpr int kMaxPidWalkDepth = 32;

// Dynamically resolved libpipewire-0.3.so.0 symbol table.
struct PipeWireApi {
  void* handle = nullptr;
  bool loaded = false;

  void (*init)(int*, char***) = nullptr;
  pw_thread_loop* (*thread_loop_new)(const char*, const spa_dict*) = nullptr;
  void (*thread_loop_destroy)(pw_thread_loop*) = nullptr;
  pw_loop* (*thread_loop_get_loop)(pw_thread_loop*) = nullptr;
  int (*thread_loop_start)(pw_thread_loop*) = nullptr;
  void (*thread_loop_stop)(pw_thread_loop*) = nullptr;
  void (*thread_loop_lock)(pw_thread_loop*) = nullptr;
  void (*thread_loop_unlock)(pw_thread_loop*) = nullptr;
  pw_context* (*context_new)(pw_loop*, pw_properties*, size_t) = nullptr;
  void (*context_destroy)(pw_context*) = nullptr;
  pw_core* (*context_connect)(pw_context*, pw_properties*, size_t) = nullptr;
  int (*core_disconnect)(pw_core*) = nullptr;
  void (*proxy_destroy)(pw_proxy*) = nullptr;
  pw_stream* (*stream_new)(pw_core*, const char*, pw_properties*) = nullptr;
  void (*stream_destroy)(pw_stream*) = nullptr;
  void (*stream_add_listener)(pw_stream*,
                              spa_hook*,
                              const pw_stream_events*,
                              void*) = nullptr;
  int (*stream_connect)(pw_stream*,
                        enum pw_direction,
                        uint32_t,
                        enum pw_stream_flags,
                        const spa_pod**,
                        uint32_t) = nullptr;
  uint32_t (*stream_get_node_id)(pw_stream*) = nullptr;
  pw_buffer* (*stream_dequeue_buffer)(pw_stream*) = nullptr;
  int (*stream_queue_buffer)(pw_stream*, pw_buffer*) = nullptr;
  pw_properties* (*properties_new)(const char*, ...) = nullptr;
  int (*properties_set)(pw_properties*, const char*, const char*) = nullptr;
  void (*properties_free)(pw_properties*) = nullptr;
};

template <typename Fn>
bool LoadSymbol(void* handle, const char* name, Fn* out) {
  void* sym = dlsym(handle, name);
  if (!sym) return false;
  *out = reinterpret_cast<Fn>(sym);
  return true;
}

const PipeWireApi* GetPipeWireApi() {
  static PipeWireApi api;
  static std::once_flag once;
  std::call_once(once, []() {
    api.handle = dlopen("libpipewire-0.3.so.0", RTLD_LAZY | RTLD_LOCAL);
    if (!api.handle) {
      api.handle = dlopen("libpipewire-0.3.so", RTLD_LAZY | RTLD_LOCAL);
    }
    if (!api.handle) return;

    const bool ok =
        LoadSymbol(api.handle, "pw_init", &api.init) &&
        LoadSymbol(api.handle, "pw_thread_loop_new", &api.thread_loop_new) &&
        LoadSymbol(api.handle, "pw_thread_loop_destroy",
                   &api.thread_loop_destroy) &&
        LoadSymbol(api.handle, "pw_thread_loop_get_loop",
                   &api.thread_loop_get_loop) &&
        LoadSymbol(api.handle, "pw_thread_loop_start",
                   &api.thread_loop_start) &&
        LoadSymbol(api.handle, "pw_thread_loop_stop", &api.thread_loop_stop) &&
        LoadSymbol(api.handle, "pw_thread_loop_lock", &api.thread_loop_lock) &&
        LoadSymbol(api.handle, "pw_thread_loop_unlock",
                   &api.thread_loop_unlock) &&
        LoadSymbol(api.handle, "pw_context_new", &api.context_new) &&
        LoadSymbol(api.handle, "pw_context_destroy", &api.context_destroy) &&
        LoadSymbol(api.handle, "pw_context_connect", &api.context_connect) &&
        LoadSymbol(api.handle, "pw_core_disconnect", &api.core_disconnect) &&
        LoadSymbol(api.handle, "pw_proxy_destroy", &api.proxy_destroy) &&
        LoadSymbol(api.handle, "pw_stream_new", &api.stream_new) &&
        LoadSymbol(api.handle, "pw_stream_destroy", &api.stream_destroy) &&
        LoadSymbol(api.handle, "pw_stream_add_listener",
                   &api.stream_add_listener) &&
        LoadSymbol(api.handle, "pw_stream_connect", &api.stream_connect) &&
        LoadSymbol(api.handle, "pw_stream_get_node_id",
                   &api.stream_get_node_id) &&
        LoadSymbol(api.handle, "pw_stream_dequeue_buffer",
                   &api.stream_dequeue_buffer) &&
        LoadSymbol(api.handle, "pw_stream_queue_buffer",
                   &api.stream_queue_buffer) &&
        LoadSymbol(api.handle, "pw_properties_new", &api.properties_new) &&
        LoadSymbol(api.handle, "pw_properties_set", &api.properties_set) &&
        LoadSymbol(api.handle, "pw_properties_free", &api.properties_free);

    if (!ok) {
      dlclose(api.handle);
      api.handle = nullptr;
      return;
    }

    api.init(nullptr, nullptr);
    api.loaded = true;
  });
  return api.loaded ? &api : nullptr;
}

bool ParseUint32(const char* str, uint32_t* out) {
  if (!str || str[0] == '\0') return false;
  errno = 0;
  char* end = nullptr;
  const unsigned long val = std::strtoul(str, &end, 10);
  if (errno != 0 || end == str || *end != '\0') return false;
  *out = static_cast<uint32_t>(val);
  return true;
}

bool ParsePid(const char* str, pid_t* out) {
  if (!str || str[0] == '\0') return false;
  errno = 0;
  char* end = nullptr;
  const long val = std::strtol(str, &end, 10);
  if (errno != 0 || end == str || *end != '\0' || val <= 0) return false;
  *out = static_cast<pid_t>(val);
  return true;
}

// Reads parent PID from /proc/<pid>/stat, skipping past the last ')' so process
// names containing spaces or parentheses are parsed reliably.
pid_t ReadParentPid(pid_t pid) {
  if (pid <= 1) return 0;
  std::ifstream stat_file("/proc/" + std::to_string(pid) + "/stat");
  if (!stat_file.is_open()) return 0;
  std::string line;
  if (!std::getline(stat_file, line)) return 0;

  const size_t rparen = line.rfind(')');
  if (rparen == std::string::npos || rparen + 2 >= line.size()) return 0;

  // Format after ')': " <state> <ppid> ..."
  const char* p = line.c_str() + rparen + 1;
  while (*p == ' ') ++p;
  if (*p == '\0') return 0;
  ++p;  // Skip single-character process state.
  while (*p == ' ') ++p;

  errno = 0;
  char* end = nullptr;
  const long ppid = std::strtol(p, &end, 10);
  if (errno != 0 || end == p || ppid <= 0) return 0;
  return static_cast<pid_t>(ppid);
}

bool IsSameOrDescendantPid(pid_t candidate, pid_t ancestor) {
  if (candidate <= 0 || ancestor <= 0) return false;
  pid_t cur = candidate;
  for (int depth = 0; depth < kMaxPidWalkDepth && cur > 1; ++depth) {
    if (cur == ancestor) return true;
    const pid_t parent = ReadParentPid(cur);
    if (parent <= 1 || parent == cur) break;
    cur = parent;
  }
  return false;
}

struct TrackedNode {
  uint32_t id = 0;
  uint32_t client_id = 0;
  pid_t pid = 0;
  bool has_pid = false;
  bool is_output_audio = false;
};

struct TrackedPort {
  uint32_t id = 0;
  uint32_t node_id = 0;
  bool is_output = false;
  bool is_input = false;
  std::string channel;
  uint32_t port_index = 0;
};

struct LinkKey {
  uint32_t out_port = 0;
  uint32_t in_port = 0;

  bool operator<(const LinkKey& other) const {
    if (out_port != other.out_port) return out_port < other.out_port;
    return in_port < other.in_port;
  }
};

}  // namespace

struct PipeWireLoopbackCapturer::Impl {
  PipeWireLoopbackCapturer* owner = nullptr;
  const PipeWireApi* api = nullptr;

  pw_thread_loop* thread_loop = nullptr;
  bool thread_loop_started = false;
  pw_context* context = nullptr;
  pw_core* core = nullptr;
  pw_registry* registry = nullptr;
  pw_stream* stream = nullptr;

  spa_hook registry_listener = {};
  bool registry_listener_added = false;
  spa_hook stream_listener = {};
  bool stream_listener_added = false;

  uint32_t own_node_id = PW_ID_ANY;

  std::map<uint32_t, pid_t> client_pids;
  std::map<uint32_t, TrackedNode> nodes;
  std::map<uint32_t, TrackedPort> ports;
  std::map<LinkKey, pw_proxy*> links;

  std::vector<uint8_t> pcm_accum;

  pid_t EffectiveNodePid(const TrackedNode& node) const {
    if (node.has_pid && node.pid > 0) return node.pid;
    if (node.client_id != 0) {
      auto it = client_pids.find(node.client_id);
      if (it != client_pids.end()) return it->second;
    }
    return 0;
  }

  bool ShouldCaptureNode(const TrackedNode& node) const {
    if (!node.is_output_audio) return false;
    if (own_node_id != PW_ID_ANY && node.id == own_node_id) return false;

    const pid_t node_pid = EffectiveNodePid(node);
    if (owner->target_pid_ > 0) {
      // Window isolation: strictly match target PID or its descendants.
      return IsSameOrDescendantPid(node_pid, owner->target_pid_);
    }

    // Screen capture: include all audio outputs except self and descendants.
    if (node_pid > 0 && IsSameOrDescendantPid(node_pid, owner->self_pid_)) {
      return false;
    }
    return true;
  }

  void EnsureLink(uint32_t out_node,
                  uint32_t out_port,
                  uint32_t in_node,
                  uint32_t in_port) {
    const LinkKey key{out_port, in_port};
    if (links.find(key) != links.end()) return;
    if (!core || !api) return;

    pw_properties* props = api->properties_new(
        PW_KEY_OBJECT_LINGER, "false", static_cast<const char*>(nullptr));
    if (!props) return;

    const std::string out_node_str = std::to_string(out_node);
    const std::string out_port_str = std::to_string(out_port);
    const std::string in_node_str = std::to_string(in_node);
    const std::string in_port_str = std::to_string(in_port);

    api->properties_set(props, PW_KEY_LINK_OUTPUT_NODE, out_node_str.c_str());
    api->properties_set(props, PW_KEY_LINK_OUTPUT_PORT, out_port_str.c_str());
    api->properties_set(props, PW_KEY_LINK_INPUT_NODE, in_node_str.c_str());
    api->properties_set(props, PW_KEY_LINK_INPUT_PORT, in_port_str.c_str());

    pw_proxy* proxy = reinterpret_cast<pw_proxy*>(pw_core_create_object(
        core, "link-factory", PW_TYPE_INTERFACE_Link, PW_VERSION_LINK,
        &props->dict, 0));
    api->properties_free(props);

    if (proxy) {
      links[key] = proxy;
    }
  }

  void RemoveLinksForPort(uint32_t port_id) {
    for (auto it = links.begin(); it != links.end();) {
      if (it->first.out_port == port_id || it->first.in_port == port_id) {
        if (it->second && api) {
          api->proxy_destroy(it->second);
        }
        it = links.erase(it);
      } else {
        ++it;
      }
    }
  }

  void ReconcileLinks() {
    if (!stream || !api) return;
    if (own_node_id == PW_ID_ANY) {
      own_node_id = api->stream_get_node_id(stream);
    }
    if (own_node_id == PW_ID_ANY) return;

    // Prune any existing links whose output node is no longer eligible (e.g.,
    // when a Client global with our self PID arrives after its Node global).
    for (auto it = links.begin(); it != links.end();) {
      auto port_it = ports.find(it->first.out_port);
      bool keep = false;
      if (port_it != ports.end() && port_it->second.is_output) {
        auto node_it = nodes.find(port_it->second.node_id);
        if (node_it != nodes.end() && ShouldCaptureNode(node_it->second)) {
          keep = true;
        }
      }
      if (!keep) {
        if (it->second) {
          api->proxy_destroy(it->second);
        }
        it = links.erase(it);
      } else {
        ++it;
      }
    }

    // Locate our stream's FL and FR input ports.
    uint32_t in_fl = PW_ID_ANY;
    uint32_t in_fr = PW_ID_ANY;
    for (const auto& entry : ports) {
      const TrackedPort& port = entry.second;
      if (port.node_id != own_node_id || !port.is_input) continue;
      if (port.channel == "FL") {
        in_fl = port.id;
      } else if (port.channel == "FR") {
        in_fr = port.id;
      } else if (in_fl == PW_ID_ANY && port.port_index == 0) {
        in_fl = port.id;
      } else if (in_fr == PW_ID_ANY && port.port_index == 1) {
        in_fr = port.id;
      }
    }
    if (in_fl == PW_ID_ANY && in_fr == PW_ID_ANY) return;
    if (in_fl == PW_ID_ANY) in_fl = in_fr;
    if (in_fr == PW_ID_ANY) in_fr = in_fl;

    // Link all matching output audio nodes' ports into our input ports.
    for (const auto& entry : ports) {
      const TrackedPort& port = entry.second;
      if (!port.is_output) continue;
      auto node_it = nodes.find(port.node_id);
      if (node_it == nodes.end() || !ShouldCaptureNode(node_it->second)) {
        continue;
      }

      if (port.channel == "FL") {
        EnsureLink(port.node_id, port.id, own_node_id, in_fl);
      } else if (port.channel == "FR") {
        EnsureLink(port.node_id, port.id, own_node_id, in_fr);
      } else if (port.channel == "MONO" || port.channel == "FC") {
        EnsureLink(port.node_id, port.id, own_node_id, in_fl);
        if (in_fr != in_fl) {
          EnsureLink(port.node_id, port.id, own_node_id, in_fr);
        }
      } else {
        // Fall back to port index for empty or non-standard channel names
        // (such as AUX0/AUX1 from Chromium or JACK clients).
        if (port.port_index == 0) {
          EnsureLink(port.node_id, port.id, own_node_id, in_fl);
        } else if (port.port_index == 1) {
          EnsureLink(port.node_id, port.id, own_node_id, in_fr);
        }
      }
    }
  }

  void AppendAndFlushPcm(const uint8_t* data, size_t size) {
    if (!owner->running_.load() || !owner->source_ || size == 0) return;

    pcm_accum.insert(pcm_accum.end(), data, data + size);
    size_t offset = 0;
    while (pcm_accum.size() - offset >= kFrameBytes) {
      if (!owner->running_.load()) break;
      owner->source_->CaptureFrame(pcm_accum.data() + offset, kBitsPerSample,
                                   kSampleRate, kChannels, kFramesPer10ms);
      offset += kFrameBytes;
    }
    if (offset > 0) {
      pcm_accum.erase(pcm_accum.begin(),
                      pcm_accum.begin() + static_cast<std::ptrdiff_t>(offset));
    }
  }

  static void OnRegistryGlobal(void* userdata,
                               uint32_t id,
                               uint32_t /*permissions*/,
                               const char* type,
                               uint32_t /*version*/,
                               const spa_dict* props) {
    auto* self = static_cast<Impl*>(userdata);
    if (!self || !type || !props) return;

    if (std::strcmp(type, PW_TYPE_INTERFACE_Client) == 0) {
      const char* pid_str = spa_dict_lookup(props, PW_KEY_APP_PROCESS_ID);
      pid_t pid = 0;
      if (ParsePid(pid_str, &pid)) {
        self->client_pids[id] = pid;
        self->ReconcileLinks();
      }
      return;
    }

    if (std::strcmp(type, PW_TYPE_INTERFACE_Node) == 0) {
      const char* media_class = spa_dict_lookup(props, PW_KEY_MEDIA_CLASS);
      if (!media_class ||
          std::strcmp(media_class, "Stream/Output/Audio") != 0) {
        return;
      }

      TrackedNode node;
      node.id = id;
      node.is_output_audio = true;
      const char* pid_str = spa_dict_lookup(props, PW_KEY_APP_PROCESS_ID);
      if (ParsePid(pid_str, &node.pid)) {
        node.has_pid = true;
      }
      const char* client_str = spa_dict_lookup(props, PW_KEY_CLIENT_ID);
      uint32_t client_id = 0;
      if (ParseUint32(client_str, &client_id)) {
        node.client_id = client_id;
      }
      self->nodes[id] = node;
      self->ReconcileLinks();
      return;
    }

    if (std::strcmp(type, PW_TYPE_INTERFACE_Port) == 0) {
      const char* node_id_str = spa_dict_lookup(props, PW_KEY_NODE_ID);
      uint32_t node_id = 0;
      if (!ParseUint32(node_id_str, &node_id)) return;

      const char* dir = spa_dict_lookup(props, PW_KEY_PORT_DIRECTION);
      if (!dir) return;

      TrackedPort port;
      port.id = id;
      port.node_id = node_id;
      port.is_output = (std::strcmp(dir, "out") == 0);
      port.is_input = (std::strcmp(dir, "in") == 0);
      if (!port.is_output && !port.is_input) return;

      const char* channel = spa_dict_lookup(props, PW_KEY_AUDIO_CHANNEL);
      if (channel) {
        port.channel = channel;
      }
      const char* port_idx_str = spa_dict_lookup(props, PW_KEY_PORT_ID);
      uint32_t port_idx = 0;
      if (ParseUint32(port_idx_str, &port_idx)) {
        port.port_index = port_idx;
      }

      self->ports[id] = port;
      self->ReconcileLinks();
    }
  }

  static void OnRegistryGlobalRemove(void* userdata, uint32_t id) {
    auto* self = static_cast<Impl*>(userdata);
    if (!self) return;

    self->client_pids.erase(id);

    auto port_it = self->ports.find(id);
    if (port_it != self->ports.end()) {
      self->RemoveLinksForPort(id);
      self->ports.erase(port_it);
    }

    auto node_it = self->nodes.find(id);
    if (node_it != self->nodes.end()) {
      for (auto pit = self->ports.begin(); pit != self->ports.end();) {
        if (pit->second.node_id == id) {
          self->RemoveLinksForPort(pit->first);
          pit = self->ports.erase(pit);
        } else {
          ++pit;
        }
      }
      self->nodes.erase(node_it);
    }
  }

  static void OnStreamStateChanged(void* userdata,
                                   enum pw_stream_state /*old*/,
                                   enum pw_stream_state state,
                                   const char* /*error*/) {
    auto* self = static_cast<Impl*>(userdata);
    if (!self || !self->stream || !self->api) return;
    if (state == PW_STREAM_STATE_PAUSED || state == PW_STREAM_STATE_STREAMING) {
      self->own_node_id = self->api->stream_get_node_id(self->stream);
      self->ReconcileLinks();
    }
  }

  static void OnStreamProcess(void* userdata) {
    auto* self = static_cast<Impl*>(userdata);
    if (!self || !self->stream || !self->api) return;

    pw_buffer* b = self->api->stream_dequeue_buffer(self->stream);
    if (!b) return;

    spa_buffer* buf = b->buffer;
    if (buf && buf->n_datas > 0 && buf->datas[0].data != nullptr &&
        buf->datas[0].chunk != nullptr) {
      const spa_chunk* chunk = buf->datas[0].chunk;
      const uint32_t maxsize = buf->datas[0].maxsize;
      if ((chunk->flags & SPA_CHUNK_FLAG_CORRUPTED) == 0 &&
          chunk->offset <= maxsize &&
          chunk->size <= maxsize - chunk->offset && chunk->size > 0) {
        const uint8_t* raw =
            static_cast<const uint8_t*>(buf->datas[0].data) + chunk->offset;
        self->AppendAndFlushPcm(raw, chunk->size);
      }
    }

    self->api->stream_queue_buffer(self->stream, b);
  }
};

// ---------------------------------------------------------------------------
// PipeWireLoopbackCapturer
// ---------------------------------------------------------------------------

PipeWireLoopbackCapturer::PipeWireLoopbackCapturer(pid_t target_pid)
    : target_pid_(target_pid), self_pid_(getpid()) {}

PipeWireLoopbackCapturer::~PipeWireLoopbackCapturer() {
  Stop();
}

bool PipeWireLoopbackCapturer::IsAvailable() {
  const PipeWireApi* api = GetPipeWireApi();
  if (!api) return false;

  pw_thread_loop* loop = api->thread_loop_new("flspeak_pw_probe", nullptr);
  if (!loop) return false;

  pw_context* ctx =
      api->context_new(api->thread_loop_get_loop(loop), nullptr, 0);
  if (!ctx) {
    api->thread_loop_destroy(loop);
    return false;
  }

  pw_core* core = api->context_connect(ctx, nullptr, 0);
  const bool available = (core != nullptr);

  if (core) api->core_disconnect(core);
  api->context_destroy(ctx);
  api->thread_loop_destroy(loop);
  return available;
}

bool PipeWireLoopbackCapturer::Start(scoped_refptr<RTCAudioSource> source) {
  if (running_.load()) return true;

  const PipeWireApi* api = GetPipeWireApi();
  if (!api) {
    std::cerr << "[LoopbackCapturer] libpipewire-0.3 unavailable.\n";
    return false;
  }

  source_ = source;
  impl_ = std::make_unique<Impl>();
  impl_->owner = this;
  impl_->api = api;

  impl_->thread_loop = api->thread_loop_new("flspeak_pw_audio", nullptr);
  if (!impl_->thread_loop) {
    Cleanup();
    return false;
  }

  impl_->context = api->context_new(
      api->thread_loop_get_loop(impl_->thread_loop), nullptr, 0);
  if (!impl_->context) {
    Cleanup();
    return false;
  }

  impl_->core = api->context_connect(impl_->context, nullptr, 0);
  if (!impl_->core) {
    std::cerr << "[LoopbackCapturer] PipeWire daemon connection failed.\n";
    Cleanup();
    return false;
  }

  impl_->registry =
      pw_core_get_registry(impl_->core, PW_VERSION_REGISTRY, 0);
  if (!impl_->registry) {
    Cleanup();
    return false;
  }

  static const pw_registry_events kRegistryEvents = []() {
    pw_registry_events ev = {};
    ev.version = PW_VERSION_REGISTRY_EVENTS;
    ev.global = &Impl::OnRegistryGlobal;
    ev.global_remove = &Impl::OnRegistryGlobalRemove;
    return ev;
  }();

  pw_registry_add_listener(impl_->registry, &impl_->registry_listener,
                           &kRegistryEvents, impl_.get());
  impl_->registry_listener_added = true;

  pw_properties* stream_props = api->properties_new(
      PW_KEY_MEDIA_TYPE, "Audio", static_cast<const char*>(nullptr));
  if (!stream_props) {
    Cleanup();
    return false;
  }
  api->properties_set(stream_props, PW_KEY_MEDIA_CATEGORY, "Capture");
  api->properties_set(stream_props, PW_KEY_MEDIA_ROLE, "Screen");
  api->properties_set(stream_props, PW_KEY_NODE_NAME, "flspeak_screen_audio");
#ifdef PW_KEY_NODE_AUTOCONNECT
  api->properties_set(stream_props, PW_KEY_NODE_AUTOCONNECT, "false");
#else
  api->properties_set(stream_props, "node.autoconnect", "false");
#endif
  api->properties_set(stream_props, PW_KEY_NODE_LATENCY, "480/48000");
#ifdef PW_KEY_STREAM_CAPTURE_SINK
  api->properties_set(stream_props, PW_KEY_STREAM_CAPTURE_SINK, "false");
#else
  api->properties_set(stream_props, "stream.capture.sink", "false");
#endif

  impl_->stream =
      api->stream_new(impl_->core, "FlSpeak Screen Audio", stream_props);
  if (!impl_->stream) {
    Cleanup();
    return false;
  }

  static const pw_stream_events kStreamEvents = []() {
    pw_stream_events ev = {};
    ev.version = PW_VERSION_STREAM_EVENTS;
    ev.state_changed = &Impl::OnStreamStateChanged;
    ev.process = &Impl::OnStreamProcess;
    return ev;
  }();

  api->stream_add_listener(impl_->stream, &impl_->stream_listener,
                           &kStreamEvents, impl_.get());
  impl_->stream_listener_added = true;

  uint8_t pod_buffer[1024];
  spa_pod_builder b = {};
  spa_pod_builder_init(&b, pod_buffer, sizeof(pod_buffer));

  spa_audio_info_raw audio_info = {};
  audio_info.format = SPA_AUDIO_FORMAT_S16;
  audio_info.rate = kSampleRate;
  audio_info.channels = kChannels;
  audio_info.position[0] = SPA_AUDIO_CHANNEL_FL;
  audio_info.position[1] = SPA_AUDIO_CHANNEL_FR;

  const spa_pod* params[1] = {
      spa_format_audio_raw_build(&b, SPA_PARAM_EnumFormat, &audio_info),
  };
  if (params[0] == nullptr) {
    Cleanup();
    return false;
  }

  if (api->stream_connect(impl_->stream, PW_DIRECTION_INPUT, PW_ID_ANY,
                          PW_STREAM_FLAG_MAP_BUFFERS, params, 1) < 0) {
    std::cerr << "[LoopbackCapturer] pw_stream_connect failed.\n";
    Cleanup();
    return false;
  }

  running_.store(true);

  if (api->thread_loop_start(impl_->thread_loop) < 0) {
    std::cerr << "[LoopbackCapturer] pw_thread_loop_start failed.\n";
    running_.store(false);
    Cleanup();
    return false;
  }
  impl_->thread_loop_started = true;

  return true;
}

void PipeWireLoopbackCapturer::Stop() {
  if (!running_.exchange(false)) return;
  Cleanup();
}

void PipeWireLoopbackCapturer::Cleanup() {
  if (impl_) {
    const PipeWireApi* api = impl_->api;
    if (impl_->thread_loop && impl_->thread_loop_started && api) {
      // Stopping the thread loop joins its thread so no callbacks run during
      // teardown.
      api->thread_loop_stop(impl_->thread_loop);
      impl_->thread_loop_started = false;
    }

    if (impl_->registry_listener_added) {
      spa_hook_remove(&impl_->registry_listener);
      impl_->registry_listener_added = false;
    }
    if (impl_->stream_listener_added) {
      spa_hook_remove(&impl_->stream_listener);
      impl_->stream_listener_added = false;
    }

    if (api) {
      for (auto& entry : impl_->links) {
        if (entry.second) {
          api->proxy_destroy(entry.second);
        }
      }
      impl_->links.clear();

      if (impl_->stream) {
        api->stream_destroy(impl_->stream);
        impl_->stream = nullptr;
      }
      if (impl_->registry) {
        api->proxy_destroy(reinterpret_cast<pw_proxy*>(impl_->registry));
        impl_->registry = nullptr;
      }
      if (impl_->core) {
        api->core_disconnect(impl_->core);
        impl_->core = nullptr;
      }
      if (impl_->context) {
        api->context_destroy(impl_->context);
        impl_->context = nullptr;
      }
      if (impl_->thread_loop) {
        api->thread_loop_destroy(impl_->thread_loop);
        impl_->thread_loop = nullptr;
      }
    }

    impl_.reset();
  }
  source_ = nullptr;
}

}  // namespace flutter_webrtc_plugin

#endif  // __linux__ && HAVE_LIBPIPEWIRE

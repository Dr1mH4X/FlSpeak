#include "headless_bridge.h"

#include <malloc.h>

#include <cstdint>
#include <cstring>
#include <utility>

#include "utils.h"

namespace flspeak {
namespace {

// 无异常极简 JSON 读取游标（适配 Windows runner 的 _HAS_EXCEPTIONS=0 构建约束）。
class JsonCursor {
 public:
  JsonCursor(const char* data, size_t length)
      : cur_(data), end_(data + length) {}

  void SkipWhitespace() {
    while (cur_ < end_) {
      const char ch = *cur_;
      if (ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n') {
        ++cur_;
      } else {
        break;
      }
    }
  }

  bool AtEnd() const { return cur_ >= end_; }

  bool PeekIsNull() {
    SkipWhitespace();
    return cur_ < end_ && *cur_ == 'n';
  }

  bool Consume(char expected) {
    SkipWhitespace();
    if (cur_ < end_ && *cur_ == expected) {
      ++cur_;
      return true;
    }
    return false;
  }

  bool ParseString(std::string* out) {
    SkipWhitespace();
    if (cur_ >= end_ || *cur_ != '"') {
      return false;
    }
    ++cur_;
    std::string result;
    while (cur_ < end_) {
      const unsigned char ch = static_cast<unsigned char>(*cur_);
      ++cur_;
      if (ch == '"') {
        *out = std::move(result);
        return true;
      }
      if (ch < 0x20u) {
        return false;
      }
      if (ch != '\\') {
        result.push_back(static_cast<char>(ch));
        continue;
      }
      if (cur_ >= end_) {
        return false;
      }
      const char esc = *cur_;
      ++cur_;
      switch (esc) {
        case '"':
          result.push_back('"');
          break;
        case '\\':
          result.push_back('\\');
          break;
        case '/':
          result.push_back('/');
          break;
        case 'b':
          result.push_back('\b');
          break;
        case 'f':
          result.push_back('\f');
          break;
        case 'n':
          result.push_back('\n');
          break;
        case 'r':
          result.push_back('\r');
          break;
        case 't':
          result.push_back('\t');
          break;
        case 'u': {
          uint32_t code = 0;
          if (!ParseHex4(&code)) {
            return false;
          }
          if (code >= 0xD800u && code <= 0xDBFFu) {
            if (static_cast<size_t>(end_ - cur_) >= 6 && cur_[0] == '\\' &&
                cur_[1] == 'u') {
              const char* saved = cur_;
              cur_ += 2;
              uint32_t low = 0;
              if (ParseHex4(&low) && low >= 0xDC00u && low <= 0xDFFFu) {
                code = 0x10000u + (((code - 0xD800u) << 10) | (low - 0xDC00u));
              } else {
                cur_ = saved;
                code = 0xFFFDu;
              }
            } else {
              code = 0xFFFDu;
            }
          } else if (code >= 0xDC00u && code <= 0xDFFFu) {
            code = 0xFFFDu;
          }
          AppendUtf8(code, &result);
          break;
        }
        default:
          return false;
      }
    }
    return false;
  }

  bool ParseBool(bool* out) {
    SkipWhitespace();
    const size_t remaining = static_cast<size_t>(end_ - cur_);
    if (remaining >= 4 && std::memcmp(cur_, "true", 4) == 0 &&
        (remaining == 4 || IsTokenTerminator(cur_[4]))) {
      cur_ += 4;
      *out = true;
      return true;
    }
    if (remaining >= 5 && std::memcmp(cur_, "false", 5) == 0 &&
        (remaining == 5 || IsTokenTerminator(cur_[5]))) {
      cur_ += 5;
      *out = false;
      return true;
    }
    return false;
  }

  bool ParseNull() {
    SkipWhitespace();
    const size_t remaining = static_cast<size_t>(end_ - cur_);
    if (remaining >= 4 && std::memcmp(cur_, "null", 4) == 0 &&
        (remaining == 4 || IsTokenTerminator(cur_[4]))) {
      cur_ += 4;
      return true;
    }
    return false;
  }

  bool SkipValue(int depth = 0) {
    if (depth > 64) {
      return false;
    }
    SkipWhitespace();
    if (cur_ >= end_) {
      return false;
    }
    const char ch = *cur_;
    if (ch == '"') {
      std::string ignored;
      return ParseString(&ignored);
    }
    if (ch == '{') {
      ++cur_;
      if (Consume('}')) {
        return true;
      }
      for (;;) {
        std::string key;
        if (!ParseString(&key) || !Consume(':') || !SkipValue(depth + 1)) {
          return false;
        }
        if (Consume('}')) {
          return true;
        }
        if (!Consume(',')) {
          return false;
        }
      }
    }
    if (ch == '[') {
      ++cur_;
      if (Consume(']')) {
        return true;
      }
      for (;;) {
        if (!SkipValue(depth + 1)) {
          return false;
        }
        if (Consume(']')) {
          return true;
        }
        if (!Consume(',')) {
          return false;
        }
      }
    }
    if (ch == 't' || ch == 'f') {
      bool ignored = false;
      return ParseBool(&ignored);
    }
    if (ch == 'n') {
      return ParseNull();
    }
    return SkipNumber();
  }

 private:
  static bool IsTokenTerminator(char ch) {
    return ch == ',' || ch == '}' || ch == ']' || ch == ' ' || ch == '\t' ||
           ch == '\r' || ch == '\n';
  }

  bool ParseHex4(uint32_t* out) {
    if (static_cast<size_t>(end_ - cur_) < 4) {
      return false;
    }
    uint32_t value = 0;
    for (int i = 0; i < 4; ++i) {
      const char ch = cur_[i];
      uint32_t digit = 0;
      if (ch >= '0' && ch <= '9') {
        digit = static_cast<uint32_t>(ch - '0');
      } else if (ch >= 'a' && ch <= 'f') {
        digit = static_cast<uint32_t>(ch - 'a' + 10);
      } else if (ch >= 'A' && ch <= 'F') {
        digit = static_cast<uint32_t>(ch - 'A' + 10);
      } else {
        return false;
      }
      value = (value << 4) | digit;
    }
    cur_ += 4;
    *out = value;
    return true;
  }

  static void AppendUtf8(uint32_t code, std::string* out) {
    if (code <= 0x7Fu) {
      out->push_back(static_cast<char>(code));
    } else if (code <= 0x7FFu) {
      out->push_back(static_cast<char>(0xC0u | (code >> 6)));
      out->push_back(static_cast<char>(0x80u | (code & 0x3Fu)));
    } else if (code <= 0xFFFFu) {
      out->push_back(static_cast<char>(0xE0u | (code >> 12)));
      out->push_back(static_cast<char>(0x80u | ((code >> 6) & 0x3Fu)));
      out->push_back(static_cast<char>(0x80u | (code & 0x3Fu)));
    } else if (code <= 0x10FFFFu) {
      out->push_back(static_cast<char>(0xF0u | (code >> 18)));
      out->push_back(static_cast<char>(0x80u | ((code >> 12) & 0x3Fu)));
      out->push_back(static_cast<char>(0x80u | ((code >> 6) & 0x3Fu)));
      out->push_back(static_cast<char>(0x80u | (code & 0x3Fu)));
    }
  }

  bool SkipNumber() {
    if (cur_ < end_ && *cur_ == '-') {
      ++cur_;
    }
    if (cur_ >= end_) {
      return false;
    }
    if (*cur_ == '0') {
      ++cur_;
    } else if (*cur_ >= '1' && *cur_ <= '9') {
      while (cur_ < end_ && *cur_ >= '0' && *cur_ <= '9') {
        ++cur_;
      }
    } else {
      return false;
    }
    if (cur_ < end_ && *cur_ == '.') {
      ++cur_;
      if (cur_ >= end_ || *cur_ < '0' || *cur_ > '9') {
        return false;
      }
      while (cur_ < end_ && *cur_ >= '0' && *cur_ <= '9') {
        ++cur_;
      }
    }
    if (cur_ < end_ && (*cur_ == 'e' || *cur_ == 'E')) {
      ++cur_;
      if (cur_ < end_ && (*cur_ == '+' || *cur_ == '-')) {
        ++cur_;
      }
      if (cur_ >= end_ || *cur_ < '0' || *cur_ > '9') {
        return false;
      }
      while (cur_ < end_ && *cur_ >= '0' && *cur_ <= '9') {
        ++cur_;
      }
    }
    return true;
  }

  const char* cur_;
  const char* end_;
};

bool ParseTrayMenuItem(JsonCursor* cursor, TrayMenuItem* item) {
  if (!cursor->Consume('{')) {
    return false;
  }
  if (cursor->Consume('}')) {
    return true;
  }
  for (;;) {
    std::string key;
    if (!cursor->ParseString(&key) || !cursor->Consume(':')) {
      return false;
    }
    if (key == "id") {
      if (cursor->PeekIsNull()) {
        if (!cursor->ParseNull()) {
          return false;
        }
        item->id.clear();
      } else if (!cursor->ParseString(&item->id)) {
        return false;
      }
    } else if (key == "label") {
      if (cursor->PeekIsNull()) {
        if (!cursor->ParseNull()) {
          return false;
        }
        item->label.clear();
      } else if (!cursor->ParseString(&item->label)) {
        return false;
      }
    } else if (key == "enabled") {
      if (!cursor->ParseBool(&item->enabled)) {
        return false;
      }
    } else if (key == "separator") {
      if (!cursor->ParseBool(&item->separator)) {
        return false;
      }
    } else {
      if (!cursor->SkipValue()) {
        return false;
      }
    }
    if (cursor->Consume('}')) {
      return true;
    }
    if (!cursor->Consume(',')) {
      return false;
    }
  }
}

}  // namespace

bool HeadlessBridge::EnsureBound() {
  if (bound_) {
    return true;
  }
  // 固定 DLL 引用，防止 Dart isolate 卸载后系统回收 flspeak_ffi.dll。
  if (!::GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_PIN, L"flspeak_ffi.dll",
                            &module_) ||
      module_ == nullptr) {
    module_ = nullptr;
    return false;
  }

  const auto set_tray_cb = reinterpret_cast<SetTrayCallbackFn>(
      ::GetProcAddress(module_, "flspeak_headless_set_tray_callback"));
  const auto set_active = reinterpret_cast<SetActiveFn>(
      ::GetProcAddress(module_, "flspeak_headless_set_active"));
  const auto get_snapshot = reinterpret_cast<GetTraySnapshotJsonFn>(
      ::GetProcAddress(module_, "flspeak_headless_get_tray_snapshot_json"));
  const auto free_str = reinterpret_cast<FreeStringFn>(
      ::GetProcAddress(module_, "flspeak_headless_free_string"));
  const auto dispatch_hotkey = reinterpret_cast<DispatchHotkeyFn>(
      ::GetProcAddress(module_, "flspeak_headless_dispatch_hotkey"));
  const auto dispatch_tray = reinterpret_cast<DispatchTrayActionFn>(
      ::GetProcAddress(module_, "flspeak_headless_dispatch_tray_action"));
  const auto shutdown_fn = reinterpret_cast<ShutdownFn>(
      ::GetProcAddress(module_, "flspeak_headless_shutdown"));

  if (set_tray_cb == nullptr || set_active == nullptr ||
      get_snapshot == nullptr || free_str == nullptr ||
      dispatch_hotkey == nullptr || dispatch_tray == nullptr ||
      shutdown_fn == nullptr) {
    module_ = nullptr;
    return false;
  }

  set_tray_callback_ = set_tray_cb;
  set_active_ = set_active;
  get_tray_snapshot_json_ = get_snapshot;
  free_string_ = free_str;
  dispatch_hotkey_ = dispatch_hotkey;
  dispatch_tray_action_ = dispatch_tray;
  shutdown_ = shutdown_fn;
  bound_ = true;
  return true;
}

void HeadlessBridge::SetTrayCallback(TrayChangedCallback cb, void* user_data) {
  if (cb == nullptr && !bound_) {
    return;
  }
  if (!EnsureBound()) {
    return;
  }
  set_tray_callback_(cb, user_data);
}

void HeadlessBridge::SetActive(bool active) {
  if (!active && !bound_) {
    return;
  }
  if (!EnsureBound()) {
    return;
  }
  set_active_(active);
}

bool HeadlessBridge::FetchTraySnapshot(HeadlessTraySnapshot* out) {
  if (out == nullptr || !EnsureBound()) {
    return false;
  }
  const std::string locale = PreferredSystemLocale();
  char* json = get_tray_snapshot_json_(locale.c_str());
  if (json == nullptr) {
    return false;
  }
  const bool parsed = ParseTraySnapshotJson(json, out);
  free_string_(json);
  return parsed;
}

bool HeadlessBridge::DispatchHotkey(const std::string& action_id,
                                    bool pressed) {
  if (action_id.empty() || !EnsureBound()) {
    return false;
  }
  return dispatch_hotkey_(action_id.c_str(), pressed);
}

bool HeadlessBridge::DispatchTrayAction(const std::string& action_id) {
  if (action_id.empty() || !EnsureBound()) {
    return false;
  }
  return dispatch_tray_action_(action_id.c_str());
}

bool HeadlessBridge::Shutdown() {
  if (!EnsureBound()) {
    return false;
  }
  return shutdown_();
}

void HeadlessBridge::ReclaimMemory() {
  _heapmin();
  ::SetProcessWorkingSetSizeEx(::GetCurrentProcess(), static_cast<SIZE_T>(-1),
                               static_cast<SIZE_T>(-1), 0);
}

std::string HeadlessBridge::PreferredSystemLocale() {
  wchar_t locale_name[LOCALE_NAME_MAX_LENGTH] = {};
  const int length =
      ::GetUserDefaultLocaleName(locale_name, LOCALE_NAME_MAX_LENGTH);
  if (length <= 0) {
    return "en";
  }
  std::string utf8 = Utf8FromUtf16(locale_name);
  if (utf8.empty()) {
    return "en";
  }
  return utf8;
}

bool HeadlessBridge::ParseTraySnapshotJson(const char* json_utf8,
                                           HeadlessTraySnapshot* out) {
  if (json_utf8 == nullptr || out == nullptr) {
    return false;
  }
  JsonCursor cursor(json_utf8, std::strlen(json_utf8));
  if (!cursor.Consume('{')) {
    return false;
  }
  HeadlessTraySnapshot parsed;
  if (!cursor.Consume('}')) {
    for (;;) {
      std::string key;
      if (!cursor.ParseString(&key) || !cursor.Consume(':')) {
        return false;
      }
      if (key == "tooltip") {
        if (cursor.PeekIsNull()) {
          if (!cursor.ParseNull()) {
            return false;
          }
          parsed.tooltip.clear();
        } else if (!cursor.ParseString(&parsed.tooltip)) {
          return false;
        }
      } else if (key == "iconState") {
        if (cursor.PeekIsNull()) {
          if (!cursor.ParseNull()) {
            return false;
          }
          parsed.icon_state = "disconnected";
        } else if (!cursor.ParseString(&parsed.icon_state)) {
          return false;
        }
      } else if (key == "items") {
        if (cursor.PeekIsNull()) {
          if (!cursor.ParseNull()) {
            return false;
          }
          parsed.items.clear();
        } else {
          if (!cursor.Consume('[')) {
            return false;
          }
          if (!cursor.Consume(']')) {
            for (;;) {
              TrayMenuItem item;
              if (!ParseTrayMenuItem(&cursor, &item)) {
                return false;
              }
              parsed.items.push_back(std::move(item));
              if (cursor.Consume(']')) {
                break;
              }
              if (!cursor.Consume(',')) {
                return false;
              }
            }
          }
        }
      } else {
        if (!cursor.SkipValue()) {
          return false;
        }
      }
      if (cursor.Consume('}')) {
        break;
      }
      if (!cursor.Consume(',')) {
        return false;
      }
    }
  }
  cursor.SkipWhitespace();
  if (!cursor.AtEnd()) {
    return false;
  }
  *out = std::move(parsed);
  return true;
}

}  // namespace flspeak

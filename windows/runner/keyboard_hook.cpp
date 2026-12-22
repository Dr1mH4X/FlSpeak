#include "keyboard_hook.h"

#include <windows.h>

#include <unordered_map>
#include <utility>

namespace flspeak {
namespace {

// 低级钩子回调是 C 函数指针，钩子句柄与绑定表放进程级状态里；
// 本应用只会存在一个 KeyboardHook 实例。
HHOOK g_keyboard_hook = nullptr;
HHOOK g_mouse_hook = nullptr;
std::vector<HookBinding> g_bindings;
std::unordered_map<uint32_t, std::string> g_pressed_by_vk;
KeyboardHook::KeyEventCallback g_callback;

constexpr uint32_t kModifierCtrl = 1 << 0;
constexpr uint32_t kModifierShift = 1 << 1;
constexpr uint32_t kModifierAlt = 1 << 2;
constexpr uint32_t kModifierMeta = 1 << 3;
constexpr uint32_t kNumpadEnterCode = 0x10000 | VK_RETURN;

uint32_t EffectiveBindingCode(const KBDLLHOOKSTRUCT* info) {
  if (info->vkCode == VK_RETURN && (info->flags & LLKHF_EXTENDED) != 0) {
    return kNumpadEnterCode;
  }
  return info->vkCode;
}

bool IsMouseSideButtonVk(uint32_t vk) {
  return vk == VK_XBUTTON1 || vk == VK_XBUTTON2;
}

bool IsNavigationClusterVk(uint32_t vk) {
  switch (vk) {
    case VK_PRIOR:
    case VK_NEXT:
    case VK_END:
    case VK_HOME:
    case VK_INSERT:
    case VK_DELETE:
      return true;
    default:
      return false;
  }
}

bool IsModifierVk(uint32_t vk) {
  switch (vk) {
    case VK_CONTROL:
    case VK_LCONTROL:
    case VK_RCONTROL:
    case VK_SHIFT:
    case VK_LSHIFT:
    case VK_RSHIFT:
    case VK_MENU:
    case VK_LMENU:
    case VK_RMENU:
    case VK_LWIN:
    case VK_RWIN:
      return true;
    default:
      return false;
  }
}

bool IsKeyPhysicallyDown(int vk) {
  return (GetAsyncKeyState(vk) & 0x8000) != 0;
}

// 直接从系统实时读取左右修饰键按下状态，避免松开单侧修饰键误清掩码或跨
// UAC/锁屏边界丢失松开事件导致的修饰键失步。
uint32_t QueryCurrentModifiers() {
  uint32_t mask = 0;
  if (IsKeyPhysicallyDown(VK_LCONTROL) || IsKeyPhysicallyDown(VK_RCONTROL) ||
      IsKeyPhysicallyDown(VK_CONTROL)) {
    mask |= kModifierCtrl;
  }
  if (IsKeyPhysicallyDown(VK_LSHIFT) || IsKeyPhysicallyDown(VK_RSHIFT) ||
      IsKeyPhysicallyDown(VK_SHIFT)) {
    mask |= kModifierShift;
  }
  if (IsKeyPhysicallyDown(VK_LMENU) || IsKeyPhysicallyDown(VK_RMENU) ||
      IsKeyPhysicallyDown(VK_MENU)) {
    mask |= kModifierAlt;
  }
  if (IsKeyPhysicallyDown(VK_LWIN) || IsKeyPhysicallyDown(VK_RWIN)) {
    mask |= kModifierMeta;
  }
  return mask;
}

bool IsMatchingTargetKey(const KBDLLHOOKSTRUCT* info, uint32_t target_code) {
  if (info == nullptr || EffectiveBindingCode(info) != target_code) {
    return false;
  }
  if (target_code == kNumpadEnterCode) {
    return true;
  }
  const uint32_t target_vk = info->vkCode;
  const bool extended = (info->flags & LLKHF_EXTENDED) != 0;
  if (IsNavigationClusterVk(target_vk)) {
    // 主键区 Insert/Delete/Home/End/PageUp/PageDown 带有 LLKHF_EXTENDED；
    // NumLock 关闭时小键盘对应按键产生相同 vkCode 但不带该标志，按扫描码排除小键盘键。
    if (!extended) {
      const uint32_t sc = info->scanCode & 0xFF;
      switch (sc) {
        case 0x47:
        case 0x49:
        case 0x4F:
        case 0x51:
        case 0x52:
        case 0x53:
          return false;
        default:
          break;
      }
    }
    return true;
  }
  if (target_vk == VK_RETURN) {
    return !extended;
  }
  return true;
}

const HookBinding* FindBinding(uint32_t vk, uint32_t modifiers) {
  for (const auto& binding : g_bindings) {
    if (binding.virtual_key == vk && binding.modifiers == modifiers) {
      return &binding;
    }
  }
  return nullptr;
}

void ReleaseAllPressed() {
  for (const auto& entry : g_pressed_by_vk) {
    if (g_callback) {
      g_callback(entry.second, false);
    }
  }
  g_pressed_by_vk.clear();
}

LRESULT CALLBACK LowLevelKeyboardProc(int code, WPARAM wparam, LPARAM lparam) {
  if (code == HC_ACTION && g_callback) {
    const auto* info = reinterpret_cast<const KBDLLHOOKSTRUCT*>(lparam);
    if (info != nullptr) {
      const uint32_t vk = info->vkCode;
      const uint32_t code_key = EffectiveBindingCode(info);
      switch (wparam) {
        case WM_KEYDOWN:
        case WM_SYSKEYDOWN:
          if (!IsModifierVk(vk) && !IsMouseSideButtonVk(vk)) {
            const uint32_t modifiers = QueryCurrentModifiers();
            const auto* binding = FindBinding(code_key, modifiers);
            if (binding != nullptr && IsMatchingTargetKey(info, code_key) &&
                g_pressed_by_vk.find(code_key) == g_pressed_by_vk.end()) {
              g_pressed_by_vk[code_key] = binding->id;
              g_callback(binding->id, true);
            }
          }
          break;
        case WM_KEYUP:
        case WM_SYSKEYUP: {
          if (!IsMouseSideButtonVk(vk)) {
            const auto pressed = g_pressed_by_vk.find(code_key);
            if (pressed != g_pressed_by_vk.end()) {
              const std::string id = pressed->second;
              g_pressed_by_vk.erase(pressed);
              g_callback(id, false);
            }
          }
          break;
        }
        default:
          break;
      }
    }
  }
  return CallNextHookEx(g_keyboard_hook, code, wparam, lparam);
}

LRESULT CALLBACK LowLevelMouseProc(int code, WPARAM wparam, LPARAM lparam) {
  // 首行快速放行：绝不处理 WM_MOUSEMOVE 等高频鼠标事件，仅观察侧键按下与松开。
  if (code < 0 || (wparam != WM_XBUTTONDOWN && wparam != WM_XBUTTONUP)) {
    return CallNextHookEx(g_mouse_hook, code, wparam, lparam);
  }
  if (code == HC_ACTION && g_callback) {
    const auto* info = reinterpret_cast<const MSLLHOOKSTRUCT*>(lparam);
    if (info != nullptr) {
      const WORD button = HIWORD(info->mouseData);
      uint32_t vk = 0;
      if (button == XBUTTON1) {
        vk = VK_XBUTTON1;
      } else if (button == XBUTTON2) {
        vk = VK_XBUTTON2;
      }
      if (vk != 0) {
        if (wparam == WM_XBUTTONDOWN) {
          if (g_pressed_by_vk.find(vk) == g_pressed_by_vk.end()) {
            const uint32_t modifiers = QueryCurrentModifiers();
            const auto* binding = FindBinding(vk, modifiers);
            if (binding != nullptr) {
              g_pressed_by_vk[vk] = binding->id;
              g_callback(binding->id, true);
            }
          }
        } else if (wparam == WM_XBUTTONUP) {
          const auto pressed = g_pressed_by_vk.find(vk);
          if (pressed != g_pressed_by_vk.end()) {
            const std::string id = pressed->second;
            g_pressed_by_vk.erase(pressed);
            g_callback(id, false);
          }
        }
      }
    }
  }
  return CallNextHookEx(g_mouse_hook, code, wparam, lparam);
}

}  // namespace

KeyboardHook::~KeyboardHook() { Stop(); }

HookStartResult KeyboardHook::Start(std::vector<HookBinding> bindings,
                                    KeyEventCallback callback) {
  Stop();
  if (bindings.empty()) {
    return {true, 0};
  }
  bool need_keyboard = false;
  bool need_mouse = false;
  for (const auto& binding : bindings) {
    if (IsMouseSideButtonVk(binding.virtual_key)) {
      need_mouse = true;
    } else {
      need_keyboard = true;
    }
  }
  g_bindings = std::move(bindings);
  g_callback = std::move(callback);
  const HMODULE module = GetModuleHandle(nullptr);
  if (need_keyboard) {
    g_keyboard_hook =
        SetWindowsHookEx(WH_KEYBOARD_LL, LowLevelKeyboardProc, module, 0);
    if (g_keyboard_hook == nullptr) {
      const uint32_t error_code = static_cast<uint32_t>(GetLastError());
      Stop();
      return {false, error_code};
    }
  }
  if (need_mouse) {
    g_mouse_hook = SetWindowsHookEx(WH_MOUSE_LL, LowLevelMouseProc, module, 0);
    if (g_mouse_hook == nullptr) {
      const uint32_t error_code = static_cast<uint32_t>(GetLastError());
      Stop();
      return {false, error_code};
    }
  }
  return {true, 0};
}

void KeyboardHook::Stop() {
  if (g_keyboard_hook != nullptr) {
    UnhookWindowsHookEx(g_keyboard_hook);
    g_keyboard_hook = nullptr;
  }
  if (g_mouse_hook != nullptr) {
    UnhookWindowsHookEx(g_mouse_hook);
    g_mouse_hook = nullptr;
  }
  ReleaseAllPressed();
  g_callback = nullptr;
  g_bindings.clear();
}

bool KeyboardHook::HasPressedKeys() const {
  return !g_pressed_by_vk.empty();
}

}  // namespace flspeak

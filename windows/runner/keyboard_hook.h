#ifndef RUNNER_KEYBOARD_HOOK_H_
#define RUNNER_KEYBOARD_HOOK_H_

#include <cstdint>
#include <functional>
#include <string>
#include <vector>

namespace flspeak {

struct HookStartResult {
  bool ok = false;
  uint32_t error_code = 0;
};

struct HookBinding {
  std::string id;
  uint32_t virtual_key = 0;
  uint32_t modifiers = 0;
};

// 全局多动作键鼠钩子。
//
// 按绑定内容按需安装低级钩子：存在键盘绑定时安装 WH_KEYBOARD_LL，存在鼠标侧键
// （VK_XBUTTON1 / VK_XBUTTON2）绑定时安装 WH_MOUSE_LL；未绑侧键时不安装鼠标钩子。
// 两种钩子均只观察不吞事件：快捷键在其他程序里照常工作。钩子必须安装在运行消息
// 循环的线程上（Flutter 平台线程），回调也在该线程触发，所以回调里可以直接调用
// Flutter 通道。回调携带动作标识与按下/松开。
class KeyboardHook {
 public:
  using KeyEventCallback = std::function<void(const std::string& id, bool down)>;

  KeyboardHook() = default;
  ~KeyboardHook();

  KeyboardHook(const KeyboardHook&) = delete;
  KeyboardHook& operator=(const KeyboardHook&) = delete;

  // 原子替换监听列表；空列表只卸载钩子。返回安装结果与系统错误码。
  HookStartResult Start(std::vector<HookBinding> bindings,
                        KeyEventCallback callback);

  // 卸载钩子。没安装时是空操作。
  void Stop();

  // 当前是否存在仍处于按下状态的按住说话或全局热键。
  bool HasPressedKeys() const;
};

}  // namespace flspeak

#endif  // RUNNER_KEYBOARD_HOOK_H_

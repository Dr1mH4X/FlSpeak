import Darwin
import Foundation

/// 托盘无界面运行期桥接：在运行时动态绑定已加载的 `libflspeak_ffi.dylib`，
/// 不在 Xcode 链接阶段引入 `flspeak_ffi` 依赖，并在引擎卸载后承接全局快捷键、
/// 托盘状态快照刷新、托盘动作转发与内存回收。
final class HeadlessBridge {
  typealias TrayCallback = @convention(c) (UnsafeMutableRawPointer?) -> Void

  private typealias SetTrayCallbackFn = @convention(c) (TrayCallback?, UnsafeMutableRawPointer?) -> Void
  private typealias SetActiveFn = @convention(c) (Bool) -> Void
  private typealias GetTraySnapshotJsonFn =
    @convention(c) (UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar>?
  private typealias FreeStringFn = @convention(c) (UnsafeMutablePointer<CChar>?) -> Void
  private typealias DispatchHotkeyFn = @convention(c) (UnsafePointer<CChar>?, Bool) -> Bool
  private typealias DispatchTrayActionFn = @convention(c) (UnsafePointer<CChar>?) -> Bool
  private typealias ShutdownFn = @convention(c) () -> Bool

  private struct BoundSymbols {
    let setTrayCallback: SetTrayCallbackFn
    let setActive: SetActiveFn
    let getTraySnapshotJson: GetTraySnapshotJsonFn
    let freeString: FreeStringFn
    let dispatchHotkey: DispatchHotkeyFn
    let dispatchTrayAction: DispatchTrayActionFn
    let shutdown: ShutdownFn
  }

  private var libraryHandle: UnsafeMutableRawPointer?
  private var symbols: BoundSymbols?

  /// 动态查找并固定已加载的 `libflspeak_ffi.dylib`，解析全部 7 个无界面 C-ABI 符号。
  @discardableResult
  func ensureBound() -> Bool {
    if symbols != nil {
      return true
    }
    guard let handle = Self.resolveAndPinLibraryHandle(),
      let resolved = Self.resolveSymbols(in: handle)
    else {
      return false
    }
    libraryHandle = handle
    symbols = resolved
    return true
  }

  /// 注册或清除 Rust 侧托盘刷新回调。清除时不会主动触发未绑定的动态库查找。
  func setTrayCallback(_ callback: TrayCallback?, userData: UnsafeMutableRawPointer?) {
    if callback != nil && !ensureBound() {
      return
    }
    symbols?.setTrayCallback(callback, userData)
  }

  /// 通知 Rust 侧无界面运行期启用状态。停用时仅在已绑定状态下转发。
  func setActive(_ active: Bool) {
    if active && !ensureBound() {
      return
    }
    symbols?.setActive(active)
  }

  /// 读取 Rust 侧生成的托盘菜单与图标快照 JSON；返回指针始终经 `flspeak_headless_free_string` 释放。
  func fetchTraySnapshotPayload() -> [String: Any]? {
    guard ensureBound(), let symbols = symbols else {
      return nil
    }
    let systemLocale = Locale.preferredLanguages.first ?? "en"
    let rawJsonPtr: UnsafeMutablePointer<CChar>? = systemLocale.withCString { cLocale in
      symbols.getTraySnapshotJson(cLocale)
    }
    guard let jsonPtr = rawJsonPtr else {
      return nil
    }
    defer {
      symbols.freeString(jsonPtr)
    }

    let jsonString = String(cString: jsonPtr)
    guard let data = jsonString.data(using: .utf8),
      let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else {
      return nil
    }
    return payload
  }

  /// 在无界面运行期将全局快捷键（如按住说话、开关麦克风）按下/松开状态直接转发给 Rust 会话。
  @discardableResult
  func dispatchHotkey(_ actionId: String, pressed: Bool) -> Bool {
    guard ensureBound(), let symbols = symbols else {
      return false
    }
    return actionId.withCString { cActionId in
      symbols.dispatchHotkey(cActionId, pressed)
    }
  }

  /// 在无界面运行期将托盘菜单动作（如开关麦克风、开关扬声器、离开、断开）直接转发给 Rust 会话。
  @discardableResult
  func dispatchTrayAction(_ actionId: String) -> Bool {
    guard ensureBound(), let symbols = symbols else {
      return false
    }
    return actionId.withCString { cActionId in
      symbols.dispatchTrayAction(cActionId)
    }
  }

  /// 显式关闭 Rust 常驻会话并排空后端日志管道。
  @discardableResult
  func shutdown() -> Bool {
    guard ensureBound(), let symbols = symbols else {
      return false
    }
    return symbols.shutdown()
  }

  /// 向 macOS malloc 分配器发出内存压力回收信号，归还引擎销毁后的空闲内存页。
  func reclaimMemory() {
    _ = malloc_zone_pressure_relief(nil, 0)
  }

  private static func resolveAndPinLibraryHandle() -> UnsafeMutableRawPointer? {
    // 优先通过 RTLD_DEFAULT 探测，再用 dladdr + RTLD_NODELETE 固定动态库防止卸载。
    let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
    if let probe = dlsym(rtldDefault, "flspeak_headless_set_active") {
      var info = Dl_info()
      if dladdr(probe, &info) != 0,
        let dliFname = info.dli_fname,
        let handle = dlopen(dliFname, RTLD_NOW | RTLD_NODELETE)
      {
        return handle
      }
    }

    // Dart DynamicLibrary 默认以 RTLD_LOCAL 加载，RTLD_DEFAULT 看不到时改为扫描 dyld 镜像表。
    let imageCount = _dyld_image_count()
    for index in 0..<imageCount {
      guard let cName = _dyld_get_image_name(index) else {
        continue
      }
      let path = String(cString: cName)
      guard path.contains("flspeak_ffi"),
        let handle = dlopen(cName, RTLD_NOW | RTLD_NODELETE)
      else {
        continue
      }
      if dlsym(handle, "flspeak_headless_set_active") != nil {
        return handle
      }
    }
    return nil
  }

  private static func resolveSymbols(in handle: UnsafeMutableRawPointer) -> BoundSymbols? {
    guard
      let setTrayCallback = resolveSymbol(
        in: handle, name: "flspeak_headless_set_tray_callback", as: SetTrayCallbackFn.self),
      let setActive = resolveSymbol(
        in: handle, name: "flspeak_headless_set_active", as: SetActiveFn.self),
      let getTraySnapshotJson = resolveSymbol(
        in: handle, name: "flspeak_headless_get_tray_snapshot_json", as: GetTraySnapshotJsonFn.self),
      let freeString = resolveSymbol(
        in: handle, name: "flspeak_headless_free_string", as: FreeStringFn.self),
      let dispatchHotkey = resolveSymbol(
        in: handle, name: "flspeak_headless_dispatch_hotkey", as: DispatchHotkeyFn.self),
      let dispatchTrayAction = resolveSymbol(
        in: handle, name: "flspeak_headless_dispatch_tray_action", as: DispatchTrayActionFn.self),
      let shutdown = resolveSymbol(
        in: handle, name: "flspeak_headless_shutdown", as: ShutdownFn.self)
    else {
      return nil
    }
    return BoundSymbols(
      setTrayCallback: setTrayCallback,
      setActive: setActive,
      getTraySnapshotJson: getTraySnapshotJson,
      freeString: freeString,
      dispatchHotkey: dispatchHotkey,
      dispatchTrayAction: dispatchTrayAction,
      shutdown: shutdown)
  }

  private static func resolveSymbol<T>(
    in handle: UnsafeMutableRawPointer,
    name: String,
    as type: T.Type
  ) -> T? {
    guard let symbol = dlsym(handle, name) else {
      return nil
    }
    return unsafeBitCast(symbol, to: type)
  }
}

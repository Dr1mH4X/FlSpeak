// Adapted from FlClash plugins/window (7fd417f, MIT): macos/window/Sources/window/WindowStyle.swift & WindowController.swift. See assets/THIRD_PARTY_NOTICES.txt.

import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow, NSWindowDelegate, NSDraggingDestination {
  /// 多动作全局快捷键：通过 Listen-Only CGEventTap 按需观察物理键盘与鼠标侧键
  /// （Mouse 4 / Mouse 5），只观察不吞输入，依赖系统「输入监控」（Input Monitoring）
  /// 运行时权限。每个动作以标识 + 原生键码 + 修饰键掩码登记，回调原样带回标识。
  private static let mouseCodeNamespace = 0x10000
  private static let mouseButton4Code = mouseCodeNamespace | 3
  private static let mouseButton5Code = mouseCodeNamespace | 4

  private struct HotkeyBindingEntry {
    let id: String
    let code: Int
    let modifiers: Int
  }

  private var eventTap: CFMachPort?
  private var eventTapRunLoopSource: CFRunLoopSource?
  private var eventMask: CGEventMask = 0
  private var hotkeyBindings: [String: HotkeyBindingEntry] = [:]
  private var pressedByKeyCode: [Int: String] = [:]
  private var hotkeyChannel: FlutterMethodChannel?

  /// Flutter 主题的 surface 色。窗口底色与标题栏跟随主题，
  /// 圆角边缘不再露出系统默认的 windowBackgroundColor。
  private enum TrayIconState: String {
    case disconnected
    case online
    case muted
    case deafened
    case away
  }

  private final class WeakTrayCallbackBox {
    weak var window: MainFlutterWindow?

    init(_ window: MainFlutterWindow) {
      self.window = window
    }
  }

  private static let trayCallbackLock = NSLock()
  private static var nextTrayCallbackToken: UInt = 1
  private static var trayCallbackTargets: [UInt: WeakTrayCallbackBox] = [:]

  private var windowChannel: FlutterMethodChannel?
  private var trayChannel: FlutterMethodChannel?
  private var fileDropChannel: FlutterMethodChannel?
  private var activeDropSecurityScopedUrls: [String: URL] = [:]
  private var isFileDragActive = false
  private var screenShareAudioPlugin: ScreenShareAudioPlugin?
  private var statusItem: NSStatusItem?
  private var statusMenu: NSMenu?
  private var currentTrayIconState: TrayIconState = .disconnected
  private var trayIconCache: [TrayIconState: NSImage] = [:]
  private var closeToTrayEnabled = true
  private(set) var isHiddenToTray = false
  private var pendingHideAfterExitFullScreen = false
  private var isExplicitlyTerminating = false
  private(set) var explicitQuitFromDart = false
  private var hasShownOnce = false
  private var lastReportedMinimized = false
  private var lastReportedVisible = true
  private(set) var isEngineUnloaded = false
  private var isEngineUnloading = false
  private var activeTrayCallbackToken: UInt?
  private let headlessBridge = HeadlessBridge()

  var shouldKeepRunningInTray: Bool {
    closeToTrayEnabled && isTrayAvailable && !isExplicitlyTerminating
  }

  private var isTrayAvailable: Bool {
    statusItem?.button != nil
  }

  override func awakeFromNib() {
    self.delegate = self
    attachFlutterEngine(preserveFrame: true)
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(fullScreenStateChanged(_:)),
      name: NSWindow.didEnterFullScreenNotification,
      object: self)
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(fullScreenStateChanged(_:)),
      name: NSWindow.didExitFullScreenNotification,
      object: self)
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(windowVisibilityChanged(_:)),
      name: NSWindow.didMiniaturizeNotification,
      object: self)
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(windowVisibilityChanged(_:)),
      name: NSWindow.didDeminiaturizeNotification,
      object: self)
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(windowVisibilityChanged(_:)),
      name: NSWindow.didChangeOcclusionStateNotification,
      object: self)
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(windowVisibilityChanged(_:)),
      name: NSApplication.didHideNotification,
      object: NSApp)
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(windowVisibilityChanged(_:)),
      name: NSApplication.didUnhideNotification,
      object: NSApp)

    super.awakeFromNib()
  }

  deinit {
    releaseAllDroppedSecurityScopedUrls()
    unregisterHeadlessTrayCallback()
    teardownScreenShareAudio()
    teardownTray()
    unregisterHotkey()
    NotificationCenter.default.removeObserver(self)
  }

  private func registerHeadlessTrayCallback() {
    unregisterHeadlessTrayCallback()
    Self.trayCallbackLock.lock()
    let token = Self.nextTrayCallbackToken
    Self.nextTrayCallbackToken = token &+ 1
    if Self.nextTrayCallbackToken == 0 {
      Self.nextTrayCallbackToken = 1
    }
    Self.trayCallbackTargets[token] = WeakTrayCallbackBox(self)
    Self.trayCallbackLock.unlock()
    activeTrayCallbackToken = token

    let userData = UnsafeMutableRawPointer(bitPattern: token)
    headlessBridge.setTrayCallback({ rawUserData in
      guard let rawUserData else {
        return
      }
      let token = UInt(bitPattern: rawUserData)
      MainFlutterWindow.trayCallbackLock.lock()
      let target = MainFlutterWindow.trayCallbackTargets[token]?.window
      MainFlutterWindow.trayCallbackLock.unlock()
      guard let window = target else {
        return
      }
      DispatchQueue.main.async { [weak window] in
        guard let window, window.activeTrayCallbackToken == token else {
          return
        }
        window.refreshTrayFromHeadless()
      }
    }, userData: userData)
  }

  private func unregisterHeadlessTrayCallback() {
    headlessBridge.setTrayCallback(nil, userData: nil)
    if let token = activeTrayCallbackToken {
      activeTrayCallbackToken = nil
      Self.trayCallbackLock.lock()
      Self.trayCallbackTargets.removeValue(forKey: token)
      Self.trayCallbackLock.unlock()
    }
  }

  private func attachFlutterEngine(preserveFrame: Bool) {
    if isEngineUnloaded && !pressedByKeyCode.isEmpty {
      releaseAllHotkeys()
    }
    unregisterHeadlessTrayCallback()
    headlessBridge.setActive(false)
    teardownScreenShareAudio()

    let windowFrame = self.frame
    let shouldDisplay = !isEngineUnloaded
    let flutterViewController = FlutterViewController()
    self.contentViewController = flutterViewController
    if preserveFrame {
      self.setFrame(windowFrame, display: shouldDisplay)
    }
    if !styleMask.contains(.fullScreen) {
      // FlClash 的隐藏标题栏组合：标题文字不画、标题栏透明、内容铺满窗口。
      // 系统红绿灯保留，由 Dart 侧按 78×32 的区域让位。
      self.titleVisibility = .hidden
      self.titlebarAppearsTransparent = true
      self.styleMask.insert(.fullSizeContentView)
    }

    RegisterGeneratedPlugins(registry: flutterViewController)
    screenShareAudioPlugin = ScreenShareAudioPlugin.register(
      with: flutterViewController.engine.binaryMessenger)
    DesktopCaptureFocusGuard.installIfNeeded()
    setupGlobalHotkey(flutterViewController)
    setupWindowChannel(flutterViewController)
    setupTrayChannel(flutterViewController)
    setupFileDropChannel(flutterViewController)

    isEngineUnloaded = false
    isEngineUnloading = false
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if event.type == .keyDown,
      event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
      event.charactersIgnoringModifiers?.lowercased() == "w"
    {
      self.performClose(nil)
      return true
    }
    return super.performKeyEquivalent(with: event)
  }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    if shouldKeepRunningInTray {
      hideToTray()
      return false
    }
    return true
  }

  override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
    super.order(place, relativeTo: otherWin)
    if place != .out {
      hasShownOnce = true
      if isHiddenToTray {
        setTrayHidden(false)
      }
    }
    syncWindowVisibilityEvents()
  }

  override func orderOut(_ sender: Any?) {
    super.orderOut(sender)
    syncWindowVisibilityEvents()
  }

  private var currentSurfaceVisible: Bool {
    if !hasShownOnce && self.isVisible {
      hasShownOnce = true
    }
    let windowVisible = !hasShownOnce || self.isVisible
    return windowVisible && !NSApplication.shared.isHidden
  }

  private func emitWindowEvent(_ name: String) {
    windowChannel?.invokeMethod("onEvent", arguments: ["name": name])
  }

  @objc private func windowVisibilityChanged(_ notification: Notification) {
    syncWindowVisibilityEvents()
  }

  private func syncWindowVisibilityEvents() {
    let minimized = self.isMiniaturized
    if minimized != lastReportedMinimized {
      lastReportedMinimized = minimized
      emitWindowEvent(minimized ? "minimize" : "restore")
    }
    let visible = currentSurfaceVisible
    if visible != lastReportedVisible {
      lastReportedVisible = visible
      emitWindowEvent(visible ? "show" : "hide")
    }
  }

  @objc private func fullScreenStateChanged(_ notification: Notification) {
    windowChannel?.invokeMethod(
      "onFullScreenChanged", arguments: styleMask.contains(.fullScreen))
    if notification.name == NSWindow.didExitFullScreenNotification
      && pendingHideAfterExitFullScreen
    {
      pendingHideAfterExitFullScreen = false
      if shouldKeepRunningInTray {
        setTrayHidden(true)
        orderOut(nil)
      } else {
        setTrayHidden(false)
      }
    }
  }

  func prepareForExplicitQuit(fromDart: Bool) {
    isExplicitlyTerminating = true
    pendingHideAfterExitFullScreen = false
    if fromDart {
      explicitQuitFromDart = true
    }
  }

  func teardownScreenShareAudio() {
    screenShareAudioPlugin?.shutdown()
    screenShareAudioPlugin = nil
  }

  func teardownTray() {
    if let item = statusItem {
      NSStatusBar.system.removeStatusItem(item)
      statusItem = nil
    }
    statusMenu = nil
    trayIconCache.removeAll()
  }

  private func hideToTray() {
    guard shouldKeepRunningInTray else {
      return
    }
    if styleMask.contains(.fullScreen) {
      // 全屏态下直接 orderOut 会残留黑屏 Space，先退出全屏再隐藏窗口。
      pendingHideAfterExitFullScreen = true
      toggleFullScreen(nil)
      return
    }
    setTrayHidden(true)
    orderOut(nil)
  }

  func showFromTray() {
    pendingHideAfterExitFullScreen = false
    isEngineUnloading = false
    if isEngineUnloaded {
      attachFlutterEngine(preserveFrame: true)
    }
    if NSApplication.shared.isHidden {
      NSApplication.shared.unhide(nil)
    }
    if isMiniaturized {
      deminiaturize(nil)
    }
    if !styleMask.contains(.fullScreen) {
      titleVisibility = .hidden
      titlebarAppearsTransparent = true
      styleMask.insert(.fullSizeContentView)
    }
    makeKeyAndOrderFront(nil)
    NSApplication.shared.activate(ignoringOtherApps: true)
    setTrayHidden(false)
    syncWindowVisibilityEvents()
  }

  private func setTrayHidden(_ hidden: Bool) {
    guard isHiddenToTray != hidden else {
      return
    }
    isHiddenToTray = hidden
    trayChannel?.invokeMethod("onTrayHiddenChanged", arguments: ["hidden": hidden])
  }

  private func trayIconImage(for state: TrayIconState) -> NSImage {
    if let cached = trayIconCache[state] {
      return cached
    }
    let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { rect in
      guard let ctx = NSGraphicsContext.current?.cgContext else {
        return false
      }
      ctx.saveGState()
      ctx.scaleBy(x: rect.width / 24.0, y: rect.height / 24.0)
      ctx.setShouldAntialias(true)
      ctx.setAllowsAntialiasing(true)
      ctx.setLineCap(.round)
      ctx.setLineJoin(.round)
      ctx.setStrokeColor(NSColor.black.cgColor)
      ctx.setFillColor(NSColor.black.cgColor)

      func drawMicrophone() {
        let capsule = CGPath(
          roundedRect: CGRect(x: 9.2, y: 3.8, width: 5.6, height: 9.4),
          cornerWidth: 2.8,
          cornerHeight: 2.8,
          transform: nil)
        ctx.addPath(capsule)
        ctx.fillPath()

        ctx.setLineWidth(2.0)
        ctx.move(to: CGPoint(x: 6.4, y: 10.5))
        ctx.addLine(to: CGPoint(x: 6.4, y: 12.0))
        ctx.addArc(
          center: CGPoint(x: 12.0, y: 12.0),
          radius: 5.6,
          startAngle: .pi,
          endAngle: 0,
          clockwise: true)
        ctx.addLine(to: CGPoint(x: 17.6, y: 10.5))
        ctx.strokePath()

        ctx.move(to: CGPoint(x: 12.0, y: 17.6))
        ctx.addLine(to: CGPoint(x: 12.0, y: 20.4))
        ctx.move(to: CGPoint(x: 8.8, y: 20.4))
        ctx.addLine(to: CGPoint(x: 15.2, y: 20.4))
        ctx.strokePath()
      }

      func drawDiagonalSlashWithKnockout() {
        ctx.setBlendMode(.clear)
        ctx.setLineWidth(4.4)
        ctx.move(to: CGPoint(x: 3.8, y: 3.8))
        ctx.addLine(to: CGPoint(x: 20.2, y: 20.2))
        ctx.strokePath()

        ctx.setBlendMode(.normal)
        ctx.setLineWidth(2.1)
        ctx.move(to: CGPoint(x: 4.2, y: 4.2))
        ctx.addLine(to: CGPoint(x: 19.8, y: 19.8))
        ctx.strokePath()
      }

      switch state {
      case .disconnected:
        // 空闲未连接态：镂空单色耳机轮廓。
        ctx.setLineWidth(2.0)
        ctx.addArc(
          center: CGPoint(x: 12.0, y: 12.5),
          radius: 7.8,
          startAngle: .pi,
          endAngle: 0,
          clockwise: false)
        ctx.strokePath()

        ctx.setLineWidth(1.8)
        let leftCup = CGPath(
          roundedRect: CGRect(x: 4.2, y: 12.5, width: 4.0, height: 6.6),
          cornerWidth: 1.4,
          cornerHeight: 1.4,
          transform: nil)
        let rightCup = CGPath(
          roundedRect: CGRect(x: 15.8, y: 12.5, width: 4.0, height: 6.6),
          cornerWidth: 1.4,
          cornerHeight: 1.4,
          transform: nil)
        ctx.addPath(leftCup)
        ctx.addPath(rightCup)
        ctx.strokePath()

      case .online:
        drawMicrophone()

      case .muted:
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        drawMicrophone()
        drawDiagonalSlashWithKnockout()
        ctx.endTransparencyLayer()

      case .deafened:
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        ctx.setLineWidth(2.1)
        ctx.addArc(
          center: CGPoint(x: 12.0, y: 12.5),
          radius: 7.8,
          startAngle: .pi,
          endAngle: 0,
          clockwise: false)
        ctx.strokePath()

        let leftCup = CGPath(
          roundedRect: CGRect(x: 3.9, y: 12.2, width: 4.6, height: 7.2),
          cornerWidth: 1.6,
          cornerHeight: 1.6,
          transform: nil)
        let rightCup = CGPath(
          roundedRect: CGRect(x: 15.5, y: 12.2, width: 4.6, height: 7.2),
          cornerWidth: 1.6,
          cornerHeight: 1.6,
          transform: nil)
        ctx.addPath(leftCup)
        ctx.addPath(rightCup)
        ctx.fillPath()
        drawDiagonalSlashWithKnockout()
        ctx.endTransparencyLayer()

      case .away:
        ctx.setLineWidth(2.1)
        ctx.addEllipse(in: CGRect(x: 3.8, y: 3.8, width: 16.4, height: 16.4))
        ctx.strokePath()

        ctx.move(to: CGPoint(x: 12.0, y: 7.2))
        ctx.addLine(to: CGPoint(x: 12.0, y: 12.0))
        ctx.addLine(to: CGPoint(x: 15.8, y: 14.3))
        ctx.strokePath()
      }

      ctx.restoreGState()
      return true
    }
    image.isTemplate = true
    trayIconCache[state] = image
    return image
  }

  private func applyTrayIconState(_ state: TrayIconState, force: Bool = false) {
    if !force && currentTrayIconState == state {
      return
    }
    currentTrayIconState = state
    guard let button = statusItem?.button else {
      return
    }
    button.image = trayIconImage(for: state)
    button.imagePosition = .imageOnly
  }

  private func ensureStatusItem() -> Bool {
    if let existing = statusItem, existing.button != nil {
      return true
    }
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    guard let button = item.button else {
      NSStatusBar.system.removeStatusItem(item)
      statusItem = nil
      return false
    }
    button.image = trayIconImage(for: currentTrayIconState)
    button.imagePosition = .imageOnly
    button.toolTip = "FlSpeak"
    let menu = NSMenu()
    menu.autoenablesItems = false
    item.menu = menu
    statusItem = item
    statusMenu = menu
    return true
  }

  private func applyTrayMenuPayload(_ payload: [String: Any]) {
    if let rawIconState = payload["iconState"] as? String,
      let iconState = TrayIconState(rawValue: rawIconState)
    {
      applyTrayIconState(iconState)
    }
    if let tooltip = payload["tooltip"] as? String, !tooltip.isEmpty {
      statusItem?.button?.toolTip = tooltip
    }
    guard let rawItems = payload["items"] as? [[String: Any]] else {
      return
    }
    let menu = statusMenu ?? NSMenu()
    menu.autoenablesItems = false
    menu.removeAllItems()
    for raw in rawItems {
      if raw["separator"] as? Bool == true {
        menu.addItem(NSMenuItem.separator())
        continue
      }
      let id = raw["id"] as? String ?? ""
      let label = raw["label"] as? String ?? ""
      let enabled = raw["enabled"] as? Bool ?? true
      let canInvoke = enabled && !id.isEmpty
      let item = NSMenuItem(
        title: label,
        action: canInvoke ? #selector(handleTrayMenuItem(_:)) : nil,
        keyEquivalent: "")
      item.target = canInvoke ? self : nil
      item.representedObject = id
      item.isEnabled = canInvoke
      menu.addItem(item)
    }
    statusMenu = menu
    statusItem?.menu = menu
  }

  @objc private func handleTrayMenuItem(_ sender: NSMenuItem) {
    guard let actionId = sender.representedObject as? String, !actionId.isEmpty else {
      return
    }
    if isEngineUnloaded {
      switch actionId {
      case "showWindow", "primaryClick":
        showFromTray()
      case "quit":
        performHeadlessQuit()
      case "toggleMic", "toggleSpeaker", "toggleAway", "disconnect":
        _ = headlessBridge.dispatchTrayAction(actionId)
      default:
        break
      }
      return
    }
    trayChannel?.invokeMethod("onAction", arguments: ["id": actionId])
  }

  private func isEligibleForEngineUnload(allowingInProgress: Bool) -> Bool {
    let unloadingStateOk = allowingInProgress ? isEngineUnloading : !isEngineUnloading
    return isHiddenToTray
      && isTrayAvailable
      && !isExplicitlyTerminating
      && !isEngineUnloaded
      && unloadingStateOk
      && pressedByKeyCode.isEmpty
      && headlessBridge.ensureBound()
  }

  private func performEngineUnload() {
    guard isEligibleForEngineUnload(allowingInProgress: true) else {
      isEngineUnloading = false
      return
    }

    teardownScreenShareAudio()

    windowChannel?.setMethodCallHandler(nil)
    trayChannel?.setMethodCallHandler(nil)
    hotkeyChannel?.setMethodCallHandler(nil)
    fileDropChannel?.setMethodCallHandler(nil)
    windowChannel = nil
    trayChannel = nil
    hotkeyChannel = nil
    fileDropChannel = nil
    isFileDragActive = false
    unregisterDraggedTypes()
    releaseAllDroppedSecurityScopedUrls()

    let savedFrame = self.frame
    autoreleasepool {
      if let controller = self.contentViewController as? FlutterViewController {
        let engine = controller.engine
        self.contentViewController = nil
        engine.shutDownEngine()
      }
    }
    self.setFrame(savedFrame, display: false)

    isEngineUnloaded = true
    isEngineUnloading = false

    registerHeadlessTrayCallback()
    headlessBridge.setActive(true)
    refreshTrayFromHeadless()

    headlessBridge.reclaimMemory()
    DispatchQueue.main.async { [weak self] in
      self?.headlessBridge.reclaimMemory()
    }
  }

  private func refreshTrayFromHeadless() {
    guard isEngineUnloaded, !isExplicitlyTerminating else {
      return
    }
    guard let payload = headlessBridge.fetchTraySnapshotPayload() else {
      return
    }
    applyTrayMenuPayload(payload)
  }

  private func performHeadlessQuit() {
    prepareForExplicitQuit(fromDart: false)
    shutdownHeadlessForTermination()
    DispatchQueue.main.async {
      NSApplication.shared.terminate(nil)
    }
  }

  func shutdownHeadlessForTermination() {
    unregisterHeadlessTrayCallback()
    unregisterHotkey()
    teardownScreenShareAudio()
    teardownTray()
    _ = headlessBridge.shutdown()
  }

  private func setupTrayChannel(_ controller: FlutterViewController) {
    trayChannel = FlutterMethodChannel(
      name: "flspeak/tray",
      binaryMessenger: controller.engine.binaryMessenger)

    trayChannel?.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(false)
        return
      }
      switch call.method {
      case "initialize":
        let payload = call.arguments as? [String: Any] ?? [:]
        if let closeToTray = payload["closeToTray"] as? Bool {
          self.closeToTrayEnabled = closeToTray
        }
        let available = self.ensureStatusItem()
        if available {
          self.applyTrayMenuPayload(payload)
        }
        result(available)
      case "setCloseToTray":
        guard let enabled = call.arguments as? Bool else {
          result(FlutterError(code: "bad_args", message: "setCloseToTray: value", details: nil))
          return
        }
        self.closeToTrayEnabled = enabled
        if !enabled {
          self.pendingHideAfterExitFullScreen = false
        }
        result(true)
      case "updateMenu":
        if let payload = call.arguments as? [String: Any] {
          self.applyTrayMenuPayload(payload)
        }
        result(true)
      case "isAvailable":
        result(self.isTrayAvailable)
      case "canUnloadEngine":
        result(self.isEligibleForEngineUnload(allowingInProgress: false))
      case "unloadEngine":
        guard self.isEligibleForEngineUnload(allowingInProgress: false) else {
          result(false)
          return
        }
        self.isEngineUnloading = true
        result(true)
        DispatchQueue.main.async { [weak self] in
          self?.performEngineUnload()
        }
      case "showWindow":
        self.showFromTray()
        result(true)
      case "quit":
        self.prepareForExplicitQuit(fromDart: true)
        self.teardownScreenShareAudio()
        self.teardownTray()
        result(true)
        DispatchQueue.main.async {
          NSApplication.shared.terminate(nil)
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func setupWindowChannel(_ controller: FlutterViewController) {
    windowChannel = FlutterMethodChannel(
      name: "flspeak/window",
      binaryMessenger: controller.engine.binaryMessenger)

    windowChannel?.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "setBackgroundColor":
        guard let self = self, let argb = call.arguments as? Int else {
          result(false)
          return
        }
        let value = UInt32(bitPattern: Int32(truncatingIfNeeded: argb))
        self.backgroundColor = NSColor(
          srgbRed: CGFloat((value >> 16) & 0xFF) / 255.0,
          green: CGFloat((value >> 8) & 0xFF) / 255.0,
          blue: CGFloat(value & 0xFF) / 255.0,
          alpha: CGFloat((value >> 24) & 0xFF) / 255.0)
        result(true)
      case "startDragging":
        guard let event = self?.currentEvent else {
          result(false)
          return
        }
        // 通道调用返回时 pointer event 可能已经结束；排到主队列再取一次。
        DispatchQueue.main.async {
          self?.performDrag(with: event)
        }
        result(true)
      case "toggleZoom":
        if let self = self {
          if self.styleMask.contains(.fullScreen) {
            self.toggleFullScreen(nil)
          } else {
            self.zoom(nil)
          }
        }
        result(true)
      case "isFullScreen":
        result(self?.styleMask.contains(.fullScreen) ?? false)
      case "setFullScreen":
        guard let self = self, let fullScreen = call.arguments as? Bool else {
          result(FlutterError(code: "bad_args", message: "setFullScreen: value", details: nil))
          return
        }
        if fullScreen {
          self.pendingHideAfterExitFullScreen = false
        }
        if self.styleMask.contains(.fullScreen) != fullScreen {
          self.toggleFullScreen(nil)
        }
        result(true)
      case "isMinimized":
        result(self?.isMiniaturized ?? false)
      case "isVisible":
        result(self?.currentSurfaceVisible ?? true)
      case "close":
        self?.performClose(nil)
        result(true)
      case "focus":
        self?.showFromTray()
        result(true)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func setupFileDropChannel(_ controller: FlutterViewController) {
    fileDropChannel = FlutterMethodChannel(
      name: "flspeak/file_drop",
      binaryMessenger: controller.engine.binaryMessenger)
    fileDropChannel?.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "releasePaths":
        let paths = call.arguments as? [String] ?? []
        self?.releaseDroppedSecurityScopedUrls(paths)
        result(true)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    registerForDraggedTypes([.fileURL])
  }

  private func droppedFileUrls(from pasteboard: NSPasteboard) -> [URL] {
    let options: [NSPasteboard.ReadingOptionKey: Any] = [
      .urlReadingFileURLsOnly: true
    ]
    guard
      let objects = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL]
    else {
      return []
    }
    return objects.filter { $0.isFileURL }
  }

  private func flutterDropPoint(for sender: NSDraggingInfo) -> (Double, Double) {
    guard let view = self.contentView else {
      return (Double(sender.draggingLocation.x), Double(sender.draggingLocation.y))
    }
    let local = view.convert(sender.draggingLocation, from: nil)
    let flippedY = view.isFlipped ? local.y : (view.bounds.height - local.y)
    return (Double(local.x), Double(flippedY))
  }

  private func releaseDroppedSecurityScopedUrls(_ paths: [String]) {
    for path in paths {
      if let url = activeDropSecurityScopedUrls.removeValue(forKey: path) {
        url.stopAccessingSecurityScopedResource()
      }
    }
  }

  private func releaseAllDroppedSecurityScopedUrls() {
    for (_, url) in activeDropSecurityScopedUrls {
      url.stopAccessingSecurityScopedResource()
    }
    activeDropSecurityScopedUrls.removeAll()
  }

  func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    guard !isEngineUnloaded, !droppedFileUrls(from: sender.draggingPasteboard).isEmpty else {
      isFileDragActive = false
      return []
    }
    isFileDragActive = true
    let (x, y) = flutterDropPoint(for: sender)
    fileDropChannel?.invokeMethod(
      "onDropEvent",
      arguments: ["type": "enter", "x": x, "y": y])
    return .copy
  }

  func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
    guard !isEngineUnloaded, !droppedFileUrls(from: sender.draggingPasteboard).isEmpty else {
      if isFileDragActive {
        isFileDragActive = false
        fileDropChannel?.invokeMethod(
          "onDropEvent",
          arguments: ["type": "leave", "x": 0.0, "y": 0.0])
      }
      return []
    }
    let eventType = isFileDragActive ? "update" : "enter"
    isFileDragActive = true
    let (x, y) = flutterDropPoint(for: sender)
    fileDropChannel?.invokeMethod(
      "onDropEvent",
      arguments: ["type": eventType, "x": x, "y": y])
    return .copy
  }

  func draggingExited(_ sender: NSDraggingInfo?) {
    guard isFileDragActive else {
      return
    }
    isFileDragActive = false
    fileDropChannel?.invokeMethod(
      "onDropEvent",
      arguments: ["type": "leave", "x": 0.0, "y": 0.0])
  }

  func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
    return !isEngineUnloaded && !droppedFileUrls(from: sender.draggingPasteboard).isEmpty
  }

  func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    isFileDragActive = false
    let urls = droppedFileUrls(from: sender.draggingPasteboard)
    guard !urls.isEmpty else {
      return false
    }
    var paths: [String] = []
    paths.reserveCapacity(urls.count)
    for url in urls {
      let path = url.path
      if path.isEmpty {
        continue
      }
      if activeDropSecurityScopedUrls[path] == nil, url.startAccessingSecurityScopedResource() {
        activeDropSecurityScopedUrls[path] = url
      }
      paths.append(path)
    }
    guard !paths.isEmpty else {
      return false
    }
    let (x, y) = flutterDropPoint(for: sender)
    fileDropChannel?.invokeMethod(
      "onDropEvent",
      arguments: ["type": "drop", "x": x, "y": y, "paths": paths])
    return true
  }

  func concludeDragOperation(_ sender: NSDraggingInfo?) {
    isFileDragActive = false
  }

  private func setupGlobalHotkey(_ controller: FlutterViewController) {
    hotkeyChannel = FlutterMethodChannel(
      name: "flspeak/global_hotkey",
      binaryMessenger: controller.engine.binaryMessenger)

    hotkeyChannel?.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "syncBindings":
        guard let self = self else {
          result([String: Any]())
          return
        }
        let rawBindings = call.arguments as? [[String: Any]] ?? []
        result(self.syncBindings(rawBindings))
      case "unregisterAll":
        self?.unregisterHotkey()
        result(true)
      case "requestPermission":
        result(CGRequestListenEventAccess())
      case "openPermissionSettings":
        guard
          let url = URL(
            string:
              "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent"
          )
        else {
          result(false)
          return
        }
        result(NSWorkspace.shared.open(url))
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private static func isSupportedHotkeyCode(_ rawCode: Int) -> Bool {
    if rawCode >= 0 && rawCode <= Int(CGKeyCode.max) {
      return true
    }
    return rawCode == mouseButton4Code || rawCode == mouseButton5Code
  }

  /// 按当前绑定计算最小事件掩码：仅当存在鼠标侧键（code >= 0x10000）时订阅
  /// otherMouseDown / otherMouseUp，未绑定侧键时不产生鼠标事件回调开销。
  private static func requiredEventMask(
    for entries: [String: HotkeyBindingEntry]
  ) -> CGEventMask {
    var mask: CGEventMask = 0
    var needsKeyboard = false
    var needsMouse = false
    for entry in entries.values {
      if entry.code >= mouseCodeNamespace {
        needsMouse = true
      } else {
        needsKeyboard = true
      }
    }
    if needsKeyboard {
      mask |=
        (1 << CGEventType.keyDown.rawValue)
        | (1 << CGEventType.keyUp.rawValue)
        | (1 << CGEventType.flagsChanged.rawValue)
    }
    if needsMouse {
      mask |=
        (1 << CGEventType.otherMouseDown.rawValue)
        | (1 << CGEventType.otherMouseUp.rawValue)
    }
    return mask
  }

  /// 原子替换全部全局绑定；所需事件掩码变化时销毁并重建 eventTap。
  private func syncBindings(_ rawBindings: [[String: Any]]) -> [String: [String: Any?]] {
    guard !rawBindings.isEmpty else {
      unregisterHotkey()
      return [:]
    }
    var entries: [String: HotkeyBindingEntry] = [:]
    for raw in rawBindings {
      guard let id = raw["id"] as? String,
        let rawCode = raw["code"] as? Int,
        Self.isSupportedHotkeyCode(rawCode)
      else {
        continue
      }
      let modifiers = raw["modifiers"] as? Int ?? 0
      entries[id] = HotkeyBindingEntry(
        id: id, code: rawCode, modifiers: modifiers & 0xF)
    }
    guard !entries.isEmpty else {
      unregisterHotkey()
      return [:]
    }
    let requiredMask = Self.requiredEventMask(for: entries)
    if let tap = eventTap, eventMask == requiredMask, CGEvent.tapIsEnabled(tap: tap) {
      releaseAllHotkeys()
      hotkeyBindings = entries
      return entries.mapValues { _ in
        ["ok": true, "reason": "registered", "code": nil] as [String: Any?]
      }
    }
    unregisterHotkey()
    let callback: CGEventTapCallBack = { _, type, event, userInfo in
      guard let userInfo = userInfo else {
        return Unmanaged.passUnretained(event)
      }
      let window = Unmanaged<MainFlutterWindow>.fromOpaque(userInfo).takeUnretainedValue()
      return window.handleEventTap(type: type, event: event)
    }
    // 直接试探 CGEvent.tapCreate，不以 CGPreflightListenEventAccess() 短路；
    // 后者在进程内缓存旧结果，无法反映运行时在系统设置新授予的权限。
    guard
      let tap = CGEvent.tapCreate(
        tap: .cgSessionEventTap,
        place: .headInsertEventTap,
        options: .listenOnly,
        eventsOfInterest: requiredMask,
        callback: callback,
        userInfo: UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque()))
    else {
      let reason = CGPreflightListenEventAccess() ? "failed" : "permissionDenied"
      return entries.mapValues { _ in
        ["ok": false, "reason": reason, "code": nil] as [String: Any?]
      }
    }
    guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
      CFMachPortInvalidate(tap)
      return entries.mapValues { _ in
        ["ok": false, "reason": "failed", "code": nil] as [String: Any?]
      }
    }
    hotkeyBindings = entries
    pressedByKeyCode = [:]
    eventTap = tap
    eventTapRunLoopSource = source
    eventMask = requiredMask
    CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    CGEvent.tapEnable(tap: tap, enable: true)
    return entries.mapValues { _ in
      ["ok": true, "reason": "registered", "code": nil] as [String: Any?]
    }
  }

  private func emitHotkeyEvent(id: String, pressed: Bool) {
    if let channel = hotkeyChannel {
      if pressed {
        channel.invokeMethod("onKeyDown", arguments: ["id": id])
      } else {
        channel.invokeMethod("onKeyUp", arguments: ["id": id])
      }
      return
    }
    if isEngineUnloaded {
      _ = headlessBridge.dispatchHotkey(id, pressed: pressed)
    }
  }

  private func releaseAllHotkeys() {
    for id in pressedByKeyCode.values {
      emitHotkeyEvent(id: id, pressed: false)
    }
    pressedByKeyCode.removeAll()
  }

  private func handleEventTap(
    type: CGEventType,
    event: CGEvent
  ) -> Unmanaged<CGEvent>? {
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
      if let tap = eventTap {
        CGEvent.tapEnable(tap: tap, enable: true)
      }
      releaseAllHotkeys()
      return Unmanaged.passUnretained(event)
    }
    if type == .otherMouseDown || type == .otherMouseUp {
      let button = event.getIntegerValueField(.mouseEventButtonNumber)
      guard button == 3 || button == 4 else {
        return Unmanaged.passUnretained(event)
      }
      let code = Self.mouseCodeNamespace | Int(button)
      if type == .otherMouseDown {
        if pressedByKeyCode[code] == nil {
          let modifiers = Self.modifierMask(for: event.flags)
          if let binding = hotkeyBindings.values.first(where: {
            $0.code == code && $0.modifiers == modifiers
          }) {
            pressedByKeyCode[code] = binding.id
            emitHotkeyEvent(id: binding.id, pressed: true)
          }
        }
      } else {
        if let pressedId = pressedByKeyCode.removeValue(forKey: code) {
          emitHotkeyEvent(id: pressedId, pressed: false)
        }
      }
      return Unmanaged.passUnretained(event)
    }
    guard type == .keyDown || type == .keyUp || type == .flagsChanged else {
      return Unmanaged.passUnretained(event)
    }
    let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
    if type == .flagsChanged {
      // 修饰键与 Caps Lock 通过 flagsChanged 报告按下/松开；
      // 已记录在 pressedByKeyCode 中的键一旦对应修饰位熄灭即无条件释放。
      guard let cgKeyCode = CGKeyCode(exactly: keyCode),
        let flag = Self.flagForFlagsChangedKey(cgKeyCode)
      else {
        return Unmanaged.passUnretained(event)
      }
      let isDown = event.flags.contains(flag)
      if let pressedId = pressedByKeyCode[keyCode] {
        if !isDown {
          pressedByKeyCode.removeValue(forKey: keyCode)
          emitHotkeyEvent(id: pressedId, pressed: false)
        }
        return Unmanaged.passUnretained(event)
      }
      if isDown {
        let otherModifiers = Self.modifierMask(for: event.flags.subtracting(flag))
        if let binding = hotkeyBindings.values.first(where: {
          $0.code == keyCode && $0.modifiers == otherModifiers
        }) {
          pressedByKeyCode[keyCode] = binding.id
          emitHotkeyEvent(id: binding.id, pressed: true)
        }
      }
      return Unmanaged.passUnretained(event)
    }
    switch type {
    case .keyDown:
      if event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        || pressedByKeyCode[keyCode] != nil
      {
        break
      }
      let modifiers = Self.modifierMask(for: event.flags)
      if let binding = hotkeyBindings.values.first(where: {
        $0.code == keyCode && $0.modifiers == modifiers
      }) {
        pressedByKeyCode[keyCode] = binding.id
        emitHotkeyEvent(id: binding.id, pressed: true)
      }
    case .keyUp:
      if let pressedId = pressedByKeyCode.removeValue(forKey: keyCode) {
        emitHotkeyEvent(id: pressedId, pressed: false)
      }
    default:
      break
    }
    return Unmanaged.passUnretained(event)
  }

  /// 将 flagsChanged 上报的左右修饰键与 Caps Lock 键码映射到对应的标志位。
  private static func flagForFlagsChangedKey(_ keyCode: CGKeyCode) -> CGEventFlags? {
    switch keyCode {
    case 0x39:  // Caps Lock
      return .maskAlphaShift
    case 0x38, 0x3C:  // Left / Right Shift
      return .maskShift
    case 0x3B, 0x3E:  // Left / Right Control
      return .maskControl
    case 0x3A, 0x3D:  // Left / Right Option (Alt)
      return .maskAlternate
    case 0x37, 0x36:  // Left / Right Command (Meta)
      return .maskCommand
    default:
      return nil
    }
  }

  /// 只比较四个动作修饰键，忽略 Caps Lock 与 Fn 等不参与绑定的标志。
  private static func modifierMask(for flags: CGEventFlags) -> Int {
    var mask = 0
    if flags.contains(.maskControl) { mask |= 1 }
    if flags.contains(.maskShift) { mask |= 2 }
    if flags.contains(.maskAlternate) { mask |= 4 }
    if flags.contains(.maskCommand) { mask |= 8 }
    return mask
  }

  private func unregisterHotkey() {
    if let tap = eventTap {
      CGEvent.tapEnable(tap: tap, enable: false)
    }
    if let source = eventTapRunLoopSource {
      CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
      eventTapRunLoopSource = nil
    }
    if let tap = eventTap {
      CFMachPortInvalidate(tap)
      eventTap = nil
    }
    eventMask = 0
    releaseAllHotkeys()
    hotkeyBindings.removeAll()
  }
}

/// 窗口共享启动时拦截外部应用激活，避免 WebRTC `RTCDesktopCapturer` 将被共享应用切到前台。
///
/// `webrtc::WindowCapturerMac::FocusOnSelectedSource()` 会对目标进程调用
/// `-[NSRunningApplication activateWithOptions:]` 并在返回 `NO` 时中止采集；
/// 在 `startCapture` / `startCaptureWithFPS:` 调用栈内对该调用直接返回 `true`，
/// 既保留窗口后台采集，又不抢占当前前台焦点。
private enum DesktopCaptureFocusGuard {
  private static let suppressionKey = "fls.suppressExternalAppActivation"
  private static var installed = false

  static var isSuppressing: Bool {
    (Thread.current.threadDictionary[suppressionKey] as? Int ?? 0) > 0
  }

  static func withSuppression<T>(_ body: () -> T) -> T {
    let dict = Thread.current.threadDictionary
    let depth = dict[suppressionKey] as? Int ?? 0
    dict[suppressionKey] = depth + 1
    defer {
      if depth == 0 {
        dict.removeObject(forKey: suppressionKey)
      } else {
        dict[suppressionKey] = depth
      }
    }
    return body()
  }

  static func installIfNeeded() {
    guard !installed else { return }
    installed = true

    let originalSelector = #selector(NSRunningApplication.activate(options:))
    let swizzledSelector = #selector(NSRunningApplication.fls_activate(options:))
    if let originalMethod = class_getInstanceMethod(NSRunningApplication.self, originalSelector),
      let swizzledMethod = class_getInstanceMethod(NSRunningApplication.self, swizzledSelector)
    {
      method_exchangeImplementations(originalMethod, swizzledMethod)
    }

    guard let capturerClass: AnyClass = NSClassFromString("RTCDesktopCapturer") else { return }

    wrapMethod(capturerClass, selectorName: "startCaptureWithFPS:") { originalIMP, selector in
      typealias StartWithFPSIMP = @convention(c) (AnyObject, Selector, Int) -> Void
      let original = unsafeBitCast(originalIMP, to: StartWithFPSIMP.self)
      let block: @convention(block) (AnyObject, Int) -> Void = { receiver, fps in
        DesktopCaptureFocusGuard.withSuppression {
          original(receiver, selector, fps)
        }
      }
      return block
    }

    wrapMethod(capturerClass, selectorName: "startCapture") { originalIMP, selector in
      typealias StartIMP = @convention(c) (AnyObject, Selector) -> Void
      let original = unsafeBitCast(originalIMP, to: StartIMP.self)
      let block: @convention(block) (AnyObject) -> Void = { receiver in
        DesktopCaptureFocusGuard.withSuppression {
          original(receiver, selector)
        }
      }
      return block
    }
  }

  private static func wrapMethod(
    _ cls: AnyClass,
    selectorName: String,
    makeWrapper: (_ original: IMP, _ selector: Selector) -> Any
  ) {
    let selector = NSSelectorFromString(selectorName)
    guard let method = class_getInstanceMethod(cls, selector) else { return }
    let originalIMP = method_getImplementation(method)
    let block = makeWrapper(originalIMP, selector)
    method_setImplementation(method, imp_implementationWithBlock(block))
  }
}

private extension NSRunningApplication {
  @objc func fls_activate(options: NSApplication.ActivationOptions) -> Bool {
    if DesktopCaptureFocusGuard.isSuppressing && self != NSRunningApplication.current {
      return true
    }
    return fls_activate(options: options)
  }
}

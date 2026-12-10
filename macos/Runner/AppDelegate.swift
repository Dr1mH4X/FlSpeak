import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  private var flSpeakMainWindow: MainFlutterWindow? {
    mainFlutterWindow as? MainFlutterWindow
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return !(flSpeakMainWindow?.shouldKeepRunningInTray ?? false)
  }

  override func applicationShouldHandleReopen(
    _ sender: NSApplication,
    hasVisibleWindows flag: Bool
  ) -> Bool {
    if let window = flSpeakMainWindow {
      if !flag || window.isHiddenToTray || window.isMiniaturized || !window.isVisible {
        window.showFromTray()
      }
    }
    return true
  }

  override func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    if let window = flSpeakMainWindow {
      if window.explicitQuitFromDart {
        window.teardownScreenShareAudio()
        window.teardownTray()
        return .terminateNow
      }
      if window.isEngineUnloaded {
        window.prepareForExplicitQuit(fromDart: false)
        window.shutdownHeadlessForTermination()
        return .terminateNow
      }
      window.prepareForExplicitQuit(fromDart: false)
    }
    return super.applicationShouldTerminate(sender)
  }

  override func applicationWillTerminate(_ notification: Notification) {
    flSpeakMainWindow?.shutdownHeadlessForTermination()
    super.applicationWillTerminate(notification)
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }
}

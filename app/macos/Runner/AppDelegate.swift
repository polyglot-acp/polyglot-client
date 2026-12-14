import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }

  override func applicationShouldHandleReopen(
    _ sender: NSApplication,
    hasVisibleWindows flag: Bool
  ) -> Bool {
    if let window = resolveMainWindow(in: sender) {
      window.ensureOnVisibleScreen(bringToFront: true)
    }
    return true
  }

  override func applicationDidBecomeActive(_ notification: Notification) {
    if let window = resolveMainWindow(in: NSApp) {
      window.ensureOnVisibleScreen(bringToFront: false)
    }
  }

  private func resolveMainWindow(in app: NSApplication) -> MainFlutterWindow? {
    if let win = mainFlutterWindow as? MainFlutterWindow {
      return win
    }
    return app.windows.first(where: { $0 is MainFlutterWindow }) as? MainFlutterWindow
  }
}

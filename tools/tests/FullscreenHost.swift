import AppKit

@main @MainActor final class Fullscreen: NSObject, NSApplicationDelegate, NSWindowDelegate {
  var frame: NSWindow!
  static func main() {
    let app = NSApplication.shared
    let delegate = Fullscreen()
    app.setActivationPolicy(.regular)
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
  }
  func applicationDidFinishLaunching(_ n: Notification) {
    let screen =
      NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main!
    frame = NSWindow(
      contentRect: NSRect(
        x: screen.frame.midX - 360, y: screen.frame.midY - 240, width: 720, height: 480),
      styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
    frame.title = "Richer — Full Screen Test"
    frame.backgroundColor = .windowBackgroundColor
    let label = NSTextField(labelWithString: "Richer  ·  Full Screen Test")
    label.font = .systemFont(ofSize: 20, weight: .medium)
    label.textColor = .secondaryLabelColor
    label.sizeToFit()
    label.setFrameOrigin(NSPoint(x: 32, y: 32))
    frame.contentView?.addSubview(label)
    frame.collectionBehavior = [.fullScreenPrimary]
    frame.delegate = self
    frame.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.frame.toggleFullScreen(nil) }
    DispatchQueue.main.asyncAfter(deadline: .now() + 15) { NSApp.terminate(nil) }
  }
  func windowDidEnterFullScreen(_ notification: Notification) {
    print("full screen", frame.frame, frame.windowNumber)
    try? String(frame.windowNumber).write(
      toFile: CommandLine.arguments[1], atomically: true, encoding: .utf8)
  }
}

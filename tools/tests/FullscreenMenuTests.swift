import AppKit
import SwiftData

@testable import Richer

private struct LocalModel: LLMClient {
  var supportsTools: Bool { true }
  func stream(_ request: LLMRequest) -> AsyncThrowingStream<TextDelta, Error> {
    AsyncThrowingStream { sink in
      sink.yield(TextDelta(text: "Offline answer"))
      sink.finish()
    }
  }
}

@main @MainActor final class FullscreenMenuTests: NSObject, NSApplicationDelegate {
  static func main() {
    let app = NSApplication.shared
    let me = FullscreenMenuTests()
    app.setActivationPolicy(.regular)
    app.delegate = me
    withExtendedLifetime(me) { app.run() }
  }
  func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { false }
  func applicationDidFinishLaunching(_ n: Notification) {
    Task {
      do {
        try await check()
        exit(0)
      } catch {
        print(error)
        exit(1)
      }
    }
  }
  func check() async throws {
    let db = try ModelContainer(
      for: HistoryEntry.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    let d = db.mainContext
    let suite = "test.life." + UUID().uuidString
    let p = UserDefaults(suiteName: suite)!
    defer { p.removePersistentDomain(forName: suite) }
    let store = ProviderStore(defaults: p)
    let c = Coordinator(providerStore: store)
    c.modelContainer = db
    let bar = StatusItemController(coordinator: c, container: db)
    try await Task.sleep(for: .milliseconds(550))
    let prior = NSWorkspace.shared.frontmostApplication
    defer { prior?.activate() }
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let host = Process()
    host.executableURL = Bundle.main.executableURL!.deletingLastPathComponent()
      .appendingPathComponent("Fullscreen")
    host.arguments = [file.path]
    try host.run()
    if let target = NSRunningApplication(processIdentifier: host.processIdentifier) {
      NSApp.yieldActivation(to: target)
    }
    defer {
      if host.isRunning { host.terminate() }
      try? FileManager.default.removeItem(at: file)
    }
    for _ in 0..<80 where !FileManager.default.fileExists(atPath: file.path) {
      try await Task.sleep(for: .milliseconds(100))
    }
    let number = Int(try String(contentsOf: file, encoding: .utf8))!
    try await Task.sleep(for: .milliseconds(500))
    for _ in 0..<30
    where NSWorkspace.shared.frontmostApplication?.processIdentifier != host.processIdentifier {
      try await Task.sleep(for: .milliseconds(80))
    }
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == host.processIdentifier
    else { throw TaskIssue("not in fullscreen host") }
    let provider = ProviderConfig(
      id: UUID(), kind: .ollama, label: "Local", baseURL: "http://localhost:11434",
      defaultModel: "fixture", keychainKeyId: nil)
    store.add(provider)
    let session = TaskSession { _, _ in LocalModel() }
    let vm = InputViewModel(
      providerStore: store, library: c.skills, session: session, toolDefaults: p)
    session.temporary = true
    session.override = provider
    vm.inputText = "Fixture"
    session.prepare(vm, context: d, clearDraft: true)
    for _ in 0..<100 where session.running { try await Task.sleep(for: .milliseconds(10)) }
    guard session.temporary, session.chat.turns.count == 1 else { throw TaskIssue("no test data") }
    c.openInputWindow(transferred: vm)
    try await Task.sleep(for: .milliseconds(300))
    let panel = c.inputController.panel!
    let screen = NSScreen.screens[0].frame
    panel.setFrameOrigin(
      NSPoint(x: screen.midX - panel.frame.width / 2, y: screen.midY - panel.frame.height / 2))
    try await Task.sleep(for: .milliseconds(200))
    // WindowServer returns visible windows from front to back. A level alone
    // cannot tell us whether a menu is in the host application's Space.
    func visibleMenu() -> NSWindow? {
      guard NSWorkspace.shared.frontmostApplication?.processIdentifier == host.processIdentifier,
        let list = CGWindowListCopyWindowInfo(
          [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
      else { return nil }
      let order = list.compactMap { $0[kCGWindowNumber as String] as? Int }
      guard let floating = order.firstIndex(of: panel.windowNumber),
        let full = order.firstIndex(of: number), floating < full
      else { return nil }
      return NSApp.windows.first {
        $0.isVisible && $0.level.rawValue >= NSWindow.Level.popUpMenu.rawValue
          && order.prefix(floating).contains($0.windowNumber)
      }
    }
    // Test actual Pinyin when selected; never change the user's input source.
    func checkIME() async throws {
      guard let editor = panel.firstResponder as? RicherInputTextView,
        let input = editor.inputContext
      else { throw TaskIssue("Editor lost focus") }
      guard input.selectedKeyboardInputSource == "com.apple.inputmethod.SCIM.ITABC" else {
        print("SKIP: Simplified Pinyin is not selected")
        return
      }
      for key: CGKeyCode in [45, 34] {
        for down in [true, false] {
          let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down)!
          event.flags = []
          _ = input.handleEvent(NSEvent(cgEvent: event)!)
        }
        try await Task.sleep(for: .milliseconds(120))
      }
      try await Task.sleep(for: .milliseconds(450))
      let caret = editor.firstRect(forCharacterRange: editor.selectedRange(), actualRange: nil)
      let windows =
        CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        as? [[String: Any]]
      let order = windows?.compactMap { $0[kCGWindowNumber as String] as? Int } ?? []
      guard editor.hasMarkedText(), let index = order.firstIndex(of: panel.windowNumber),
        let full = order.firstIndex(of: number), index < full,
        NSWorkspace.shared.frontmostApplication?.processIdentifier == host.processIdentifier,
        NSApp.windows.contains(where: {
          $0 is NSPanel && $0.level.rawValue > panel.level.rawValue
            && $0.frame.intersects(caret.insetBy(dx: -64, dy: -64))
            && order.prefix(index).contains($0.windowNumber)
        })
      else { throw TaskIssue("No visible Pinyin candidates above the insertion point") }
      for down in [true, false] {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: 49, keyDown: down)!
        event.flags = []
        _ = input.handleEvent(NSEvent(cgEvent: event)!)
      }
      try await Task.sleep(for: .milliseconds(160))
      guard !editor.hasMarkedText(), editor.string.contains(where: { !$0.isASCII }),
        !session.running
      else { throw TaskIssue("Pinyin commit failed") }
      editor.string = ""
      editor.setSelectedRange(NSRange(location: 0, length: 0))
      vm.inputText = ""
      try await Task.sleep(for: .milliseconds(200))
      print("PASS: system Pinyin candidate window above editor on same full-screen Space")
    }
    try await checkIME()
    // Coordinates refer to the test window only, with English labels.
    let pt = NSPoint(x: panel.frame.width - 34, y: panel.frame.height - 21)
    func click(_ pt: NSPoint, in target: NSWindow? = nil) {
      for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        let event = NSEvent.mouseEvent(
          with: type, location: pt, modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime,
          windowNumber: (target ?? panel).windowNumber,
          context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        NSApp.postEvent(event, atStart: false)
      }
    }
    click(NSPoint(x: pt.x - 34, y: pt.y))
    try await Task.sleep(for: .milliseconds(150))
    click(pt)
    try await Task.sleep(for: .milliseconds(300))
    guard let more = visibleMenu() as? ActionPanel, more.parent === panel,
      screen.contains(more.frame),
      more.frame.intersects(panel.frame), !more.isOpaque
    else { throw TaskIssue("More menu hidden or in wrong Space") }
    click(pt)
    try await Task.sleep(for: .milliseconds(240))
    guard !more.isVisible else { throw TaskIssue("More did not close") }
    click(NSPoint(x: 108, y: pt.y)) // Save chat in the header
    try await Task.sleep(for: .milliseconds(350))
    guard vm.pinned, !session.temporary, !more.isVisible,
      try d.fetchCount(FetchDescriptor<HistoryEntry>()) == 1
    else { throw TaskIssue("Menu, pin or save failed") }
    func hasBackdrop(_ view: NSView) -> Bool {
      if let effect = view as? NSVisualEffectView, effect.blendingMode == .behindWindow {
        return true
      }
      return view.subviews.contains(where: hasBackdrop)
    }
    AppAppearance.apply("dark")
    _ = bar.perform(NSSelectorFromString("toggle"))
    try await Task.sleep(for: .milliseconds(300))
    guard let status = visibleMenu() as? ActionPanel else {
      throw TaskIssue("Status menu hidden or full-screen host lost focus")
    }
    guard !status.isOpaque, status.backgroundColor == .clear,
      let surface = status.contentView, !hasBackdrop(surface)
    else { throw TaskIssue("Status menu surface") }
    guard status.effectiveAppearance.name == NSAppearance.Name.darkAqua
    else { throw TaskIssue("Status menu did not follow dark mode") }
    _ = bar.perform(NSSelectorFromString("toggle"))
    AppAppearance.apply("light")
    try await Task.sleep(for: .milliseconds(450))
    try await checkIME()
    for x in [114, 202, 114, 202, 114, 202] {
      click(NSPoint(x: x, y: 31))
      try await Task.sleep(for: .milliseconds(420))
      guard let pop = visibleMenu() else { throw TaskIssue("Picker x=\(x) hidden, host active=\(NSWorkspace.shared.frontmostApplication?.processIdentifier == host.processIdentifier)") }
      pop.performClose(nil)
      try await Task.sleep(for: .milliseconds(350))
    }
    click(NSPoint(x: pt.x - 34, y: pt.y))
    try await Task.sleep(for: .milliseconds(300))
    guard !vm.pinned else { throw TaskIssue("Unpin failed") }
    click(pt)
    try await Task.sleep(for: .milliseconds(250))
    guard let unpinned = visibleMenu() as? ActionPanel, unpinned.parent === panel,
      unpinned.effectiveAppearance.name == NSAppearance.Name.aqua
    else {
      throw TaskIssue("Unpinned menu or appearance mismatch")
    }
    let escape = NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [],
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: unpinned.windowNumber,
      context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false,
      keyCode: 53)!
    NSApp.postEvent(escape, atStart: false)
    try await Task.sleep(for: .milliseconds(200))
    guard !unpinned.isVisible, panel.isKeyWindow else {
      throw TaskIssue("Escape failed to return editor focus")
    }
    try await checkIME()
    c.inputController.toggleMode()
    try await Task.sleep(for: .milliseconds(450))
    guard let standard = c.inputController.window, standard.isVisible, standard.level == .normal,
      c.inputController.panel == nil, c.inputController.viewModel === vm,
      standard.firstResponder is RicherInputTextView
    else { throw TaskIssue("Standard window focus or session changed") }
    c.stop()
    print("PASS: external full-screen host, both menus, pin, save and six picker presentations")
  }
}

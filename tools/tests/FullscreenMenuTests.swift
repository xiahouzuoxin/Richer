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
    app.setActivationPolicy(.accessory)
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
    defer {
      if host.isRunning { host.terminate() }
      try? FileManager.default.removeItem(at: file)
    }
    for _ in 0..<80 where !FileManager.default.fileExists(atPath: file.path) {
      try await Task.sleep(for: .milliseconds(100))
    }
    let number = Int(try String(contentsOf: file, encoding: .utf8))!
    try await Task.sleep(for: .milliseconds(500))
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
    var count = 0
    let observer = NotificationCenter.default.addObserver(
      forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main
    ) { note in
      guard let menu = note.object as? NSMenu else { return }
      let timer = Timer(timeInterval: 0.25, repeats: false) { _ in
        MainActor.assumeIsolated {
          if !menu.items.isEmpty && visibleMenu() != nil { count += 1 }
          menu.cancelTracking()
          if let idx = menu.items.firstIndex(where: { $0.title == "Save chat" }) {
            menu.performActionForItem(at: idx)
          }
        }
      }
      RunLoop.main.add(timer, forMode: .common)
    }
    defer { NotificationCenter.default.removeObserver(observer) }
    // Coordinates refer to the test window only, with English labels.
    let pt = NSPoint(x: panel.frame.width - 34, y: panel.frame.height - 32)
    func click(_ pt: NSPoint) {
      for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        let event = NSEvent.mouseEvent(
          with: type, location: pt, modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
          context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        NSApp.postEvent(event, atStart: false)
      }
    }
    click(NSPoint(x: pt.x - 34, y: pt.y))
    try await Task.sleep(for: .milliseconds(150))
    click(pt)
    try await Task.sleep(for: .milliseconds(750))
    _ = bar.perform(NSSelectorFromString("toggle"))
    try await Task.sleep(for: .milliseconds(300))
    guard vm.pinned, !session.temporary, count == 2,
      try d.fetchCount(FetchDescriptor<HistoryEntry>()) == 1
    else { throw TaskIssue("Menu, pin or save failed") }
    panel.presentForTextInput()
    try await Task.sleep(for: .milliseconds(200))
    for x in [150, 250, 150, 250, 150, 250] {
      click(NSPoint(x: x, y: 31))
      try await Task.sleep(for: .milliseconds(420))
      guard let pop = visibleMenu() else { throw TaskIssue("Picker hidden or full screen lost") }
      pop.performClose(nil)
      try await Task.sleep(for: .milliseconds(350))
    }
    click(NSPoint(x: pt.x - 34, y: pt.y))
    try await Task.sleep(for: .milliseconds(300))
    guard !vm.pinned else { throw TaskIssue("Unpin failed") }
    c.stop()
    print("PASS: external full-screen host, both menus, pin, save and six picker presentations")
  }
}

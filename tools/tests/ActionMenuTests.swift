import AppKit
import SwiftData
@testable import Richer

@main @MainActor final class ActionMenuTests: NSObject, NSApplicationDelegate {
  static func main() {
    let app = NSApplication.shared
    let me = ActionMenuTests()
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
    let suite = "test.life." + UUID().uuidString
    let p = UserDefaults(suiteName: suite)!
    defer { p.removePersistentDomain(forName: suite) }
    let store = ProviderStore(defaults: p)
    let c = Coordinator(providerStore: store)
    c.modelContainer = db
    defer { c.stop() }
    NSApp.activate(ignoringOtherApps:true)
    c.openInputWindow(prefilledText:"unsent")
    let vm = c.inputController.viewModel!
    func pause() async throws { try await Task.sleep(for:.milliseconds(200)) }
    func key(_ window:NSWindow, _ text:String, _ code:UInt16, _ flags:NSEvent.ModifierFlags = []) -> NSEvent {
      NSEvent.keyEvent(with:.keyDown, location:.zero, modifierFlags:flags,
        timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,
        context:nil,characters:text,charactersIgnoringModifiers:text,isARepeat:false,keyCode:code)!
    }
    for standard in [false,true] {
      if standard { c.openStandardWindow() }
      try await pause()
      let owner:NSWindow = standard ? c.inputController.window! : c.inputController.panel!
      for _ in 0..<30 where standard && !NSApp.isActive { try await Task.sleep(for:.milliseconds(50)) }
      owner.makeKeyAndOrderFront(nil)
      try await pause()
      guard owner.performKeyEquivalent(with:key(owner,"k",40,.command)) else { throw TaskIssue("Missing shortcut") }
      try await pause()
      guard let menu = owner.childWindows?.first(where:{ $0 is ActionPanel }), menu.isKeyWindow,
        let field = menu.firstResponder as? NSTextView else { throw TaskIssue("Missing search focus") }
      field.insertText("temp",replacementRange:NSRange(location:0,length:0))
      try await pause()
      guard field.string == "temp" else { throw TaskIssue("Search input missing") }
      NSApp.postEvent(key(menu,"\u{1b}",53),atStart:false)
      try await pause()
      guard !menu.isVisible, owner.isKeyWindow, vm.inputText == "unsent", !vm.session.running else {
        throw TaskIssue("Dismissal changed focus or draft")
      }
      guard let anchor = standard ? c.inputController.window?.commandAnchor : c.inputController.panel?.commandAnchor else { throw TaskIssue("Missing anchor") }
      let original = anchor.actions
      var selected = 0
      // Recent actions are shared across windows and reordered by name.
      let scope = standard ? "Standard" : "Floating"
      anchor.actions = { _ in [
        ChatAction("\(scope) Select one","circle") { selected = 1 },
        ChatAction("\(scope) Select two","circle") { selected = 2 }
      ] }
      anchor.present(search:true)
      try await pause()
      guard let list = owner.childWindows?.first(where:{ $0 is ActionPanel }) else { throw TaskIssue("Missing actions") }
      NSApp.postEvent(key(list,"\u{f701}",125,.function),atStart:false)
      try await pause()
      NSApp.postEvent(key(list,"\r",36),atStart:false)
      try await pause()
      anchor.actions = original
      guard selected == 2 && !list.isVisible else { throw TaskIssue("Arrow or Return failed: \(selected)") }
      anchor.present(search:true)
      try await pause()
      guard let picker = owner.childWindows?.first(where:{ $0 is ActionPanel }),
            let input = picker.firstResponder as? NSTextView else { throw TaskIssue("Missing chat search") }
      input.insertText("test-history-42",replacementRange:NSRange(location:0,length:0))
      try await pause()
      NSApp.postEvent(key(picker,"\r",36),atStart:false)
      try await pause()
      for _ in 0..<30 {
        if let field = c.inputController.window?.firstResponder as? NSTextView,
           field.isFieldEditor && field.string == "test-history-42" { break }
        try await Task.sleep(for:.milliseconds(40))
      }
      guard let chat = c.inputController.window,
            let search = chat.firstResponder as? NSTextView, search.isFieldEditor,
            search.string == "test-history-42", vm.inputText == "unsent",
            c.inputController.viewModel === vm else { throw TaskIssue("Lost history query or draft") }
      print("PASS: Command-K transfers a chat query without changing the draft")
      print("PASS: arrows and Return select the highlighted action")
      print("PASS: Command-K, search, Escape, focus and draft in " + (standard ? "standard" : "floating"))
    }
  }
}

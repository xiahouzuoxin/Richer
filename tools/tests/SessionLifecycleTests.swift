import AppKit
import SwiftData

@testable import Richer

@main @MainActor final class SessionLifecycleTests: NSObject, NSApplicationDelegate {
  static func main() {
    let app = NSApplication.shared
    let me = SessionLifecycleTests()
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
  func footprint() -> Int {
    var info = task_vm_info()
    var size = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / 4)
    let result = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) {
        task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &size)
      }
    }
    return result == KERN_SUCCESS ? Int(info.phys_footprint) / 1024 : -1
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
    let entries = (0..<40).map { i in
      let e = HistoryEntry(
        kind: .agent, originalText: "Test", resultText: "Item \(i)", modeOrTargetLang: "free",
        providerLabel: "Test", modelID: "test")
      e.updateSummary([])
      d.insert(e)
      return e
    }
    try d.save()
    c.openStandardWindow()
    for j in 0..<3 {
      for i in 0..<30 {
        try await c.selectSession(entries[i].id, context: d)
        try await Task.sleep(for: .milliseconds(25))
      }
      print("round", j, footprint(), "KiB", c.liveSessions.count)
    }
    for vm in c.liveSessions.dropFirst() {
      print("unexpected retained session flags", vm.hasDraft, vm.executing, vm.session.temporary,
            vm.session.error != nil, vm.session.saveFailed, vm.session.materials.items.count)
    }
    weak var old = c.inputController.viewModel
    let id = entries[29].id
    c.inputController.window!.performClose(nil)
    try await Task.sleep(for: .seconds(7))
    print("settled", footprint(), "KiB", old == nil, c.liveSessions.count)
    guard old == nil && c.liveSessions.isEmpty else { throw TaskIssue("retained") }
    let start = Date()
    c.openStandardWindow()
    for _ in 0..<200 where c.inputController.viewModel?.session.chat.id != id {
      try await Task.sleep(for: .milliseconds(5))
    }
    guard c.inputController.viewModel?.session.chat.id == id else {
      throw TaskIssue("reopen failed")
    }
    print(
      "PASS: released saved sessions and restored exact ID, reopen_ms",
      Date().timeIntervalSince(start) * 1000)
    c.stop()
  }
}

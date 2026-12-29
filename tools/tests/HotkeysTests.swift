import SwiftUI
import SwiftData
import KeyboardShortcuts
@testable import Richer

@main @MainActor struct HotkeysTests {
    static func main() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let suite = "hotkeys." + UUID().uuidString
        let prefs = UserDefaults(suiteName:suite)!
        defer { prefs.removePersistentDomain(forName:suite) }
        let coordinator = Coordinator(providerStore:ProviderStore(defaults:prefs),defaults:prefs)
        coordinator.skills.onChange = nil
        for i in 1...24 {
            coordinator.skills.save(Skill(name:"Plugin \(i)", instruction:"Test", enabled:i != 12))
        }
        let db = try ModelContainer(for:HistoryEntry.self, configurations:ModelConfiguration(isStoredInMemoryOnly:true))
        let root = NSHostingView(rootView:SettingsScene(initial:.hotkeys).environment(coordinator).modelContainer(db))
        let window = NSWindow(contentRect:NSRect(x:80,y:80,width:850,height:480),
                              styleMask:[.titled,.resizable],backing:.buffered,defer:false)
        window.contentView = root
        window.setFrameOrigin(NSPoint(x:-40000,y:-40000))
        window.orderBack(nil)
        try await Task.sleep(for:.milliseconds(400))
        func descendants(_ view:NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        guard let scroll = descendants(root).compactMap({ $0 as? NSScrollView }).first(where:{ $0.frame.width > 400 }),
              let doc = scroll.documentView else { throw TaskIssue("Missing Hotkeys scroll view") }
        window.setContentSize(NSSize(width:850,height:480))
        // Wait for the full-size title bar to settle its scroll insets.
        try await Task.sleep(for:.milliseconds(300))
        root.layoutSubtreeIfNeeded()
        let editors = descendants(root).compactMap { $0 as? KeyboardShortcuts.RecorderCocoa }
        let edges = editors.map { $0.convert($0.bounds,to:root).maxX }
        guard let first = edges.first, first > root.bounds.width - 80,
              edges.allSatisfy({ abs($0 - first) <= 1 }) else {
            throw TaskIssue("Shortcut column not aligned: \(edges)")
        }
        print("PASS: recorder column aligns across groups at minimum settings width")
        let start = scroll.contentView.bounds.minY
        let cpu = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
        var maximum:CGFloat = 0
        for direction in [-1,1] {
            for _ in 0..<36 {
                let wheel = CGEvent(scrollWheelEvent2Source:nil,units:.pixel,wheelCount:1,
                                    wheel1:Int32(direction*90),wheel2:0,wheel3:0)!
                let point = NSPoint(x:root.bounds.maxX - 70, y:root.bounds.midY)
                let hit = root.hitTest(point) ?? scroll
                hit.scrollWheel(with:NSEvent(cgEvent:wheel)!)
                window.displayIfNeeded()
                try await Task.sleep(for:.milliseconds(16))
                maximum = max(maximum,scroll.contentView.bounds.minY - start)
            }
            try await Task.sleep(for:.milliseconds(200))
        }
        let elapsed = (clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)-cpu)/1000000
        let count = descendants(root).filter { $0 is KeyboardShortcuts.RecorderCocoa }.count
        print("Hotkeys wheel CPU ms",elapsed,"distance",maximum,"height",doc.bounds.height,"recorders",count)
        guard maximum > 0,maximum >= doc.bounds.height - scroll.contentView.bounds.height - 2,
              abs(scroll.contentView.bounds.minY-start) < 2,
              count == coordinator.skills.list.count + 4 else { throw TaskIssue("Incomplete Hotkeys list or scroll") }
        print("PASS: Hotkeys scrolls to both ends and includes all plugin recorders")
    }
}

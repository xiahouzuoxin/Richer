import SwiftUI
import SwiftData
import KeyboardShortcuts
@testable import Richer

@main @MainActor struct HotkeysTests {
    static func main() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let suite = "hotkeys." + UUID().uuidString
        let prefs = UserDefaults(suiteName:suite)!
        defer { prefs.removePersistentDomain(forName:suite) }
        let coordinator = Coordinator(providerStore:ProviderStore(defaults:prefs),defaults:prefs)
        coordinator.skills.onChange = nil
        for i in 1...24 {
            coordinator.skills.save(Skill(name:"Plugin \(i)", instruction:"Test", enabled:i != 12))
        }
        let db = try ModelContainer(for:HistoryEntry.self, configurations:ModelConfiguration(isStoredInMemoryOnly:true))
        for pane in [SettingsScene.Pane.hotkeys, .general, .privacy, nil] {
            try await check(pane, coordinator:coordinator, db:db)
        }
    }

    static func check(_ pane:SettingsScene.Pane?, coordinator:Coordinator, db:ModelContainer) async throws {
        let root:NSView
        if pane == nil {
            // A short menu with no plugin recorders or Settings chrome.
            root = NSHostingView(rootView:ScrollView { Color.gray.frame(height:1000) }.richerSurface())
        } else {
            root = NSHostingView(rootView:SettingsScene(initial:pane ?? .general).environment(coordinator).modelContainer(db))
        }
        let window = NSWindow(contentRect:NSRect(x:80,y:80,width:850,height:480),
                              styleMask:[.titled,.resizable],backing:.buffered,defer:false)
        window.contentView = root
        precondition(!window.isVisible)
        root.layoutSubtreeIfNeeded()
        try await Task.sleep(for:.milliseconds(400))
        func descendants(_ view:NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        guard let scroll = descendants(root).compactMap({ $0 as? NSScrollView }).first(where:{ $0.frame.width > 400 }),
              let doc = scroll.documentView else { throw TaskIssue("Missing Hotkeys scroll view") }
        window.setContentSize(NSSize(width:850,height:480))
        // Wait for the full-size title bar to settle its scroll insets.
        try await Task.sleep(for:.milliseconds(300))
        root.layoutSubtreeIfNeeded()
        defer { precondition(!window.isVisible) }
        let anchors = descendants(root).compactMap { $0 as? PanelScrollHost.Anchor }
        guard anchors.count == 1, let host = anchors.first else { throw TaskIssue("Missing or duplicate scroll adapter") }
        try await trackpad(host.gesture,root,scroll,pane?.rawValue ?? "plain panel")
        guard pane == .hotkeys else { return }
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

    static func trackpad(_ handler:PanelScroll, _ root:NSView, _ scroll:NSScrollView, _ pane:String) async throws {
        let clip = scroll.contentView
        let top = clip.bounds.minY
        let point = NSPoint(x:root.bounds.maxX-75,y:root.bounds.midY)
        let start = root.convert(point,to:nil)
        let sequence = [(128,0,0),(1,0,2),(2,0,5),(2,0,9),(2,0,8),(2,0,6),(2,0,5),(2,0,4),(2,0,5),(4,0,0),
                        (0,1,6),(0,2,5),(0,2,5),(0,2,4),(0,2,3),(0,2,2),(0,2,1),(0,3,0)]
        for direction in [1,-1,1,1,-1,1] {
            let initial = clip.bounds.minY
            for (phase,momentum,delta) in sequence {
                let wheel = CGEvent(scrollWheelEvent2Source:nil,units:.pixel,wheelCount:1,
                                    wheel1:Int32(delta*direction),wheel2:0,wheel3:0)!
                wheel.timestamp = DispatchTime.now().uptimeNanoseconds
                wheel.setIntegerValueField(.scrollWheelEventIsContinuous,value:1)
                wheel.setIntegerValueField(.scrollWheelEventScrollPhase,value:Int64(phase))
                wheel.setIntegerValueField(.scrollWheelEventMomentumPhase,value:Int64(momentum))
                let event = NSEvent(cgEvent:wheel)!
                let location = momentum == 0 ? start : NSPoint(x:40,y:200)
                let consumed = handler.consume(event,in:root,at:location)
                guard consumed else {
                    throw TaskIssue("Gesture lost in \(pane) at phase \(phase), momentum \(momentum)")
                }
                try await Task.sleep(for:.milliseconds(8))
                if phase == 4 && direction < 0 { precondition(abs(clip.bounds.minY - initial - 44) < 1) }
            }
            let expected = direction < 0 ? initial + 70 : top
            precondition(abs(clip.bounds.minY - expected) < 1)
        }
        func sends(_ phase: Int64, x: Int32 = 0, y: Int32 = 0, flags: CGEventFlags = []) -> Bool {
            let cg = CGEvent(scrollWheelEvent2Source:nil,units:.pixel,wheelCount:2,wheel1:y,wheel2:x,wheel3:0)!
            cg.flags = flags
            cg.setIntegerValueField(.scrollWheelEventIsContinuous,value:1)
            cg.setIntegerValueField(.scrollWheelEventScrollPhase,value:phase)
            return handler.consume(NSEvent(cgEvent:cg)!,in:root,at:start)
        }
        let bottom = clip.constrainBoundsRect(clip.bounds.offsetBy(dx:0,dy:10000)).minY
        precondition(sends(1,y:-10000) && sends(4))
        precondition(abs(clip.bounds.minY-bottom) < 1)
        precondition(sends(1,y:14) && sends(4))
        precondition(abs(clip.bounds.minY-bottom+14) < 1)
        precondition(sends(1,y:10000) && sends(4))
        precondition(abs(clip.bounds.minY-top) < 1)
        print("PASS: \(pane) bottom clamp and immediate reverse")
        precondition(!sends(1,x:10))
        precondition(!sends(1,y:-10,flags:.maskCommand))
        precondition(sends(1) && sends(8) && !sends(2,y:-20))
        precondition(abs(clip.bounds.minY-top) < 1)
        print("PASS: \(pane) horizontal and modified input pass through, cancellation clears target")
        let mouse = CGEvent(scrollWheelEvent2Source:nil,units:.line,wheelCount:1,wheel1:-1,wheel2:0,wheel3:0)!
        precondition(!handler.consume(NSEvent(cgEvent:mouse)!,in:root,at:start))
        print("PASS: \(pane) rapid reversal, 44 pt drag + 26 pt momentum, mouse fallback")
    }
}

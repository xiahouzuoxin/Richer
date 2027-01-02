import SwiftUI
import SwiftData
import KeyboardShortcuts
@testable import Richer

@main @MainActor struct HotkeysTests {
    // Simulate the last picker frame still being visible during capture.
    private static func checkSelectionEdges() {
        let bounds = NSRect(x:0,y:0,width:80,height:60)
        let window = NSWindow(contentRect:bounds,styleMask:.borderless,backing:.buffered,defer:false)
        let picker = RegionPickerView(frame:bounds)
        window.contentView = picker
        func mouse(_ type:NSEvent.EventType, _ point:NSPoint) -> NSEvent {
            NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],timestamp:0,
                windowNumber:window.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1)!
        }
        for scale in [1,2] {
            let inset = 10 * scale
            let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:80*scale,pixelsHigh:60*scale,
                bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,
                bytesPerRow:0,bitsPerPixel:0)!
            picker.mouseDown(with:mouse(.leftMouseDown,NSPoint(x:70,y:50)))
            picker.mouseDragged(with:mouse(.leftMouseDragged,NSPoint(x:10,y:10)))
            NSGraphicsContext.saveGraphicsState()
            let context = NSGraphicsContext(bitmapImageRep:bitmap)!
            NSGraphicsContext.current = context
            context.cgContext.scaleBy(x:CGFloat(scale),y:CGFloat(scale))
            NSColor.clear.setFill()
            bounds.fill(using:.copy)
            picker.draw(bounds)
            NSGraphicsContext.restoreGraphicsState()
            precondition(bitmap.colorAt(x:0,y:0)!.alphaComponent > 0)
            for y in inset..<(bitmap.pixelsHigh-inset) {
                for x in inset..<(bitmap.pixelsWide-inset) {
                    precondition(bitmap.colorAt(x:x,y:y)!.alphaComponent == 0)
                }
            }
        }
        print("PASS: picker leaves the entire selection transparent at 1x and 2x")
    }

    static func main() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        checkSelectionEdges()
        for (id,code) in [("zh-Hans","zh-CN"),("zh-Hant","zh-TW"),("de","de-DE"),("ru","ru-RU"),("pt","pt-BR"),("xx","en-US")] {
            precondition(STTLocaleOption.defaultCode(for:Locale(identifier:id)) == code)
        }
        print("PASS: shared dictation and caption language defaults")
        let menu = MenuBarContent.visibleSkills(Skill.defaults + [Skill(name:"Reply"), Skill(name:"Hidden", enabled:false)])
        precondition(!Skill.defaults.contains { $0.id == "reply" } && !menu.contains { $0.id == "reply" })
        precondition(menu.contains { $0.name == "Reply" } && !menu.contains { !$0.enabled })
        precondition(["translate","refine","dictionary"].allSatisfy(Set(menu.map(\.id)).contains))
        print("PASS: compact status menu, retired Reply excluded, user-defined skills retained")
        let frame = NSRect(x:0, y:0, width:850, height:480)
        let chat = ChatWindow(contentRect:frame)
        let floating = InputPanel(contentRect:frame)
        for window in [chat as NSWindow, floating] {
            precondition(!window.isVisible && window.isOpaque && !window.ignoresMouseEvents)
            for name in [NSAppearance.Name.aqua, .darkAqua] {
                NSAppearance(named:name)!.performAsCurrentDrawingAppearance {
                    precondition(window.backgroundColor.alphaComponent == 1)
                }
            }
        }
        precondition(chat.level == .normal && chat.styleMask.contains(.resizable))
        precondition(floating.level == .floating && floating.styleMask.contains(.nonactivatingPanel))
        print("PASS: solid chat and floating windows preserve native levels and styles")
        let suite = "hotkeys." + UUID().uuidString
        let prefs = UserDefaults(suiteName:suite)!
        defer { prefs.removePersistentDomain(forName:suite) }
        func glassSetting() -> AppStorage<Bool> {
            AppStorage(wrappedValue:ChatGlass.enabledByDefault,ChatGlass.key,store:prefs)
        }
        precondition(!glassSetting().wrappedValue)
        glassSetting().wrappedValue = true
        precondition(glassSetting().wrappedValue)
        glassSetting().wrappedValue = ChatGlass.enabledByDefault
        precondition(!glassSetting().wrappedValue)
        for palette in RicherPalette.allCases {
            for flags in 0..<16 {
                let allowed = ChatGlass.allowed(palette, enabled:flags & 1 != 0, lowPower:flags & 2 != 0,
                    reduced:flags & 4 != 0, highContrast:flags & 8 != 0)
                precondition(allowed == (palette != .linen && flags == 1))
            }
        }
        func layers(_ view:NSView) -> Int {
            if let effect = view as? NSVisualEffectView, effect.blendingMode == .behindWindow,
               effect.material == .popover { return 1 }
            return view.subviews.reduce(0) { $0 + layers($1) }
        }
        for sidebar in [true,false] {
            let region:ChatGlass.Region = sidebar ? .sidebar : .panel
            let strengths = RicherPalette.allCases.map { $0.glassStrength(sidebar:sidebar) }
            precondition(strengths[2] == 0 && strengths[0] > 0 && strengths[0] < strengths[1] &&
                         strengths[1] < strengths[3] && strengths[3] < 1)
            let window:NSWindow = sidebar ? chat : floating
            for palette in RicherPalette.allCases {
                let root = NSHostingView(rootView:ChatSurface(palette:palette,region:region)
                    .frame(width:400,height:240))
                window.contentView = root
                for state:ChatGlass.Region? in [region,nil,region,nil] {
                    ChatGlass.shared.update(state)
                    try await Task.sleep(for:.milliseconds(55))
                    root.layoutSubtreeIfNeeded()
                    let count = layers(root)
                    precondition(count <= 1)
                    if state == nil || palette == .linen { precondition(count == 0) }
                    else if !NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency { precondition(count == 1) }
                }
            }
        }
        print("PASS: four themes, glass preference, power and accessibility policy, native layer removal")
        let layout = AppStorage(wrappedValue: AppAppearance.compactByDefault, AppAppearance.compactKey, store: prefs)
        precondition(layout.wrappedValue && EnvironmentValues().compactTranscript)
        layout.wrappedValue = false
        precondition(!AppStorage(wrappedValue: AppAppearance.compactByDefault, AppAppearance.compactKey, store: prefs).wrappedValue)
        prefs.removeObject(forKey: AppAppearance.compactKey)
        print("PASS: compact chat default and persisted opt-out")
        let now = Date(timeIntervalSince1970: 1_740_000_000)
        let today = UsageLedger.index(now)
        let sample = RunUsage(requests:3, reported:2, input:100, output:30, cached:60, reviewTokens:20)
        for offset in [-365,-364,0] {
            UsageLedger.record(sample, defaults:prefs, now:Calendar.current.date(byAdding:.day,value:offset,to:now)!)
        }
        UsageLedger.record(nil, defaults:prefs,now:now)
        let archive = prefs.data(forKey:UsageLedger.key)
        let ledger = UsageLedger.combined(archive:archive,current:prefs.data(forKey:UsageLedger.currentKey))
        precondition(ledger.days.count == 2 && ledger.days[today-364]?.tasks == 1)
        let day = ledger.days[today]!
        precondition(day.tasks == 2 && day.tokens == 130 && day.requests == 3 && day.reported == 2)
        UsageLedger.record(nil, defaults:prefs,now:now)
        precondition(prefs.data(forKey:UsageLedger.key) == archive)
        for offset in [1,0] {
            UsageLedger.record(nil, defaults:prefs, now:Calendar.current.date(byAdding:.day,value:offset,to:now)!)
        }
        let merged = UsageLedger.combined(archive:prefs.data(forKey:UsageLedger.key),current:prefs.data(forKey:UsageLedger.currentKey))
        precondition(merged.days[today]?.tasks == 4 && merged.days[today+1]?.tasks == 1)
        precondition(UsageLedger.load(Data("invalid".utf8)).days.isEmpty)
        let zone = TimeZone(identifier:"America/Los_Angeles")!
        let start = ISO8601DateFormatter().date(from:"2026-03-08T08:00:00Z")!
        precondition(UsageLedger.index(start.addingTimeInterval(23*3600),zone:zone) == UsageLedger.index(start,zone:zone)+1)
        print("PASS: daily totals, partial usage, cached and review tokens, retention and DST")
        try await checkAgentEditors(prefs)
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

    static func checkAgentEditors(_ prefs:UserDefaults) async throws {
        let store = ProviderStore(defaults:prefs)
        store.defaultAgent = .claudeCode
        for engine in [AgentEngine.codex,.claudeCode,.openCode] {
            store.setDefaultModel("test-"+engine.rawValue,for:engine)
            precondition(ProviderStore(defaults:prefs).configuration(engine)?.defaultModel == "test-"+engine.rawValue)
            store.setDefaultModel("",for:engine)
            precondition(store.configuration(engine)?.defaultModel == "")
        }
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:620,height:500),
                              styleMask:[.titled,.resizable],backing:.buffered,defer:false)
        func editor(_ v:NSView) -> NSTextView? {
            if let t = v as? NSTextView, t.isEditable && !t.isFieldEditor { return t }
            for child in v.subviews { if let t = editor(child) { return t } }
            return nil
        }
        let style = "简洁回答\nPrefer diagrams"
        for initial in ["",style] {
            let root = NSHostingView(rootView:AgentSettingsDetail(engine:.richer,store:store,url:nil,back:{})
                .defaultAppStorage(prefs))
            window.contentView = root
            root.layoutSubtreeIfNeeded()
            try await Task.sleep(for:.milliseconds(250))
            guard let text = editor(root), text.string == initial, window.makeFirstResponder(text) else {
                throw TaskIssue("Missing editable response style")
            }
            let hit = root.hitTest(text.convert(NSPoint(x:20,y:7),to:root.superview))
            precondition(hit === text || hit?.isDescendant(of:text) == true)
            let next = initial.isEmpty ? style : ""
            text.insertText(next,replacementRange:NSRange(location:0,length:text.string.utf16.count))
            try await Task.sleep(for:.milliseconds(120))
            precondition(prefs.string(forKey:InputViewModel.responseStyleKey) == next)
            precondition(store.defaultAgent == .claudeCode && !window.isVisible)
            window.contentView = nil
        }
        print("PASS: editable agent prompt, hit test, multiline input, reopen, clear and independent CLI defaults")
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
        precondition(scroll.hasVerticalScroller && doc.bounds.height > scroll.documentVisibleRect.height)
        if pane != nil {
            guard window.isOpaque, window.backgroundColor.alphaComponent == 1,
                  !window.ignoresMouseEvents, window.level == .normal else {
                throw TaskIssue("Settings must use a solid, interactive window at normal level")
            }
            for fraction in [0.2,0.5,0.8] {
                let location = scroll.convert(NSPoint(x:scroll.bounds.midX,y:scroll.bounds.height*fraction),to:root.superview)
                guard let hit = root.hitTest(location), hit === scroll || hit.isDescendant(of:scroll) else {
                    throw TaskIssue("Missing settings hit target")
                }
            }
            print("PASS: solid settings window and scroll targets", pane!.rawValue)
        }
        // Exercise NSScrollView itself, including native scroller synchronization.
        let clip = scroll.contentView
        let top = clip.bounds.minY
        let bottom = clip.constrainBoundsRect(clip.bounds.offsetBy(dx:0,dy:100000)).minY
        let point = NSPoint(x:root.bounds.midX,y:root.bounds.midY)
        guard let bar = scroll.verticalScroller, bottom > top else { throw TaskIssue("Missing vertical scroller") }
        for sign in [-1,1] {
            let before = clip.bounds.minY
            for (phase,momentum,dy) in [(1,0,3),(2,0,9),(2,0,12),(2,0,10),(4,0,0),(0,1,6),(0,2,4),(0,2,2),(0,3,0)] {
                let wheel = CGEvent(scrollWheelEvent2Source:nil,units:.pixel,wheelCount:1,
                                    wheel1:Int32(sign*dy),wheel2:0,wheel3:0)!
                wheel.timestamp = DispatchTime.now().uptimeNanoseconds
                wheel.setIntegerValueField(.scrollWheelEventIsContinuous,value:1)
                wheel.setIntegerValueField(.scrollWheelEventScrollPhase,value:Int64(phase))
                wheel.setIntegerValueField(.scrollWheelEventMomentumPhase,value:Int64(momentum))
                (root.hitTest(point) ?? scroll).scrollWheel(with:NSEvent(cgEvent:wheel)!)
                try await Task.sleep(for:.milliseconds(12))
            }
            try await Task.sleep(for:.milliseconds(120))
            let offset = clip.bounds.minY
            // Rubber-banding moves the clip beyond its range. The thumb stays at the edge.
            let expectedThumb = min(1, max(0, (offset-top)/(bottom-top)))
            guard CGFloat(sign)*(before-offset) > 2,
                  abs(bar.doubleValue - expectedThumb) < 0.02 else {
                throw TaskIssue("Native scroll mismatch: \(before) -> \(offset), thumb \(bar.doubleValue), range \(top)...\(bottom)")
            }
        }
        clip.scroll(to:NSPoint(x:0,y:top))
        scroll.reflectScrolledClipView(clip)
        print("PASS: native gesture and thumb",pane?.rawValue ?? "panel")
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

}

import AppKit
import SwiftData
import SwiftUI
@testable import Richer

@main @MainActor struct SidebarTests {
    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let suite = "sidebar." + UUID().uuidString
        let preferences = UserDefaults(suiteName:suite)!
        defer { preferences.removePersistentDomain(forName:suite) }
        precondition(ChatText.defaultSize == 13 && ChatText.range == 10...22)
        // Exercise the window preference boundary with an isolated defaults suite.
        let sample = NSHostingView(rootView: Text("Interface text").interfaceFont(.body)
            .fixedSize().richerTheme().defaultAppStorage(preferences))
        let initialWidth = sample.fittingSize.width
        preferences.set(22, forKey: ChatText.sizeKey)
        try await Task.sleep(for: .milliseconds(60))
        precondition(sample.fittingSize.width == initialWidth)
        for size in InterfaceSize.allCases {
            preferences.set(size.rawValue, forKey: InterfaceSize.key)
            try await Task.sleep(for: .milliseconds(60))
            let width = sample.fittingSize.width
            switch size {
            case .small: precondition(width < initialWidth)
            case .standard: precondition(width == initialWidth)
            case .large: precondition(width > initialWidth)
            }
            precondition(preferences.integer(forKey: ChatText.sizeKey) == 22)
        }
        // Only an explicit preset action resets the user's chat zoom, including reselection.
        do {
            let view = NSHostingView(rootView: AppearanceSettingsView().richerTheme().defaultAppStorage(preferences))
            view.sizingOptions = []
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 580, height: 756),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = view
            for index in [2, 0, 1, 2] {
                try await Task.sleep(for: .milliseconds(150))
                view.layoutSubtreeIfNeeded()
                precondition(preferences.integer(forKey: ChatText.sizeKey) == 22)
                let controls = descendants(view).compactMap { $0 as? NSSegmentedControl }
                guard let picker = controls.first(where: { $0.label(forSegment: 0) == String(localized: "Small") })
                    else { fatalError("Missing interface size control") }
                picker.selectedSegment = index
                precondition(picker.sendAction(picker.action, to: picker.target))
                try await Task.sleep(for: .milliseconds(60))
                precondition(preferences.string(forKey: InterfaceSize.key) == InterfaceSize.allCases[index].rawValue)
                precondition(preferences.object(forKey: ChatText.sizeKey) == nil)
                guard let stepper = descendants(view).compactMap({ $0 as? NSStepper }).first
                    else { fatalError("Missing chat size stepper") }
                stepper.integerValue += 1
                precondition(stepper.sendAction(stepper.action, to: stepper.target))
                try await Task.sleep(for: .milliseconds(60))
                precondition(preferences.integer(forKey: ChatText.sizeKey) == [13, 14, 16][index])
                preferences.set(22, forKey: ChatText.sizeKey)
            }
            window.contentView = nil
            print("PASS: preset reselection, chat size reset and manual zoom")
        }
        preferences.removeObject(forKey: InterfaceSize.key)
        preferences.removeObject(forKey: ChatText.sizeKey)
        print("PASS: interface font sizes update live independently of chat text")
        let db = try ModelContainer(for:HistoryEntry.self,configurations:ModelConfiguration(isStoredInMemoryOnly:true))
        let c = Coordinator(providerStore:ProviderStore(defaults:preferences),defaults:preferences)
        c.modelContainer = db
        let controller = c.inputController
        let vm = InputViewModel(providerStore:c.providerStore,library:c.skills)
        let entries = (0..<8).map { i in
            let entry = HistoryEntry(timestamp:Date(timeIntervalSinceNow:Double(-i)),kind:.agent,originalText:"Question \(i)",
                                     resultText:"Answer \(i)",modeOrTargetLang:"free",providerLabel:"Test",modelID:"test")
            entry.updateSummary([])
            db.mainContext.insert(entry)
            return entry
        }
        var turn = ChatSession.Turn(id:UUID(),question:"\nInitial title\nMore",attachments:[],
                                    skill:"Ask",skillID:"free",model:"Test",target:"",notes:"")
        let follow = ChatSession.Turn(id:UUID(),question:"Follow-up",attachments:[],
                                      skill:"Ask",skillID:"free",model:"Test",target:"",notes:"")
        let other = InputViewModel(providerStore:c.providerStore,library:c.skills)
        other.session.restore(entries[1],turns:[turn],vm:other)
        c.bindTaskEvents(other)
        let id = other.session.chat.id
        let done = TaskNotices.Ticket(id,.completion,turn.id)
        let grant = TaskNotices.Ticket(id,.approval,UUID())
        precondition(TaskNotices.Ticket(done.identifier) == done)
        precondition(TaskNotices.Ticket(grant.identifier) == grant)
        precondition(TaskNotices.Ticket("task.approval.invalid") == nil)
        precondition(!c.notices.post(done) && !c.notices.post(grant))
        for old in ["richer.notifications.approval", "richer.notifications.completion"] {
            preferences.set(true,forKey:old)
            _ = TaskNotices(owner:c)
            precondition(preferences.bool(forKey:TaskNotices.key) && preferences.object(forKey:old) == nil)
            preferences.removeObject(forKey:TaskNotices.key)
        }
        preferences.set(true,forKey:TaskNotices.key)
        let approval = Task { try await other.session.authorize("fixture",detail:"private",destination:"test",id:grant.event) }
        for _ in 0..<50 where other.session.grant == nil { try await Task.sleep(for:.milliseconds(5)) }
        guard other.session.grant != nil else { throw TaskIssue("Missing pending approval") }
        precondition(c.notices.shouldPresent(grant) && !c.notices.post(grant))
        precondition(!c.notices.post(grant))
        c.viewed(id)
        precondition(!c.notices.shouldPresent(grant) && other.session.grant?.id == grant.event)
        other.session.cancelGrant(grant.event)
        do { _ = try await approval.value; preconditionFailure("Unexpected approval") } catch is CancellationError {}
        other.session.running = true
        other.session.stop()
        precondition(!c.notices.shouldPresent(done))
        other.session.didFinish?(true)
        precondition(c.notices.shouldPresent(done))
        let second = TaskNotices.Ticket(vm.session.chat.id,.approval,UUID())
        precondition(c.notices.post(second))
        c.viewed(id)
        precondition(!c.notices.shouldPresent(done) && c.notices.shouldPresent(second))
        c.notices.clear(second.chat,kind:.approval)
        precondition(!c.notices.shouldPresent(second))
        let removed = HistoryEntry(timestamp:Date(),kind:.agent,originalText:"Discard me",
                                   resultText:"done",modeOrTargetLang:"free",providerLabel:"fixture",modelID:"test")
        db.mainContext.insert(removed)
        try db.mainContext.save()
        let toRemove = removed.id
        let ticket = TaskNotices.Ticket(toRemove,.completion,UUID())
        precondition(c.notices.post(ticket))
        c.stageHistoryDeletion([toRemove],delay:.milliseconds(10))
        c.undoHistoryDeletion()
        try await Task.sleep(for:.milliseconds(40))
        let query = FetchDescriptor<HistoryEntry>(predicate:#Predicate { $0.id == toRemove })
        let kept = try ModelContext(db).fetchCount(query)
        precondition(kept == 1 && c.notices.shouldPresent(ticket))
        c.stageHistoryDeletion([toRemove],delay:.milliseconds(10))
        for _ in 0..<100 where !c.pendingDeletion.isEmpty { try await Task.sleep(for:.milliseconds(5)) }
        let remaining = try ModelContext(db).fetchCount(query)
        precondition(remaining == 0 && !c.notices.shouldPresent(ticket))
        print("PASS: history undo and delayed deletion without sidebar clear notifications only after save")
        preferences.removeObject(forKey:TaskNotices.key)
        c.notices.settingsChanged()
        precondition(!c.notices.post(done) && !c.notices.post(grant))
        print("PASS: notification routing, one toggle and preference migration, deduplication, cancellation and no implicit consent")
        entries[0].updateSummary([turn,follow])
        precondition(entries[0].displayTitle == "Initial title")
        turn.question = ""
        turn.attachments = ["document.txt"]
        precondition(HistoryEntry.initialTitle(turn,original:"Later",fallback:"Draft") == "document.txt")
        try db.mainContext.save()
        controller.prepare(viewModel:vm,modelContainer:db,openingStandard:true,onOpenHistory:{})
        controller.attachWorkspace()
        guard let window = controller.window, let root = window.contentView else { throw TaskIssue("No workspace") }
        root.layoutSubtreeIfNeeded()
        try await Task.sleep(for:.milliseconds(500))
        root.layoutSubtreeIfNeeded()
        func descendants(_ v:NSView)->[NSView] { [v] + v.subviews.flatMap(descendants) }
        guard let list = descendants(root).compactMap({$0 as? NSTableView}).first,
              list.numberOfRows >= 8, window.makeFirstResponder(list) else { throw TaskIssue("Missing list") }
        guard window.styleMask.contains(.fullSizeContentView), window.titleVisibility == .hidden,
              window.titlebarAppearsTransparent, window.titlebarSeparatorStyle == .none,
              let titleFrame = root.superview, let zoom = window.standardWindowButton(.zoomButton),
              let sidebar = root.subviews.first else { throw TaskIssue("Missing unified titlebar") }
        func zoomChat(_ character: String, _ modifiers: NSEvent.ModifierFlags = .command) -> Bool {
            let event = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:modifiers,timestamp:0,
                windowNumber:window.windowNumber,context:nil,characters:character,
                charactersIgnoringModifiers:character,isARepeat:false,keyCode:0)!
            return ChatZoom.handle(event,in:window,defaults:preferences)
        }
        for size in InterfaceSize.allCases {
            preferences.set(size.rawValue,forKey:InterfaceSize.key)
            precondition(size.chatSize(nil) == Int(size.bodySize))
            precondition(zoomChat("=") && preferences.integer(forKey:ChatText.sizeKey) == Int(size.bodySize)+1)
            precondition(zoomChat("+",[.command,.shift]))
            precondition(!zoomChat("-",[.command,.option]))
            for _ in 0..<24 { precondition(zoomChat("-")) }
            precondition(preferences.integer(forKey:ChatText.sizeKey) == 10)
            for _ in 0..<24 { precondition(zoomChat("+")) }
            precondition(preferences.integer(forKey:ChatText.sizeKey) == 22)
            precondition(zoomChat("0") && preferences.object(forKey:ChatText.sizeKey) == nil)
        }
        print("PASS: chat zoom follows interface, respects bounds, shortcuts and reset")
        let lights = zoom.convert(zoom.bounds,to:root)
        guard lights.maxX < 84, !window.isVisible else { throw TaskIssue("Window buttons overlap toolbar") }
        for point in [sidebar.frame.maxX - 25, root.bounds.width - 164, root.bounds.width - 28] {
            let target = NSPoint(x:point,y:root.bounds.height - 19)
            guard let hit = titleFrame.hitTest(root.convert(target,to:titleFrame)), hit.isDescendant(of:root) else {
                throw TaskIssue("Window title intercepts chat control")
            }
        }
        for palette in RicherPalette.allCases {
            for name in [NSAppearance.Name.aqua,.darkAqua,.accessibilityHighContrastAqua,.accessibilityHighContrastDarkAqua] {
                NSAppearance(named:name)?.performAsCurrentDrawingAppearance {
                    let paint = palette.paint
                    func luminance(_ value:NSColor) -> CGFloat {
                        let rgb = value.usingColorSpace(.sRGB)!
                        func linear(_ v:CGFloat) -> CGFloat { v < 0.04045 ? v/12.92 : pow((v+0.055)/1.055,2.4) }
                        return 0.2126*linear(rgb.redComponent) + 0.7152*linear(rgb.greenComponent) + 0.0722*linear(rgb.blueComponent)
                    }
                    for bg in [paint.paper,paint.sidebar,paint.editor] {
                        let a = luminance(paint.ink), b = luminance(bg)
                        precondition((max(a,b)+0.05)/(min(a,b)+0.05) >= 4.5)
                    }
                }
            }
        }
        print("PASS: hidden unified titlebar hit areas and four palettes in light, dark and increased contrast")
        let first = list.numberOfRows - entries.count
        func verifyHitArea() throws {
            let rect = list.rect(ofRow:first)
            guard rect.width > 100, rect.height > 15 else { throw TaskIssue("Empty history row") }
            for x in [rect.minX+12,rect.midX,rect.maxX-12] {
                let point = CGPoint(x:x,y:rect.midY)
                let hit = root.hitTest(root.convert(point,from:list))
                guard list.row(at:point) == first, hit === list || hit?.isDescendant(of:list) == true else {
                    throw TaskIssue("History row intercepted at x=\(x)")
                }
            }
        }
        try verifyHitArea()
        func verify(_ index:Int) async throws {
            for _ in 0..<100 {
                try await Task.sleep(for:.milliseconds(10))
                if controller.browser.selected == entries[index].id { break }
            }
            guard !window.isVisible, window.firstResponder === list,
                  list.selectedRow == first+index, controller.browser.selected == entries[index].id else {
                throw TaskIssue("Sidebar index \(index) mismatch: row \(list.selectedRow), first \(first), responder \(String(describing:window.firstResponder.map {type(of:$0)}))")
            }
        }
        list.selectRowIndexes(IndexSet(integer:first),byExtendingSelection:false)
        try await verify(0)
        func arrow(_ down:Bool) {
            let key = String(Unicode.Scalar(down ? NSDownArrowFunctionKey : NSUpArrowFunctionKey)!)
            let event = NSEvent.keyEvent(with:.keyDown, location:.zero,modifierFlags:[.numericPad,.function],
                                       timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,
                                       context:nil,characters:key,charactersIgnoringModifiers:key,isARepeat:false,
                                       keyCode:down ? 125 : 126)!
            window.firstResponder?.keyDown(with:event)
        }
        arrow(true)
        try await verify(1)
        arrow(false)
        try await verify(0)
        for i in 1..<entries.count { list.selectRowIndexes(IndexSet(integer:first+i),byExtendingSelection:false) }
        try await verify(entries.count-1)
        print("PASS: sidebar selection, down, up and rapid selection preserve keyboard owner and exact chat ID")
        guard let editor = window.initialFirstResponder as? RicherInputTextView,
              window.makeFirstResponder(editor), window.firstResponder === editor else { throw TaskIssue("Editor focus unavailable") }
        print("PASS: editor can reclaim focus after navigation")
        guard let split = root as? NSSplitView else { throw TaskIssue("Missing split view") }
        for _ in 0..<4 {
            controller.toggleSidebar()
            root.layoutSubtreeIfNeeded()
            guard split.arrangedSubviews.count == 1, split.arrangedSubviews.last?.frame == split.bounds,
                  list.window == nil, controller.viewModel?.sidebarHidden == true else { throw TaskIssue("Sidebar retained on collapse") }
            controller.toggleSidebar()
            root.layoutSubtreeIfNeeded()
            guard split.arrangedSubviews.count == 2, list.window === window,
                  list.isEnabled, controller.viewModel?.sidebarHidden == false, !window.isVisible else { throw TaskIssue("Sidebar lost on expand") }
        }
        try verifyHitArea()
        print("PASS: first question and attachment titles, collapse and restore full chat width")

        controller.viewModel?.pluginHost = c
        for alreadyHidden in [false,true] {
            if alreadyHidden { controller.toggleSidebar() }
            controller.browser.scheduled = true
            try await Task.sleep(for:.milliseconds(120))
            if !alreadyHidden {
                controller.toggleSidebar()
            }
            try await Task.sleep(for:.milliseconds(120))
            root.layoutSubtreeIfNeeded()
            guard let current = controller.viewModel, current.sidebarHidden,
                  list.window == nil, controller.browser.scheduled else { throw TaskIssue("Scheduled lost collapsed state") }
            current.toggleSidebar()
            try await Task.sleep(for:.milliseconds(120))
            precondition(controller.browser.scheduled && list.window === window)
            func shortcut(_ key:String, _ code:UInt16, _ flags:NSEvent.ModifierFlags = []) -> Bool {
                window.performKeyEquivalent(with:NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:flags,
                    timestamp:0,windowNumber:window.windowNumber,context:nil,characters:key,
                    charactersIgnoringModifiers:key,isARepeat:false,keyCode:code)!)
            }
            let requests = controller.browser.scheduleSearchRequest
            precondition(shortcut("f",3,.command) && controller.browser.scheduleSearchRequest == requests+1)
            controller.browser.scheduleQuery = "report"
            precondition(shortcut("\u{1b}",53) && controller.browser.scheduleQuery.isEmpty && controller.browser.scheduled)
            precondition(shortcut("\u{1b}",53) && controller.browser.scheduled)
            controller.browser.scheduled = false
            try await Task.sleep(for:.milliseconds(120))
        }
        print("PASS: Scheduled restores the sidebar before and after navigation without leaving the page")

        let center = window.frame.height - zoom.convert(zoom.bounds, to: nil).midY
        guard let inset = controller.viewModel?.toolbarInset,
              abs(center - inset - InputView.toolbarHeight / 2) <= 0.5 else {
            throw TaskIssue("Toolbar does not match system controls after navigation")
        }
        controller.toggleMode(presentPanel:false)
        let blank = InputViewModel(providerStore:c.providerStore,library:c.skills)
        func prepareBlank() {
            controller.prepare(viewModel:blank,modelContainer:db,onOpenHistory:{})
        }
        prepareBlank()
        try await Task.sleep(for:.milliseconds(120))
        let shell = controller.panel!
        let initial = shell.frame.size
        precondition(initial.width == 660 && (170..<240).contains(initial.height))
        for retired in [false,true] {
            shell.setContentSize(NSSize(width:743,height:1084))
            let manual = shell.frame.size
            prepareBlank()
            precondition(shell.frame.size == manual)
            if retired { controller.retireIfHidden() }
            blank.resetForFreshInput()
            prepareBlank()
            try await Task.sleep(for:.milliseconds(120))
            guard let panel = controller.panel, !panel.isVisible, panel.frame.size == initial else {
                throw TaskIssue("New chat inherited previous panel size")
            }
        }
        print("PASS: unified toolbar center and fresh panel size after resize and retirement")
    }
}

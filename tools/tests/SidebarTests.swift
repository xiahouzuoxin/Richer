import AppKit
import SwiftData
@testable import Richer

@main @MainActor struct SidebarTests {
    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let suite = "sidebar." + UUID().uuidString
        let preferences = UserDefaults(suiteName:suite)!
        defer { preferences.removePersistentDomain(forName:suite) }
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
        let first = list.numberOfRows - entries.count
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
    }
}

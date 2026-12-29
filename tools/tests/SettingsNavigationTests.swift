import SwiftUI
import SwiftData
@testable import Richer

@main struct SettingsNavigationTests: App {
    @NSApplicationDelegateAdaptor(Delegate.self) var delegate
    var body: some Scene {
        Settings { SettingsScene().environment(delegate.coordinator).modelContainer(delegate.container) }
    }
}
@MainActor final class Delegate: NSObject, NSApplicationDelegate {
    let coordinator = Coordinator()
    let container = try! ModelContainer(for:HistoryEntry.self, configurations:ModelConfiguration(isStoredInMemoryOnly:true))
    var window: InputPanel?
    func applicationDidFinishLaunching(_ notification:Notification) {
        let panel = InputPanel(contentRect:.init(x:50,y:50,width:320,height:80))
        panel.contentView = NSHostingView(rootView:Launcher())
        window = panel
        panel.presentForTextInput()
        DispatchQueue.main.asyncAfter(deadline:.now()+18) { exit(9) }
    }
}

struct Launcher: View {
    @Environment(\.openSettings) var open
    var body: some View {
        Text("Richer · Settings navigation test").onAppear {
            Task { @MainActor in
                try await Task.sleep(for:.milliseconds(500))
                let nav = SettingsNavigator.shared
                let test = Skill(name:"Route test",instruction:"Route target")
                var draft = ProviderDraft.new()
                draft.label = "Provider target"
                var first:NSWindow?
                for (index,request) in [SettingsNavigator.Request(pane:.plugins,skill:test),
                                       .init(pane:.providers,provider:draft),
                                       .init(pane:.agents),.init(pane:.general),.init(pane:.plugins,skill:test)].enumerated() {
                    nav.show(request,using:open)
                    try await Task.sleep(for:.milliseconds(850))
                    guard let w = nav.window, w.isVisible, nav.pending == nil, let view = w.contentView else {
                        print("Missing settings",index,NSApp.windows.map(\.title));exit(1)
                    }
                    if let first, first !== w { print("Duplicate window");exit(2) }
                    first = w
                    print("Target",index,w.title,w.frame.size)
                    @MainActor func fields(_ v:NSView) -> [String] {
                        ((v as? NSTextField).map { [$0.stringValue] } ?? []) + v.subviews.flatMap(fields)
                    }
                    let values = fields(view)
                    if index == 0 || index == 4 { precondition(values.contains(test.name)) }
                    if index == 1 { precondition(!values.contains(test.name)) }
                    if index == 1 { precondition(values.contains(draft.label)) }
                    if index == 3 {
                        precondition(!values.contains(draft.label) && !values.contains(test.name))
                        precondition(view.fittingSize.width <= w.frame.width)
                        print("PASS: General opens without widening the settings window")
                    }
                    if index == 4 {
                        w.close()
                        try await Task.sleep(for:.milliseconds(350))
                        nav.show(.init(pane:.providers,provider:draft),using:open)
                        try await Task.sleep(for:.milliseconds(850))
                        guard let reopened = nav.window, reopened.isVisible, let content = reopened.contentView, fields(content).contains(draft.label) else { exit(4) }
                        print("PASS: closed Settings reopens directly on Providers")
                    }
                }
                nav.window?.close()
                print("PASS: same native settings window for five navigation requests")
                exit(0)
            }
        }
    }
}

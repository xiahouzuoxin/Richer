import SwiftUI

/// One lightweight surface for status-item and chat actions. A menu window
/// created by AppKit may belong to the Dock app's desktop instead of the
/// nonactivating panel's full-screen Space. Anchor to the actual source view.
@MainActor final class ActionPanel: NSPanel {
  private static var active: ActionPanel?
  private weak var anchor: NSView?
  private weak var previousKey: NSWindow?
  private var outside: Any?
  private var local: Any?
  private var navigate: ((UInt16) -> Bool)?
  private var spaceObserver: NSObjectProtocol?
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }

  static func toggle<Content: View>(
    at view: NSView, status: Bool = false, navigate: ((UInt16) -> Bool)? = nil,
    @ViewBuilder content: (_ close: @escaping () -> Void) -> Content
  ) {
    let same = active?.anchor === view
    active?.dismiss()
    guard !same, let owner = view.window else { return }
    let rect = owner.convertToScreen(view.convert(view.bounds, to: nil))
    let point = status ? NSEvent.mouseLocation : NSPoint(x: rect.midX, y: rect.midY)
    guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? owner.screen
    else { return }
    // A document window already owns activation. Let its child participate in
    // normal key-window handoff instead of taking nonactivating panel focus.
    let document = owner is ChatWindow
    let panel = ActionPanel(
      contentRect: .zero, styleMask: document ? [.borderless] : [.borderless, .nonactivatingPanel],
      backing: .buffered, defer: false)
    panel.anchor = view
    panel.navigate = navigate
    panel.previousKey = NSApp.keyWindow
    panel.isReleasedWhenClosed = false
    panel.hidesOnDeactivate = false
    panel.hasShadow = true
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.animationBehavior = .none
    panel.collectionBehavior = document ? [.fullScreenAuxiliary,.transient,.ignoresCycle] : [
      .canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .transient, .ignoresCycle,
    ]
    let area = screen.visibleFrame.insetBy(dx: 5, dy: 5)
    let actions = content({ [weak panel] in panel?.dismiss() })
    let natural = NSHostingView(
      rootView: actions.richerSurface().clipShape(.rect(cornerRadius: 14)))
    var size = natural.fittingSize
    if size.height > area.height {
      size.height = area.height
      panel.contentView = NSHostingView(
        rootView: ScrollView { actions }
          .frame(width: size.width, height: size.height)
          .richerSurface().clipShape(.rect(cornerRadius: 14)))
    } else {
      panel.contentView = natural
    }
    let right = status && !screen.frame.intersects(rect) ? point.x + size.width / 2 : rect.maxX
    let x = max(area.minX, min(right, area.maxX) - size.width)
    let top =
      status ? min(area.maxY, screen.frame.maxY - NSStatusBar.system.thickness - 4) : rect.minY - 4
    let y = max(area.minY, min(top - size.height, area.maxY - size.height))
    panel.setFrame(NSRect(origin: NSPoint(x: x, y: y), size: size), display: false)
    active = panel
    if !status { owner.addChildWindow(panel, ordered: .above) }
    panel.level = .popUpMenu
    if document { panel.makeKeyAndOrderFront(nil) }
    else { panel.orderFrontRegardless(); panel.makeKey() }
    panel.watch()
  }

  private func watch() {
    let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
    outside = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in self?.dismiss()
    }
    local = NSEvent.addLocalMonitorForEvents(matching: clicks.union(.keyDown)) {
      [weak self] event in
      guard let self else { return event }
      if event.type == .keyDown {
        guard event.window === self else { return event }
        if (self.firstResponder as? NSTextView)?.hasMarkedText() == true { return event }
        if event.modifierFlags.intersection([.command,.option,.shift,.control]).isEmpty,
           self.navigate?(event.keyCode) == true { return nil }
        if event.keyCode == 53 || (event.keyCode == 40 && event.modifierFlags.intersection([.command,.option,.shift,.control]) == .command) {
          self.dismiss()
          return nil
        }
      } else if event.window !== self {
        if let view = self.anchor, event.window === view.window,
          view.bounds.contains(view.convert(event.locationInWindow, from: nil))
        {
          return event
        }
        self.dismiss()
      }
      return event
    }
    spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        // A delayed Space notification can arrive after switching from the
        // accessory panel to a regular window on the already active desktop.
        guard let self else { return }
        if let owner = self.parent as? ChatWindow, owner.isOnActiveSpace,
           self.isKeyWindow, NSApp.isActive { return }
        self.dismiss()
      }
    }
  }

  override func resignKey() {
    super.resignKey()
    if Self.active === self { dismiss() }
  }

  private func dismiss() {
    guard Self.active === self else { return }
    Self.active = nil
    if let outside { NSEvent.removeMonitor(outside) }
    if let local { NSEvent.removeMonitor(local) }
    if let spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver) }
    let restore = isKeyWindow ? previousKey : nil
    let owner = parent
    owner?.removeChildWindow(self)
    orderOut(nil)
    if let restore, restore.isVisible, restore.isOnActiveSpace {
      restore.makeKey()
      (restore as? InputPanel)?.focusEditor()
    }
    contentView = nil
  }
}

struct ChatAction {
    let name: String
    let icon: String
    let agent: AgentEngine?
    let enabled: Bool
    let destructive: Bool
    let checked: Bool
    let perform: () -> Void
    init(_ name: String, _ icon: String, agent: AgentEngine? = nil, enabled: Bool = true, destructive: Bool = false, checked: Bool = false,
         perform: @escaping () -> Void) {
        self.name = name
        self.icon = icon
        self.agent = agent
        self.enabled = enabled
        self.destructive = destructive
        self.checked = checked
        self.perform = perform
    }
}

/// Registered only on the hosting chat window. No global key monitor.
final class CommandAnchor: NSView {
    var actions: ((Bool) -> [ChatAction])?
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        (window as? ChatWindow)?.commandAnchor = self
        (window as? InputPanel)?.commandAnchor = self
    }
    func present(search: Bool) {
        guard window?.isVisible == true, let actions else { return }
        let choices = ActionChoices(actions(search), search:search)
        if search, let controller = window?.delegate as? InputWindowController {
            choices.controller = controller
            choices.searchChats = { [weak controller] term in
                controller?.showStandard(search:true, query:term)
            }
        }
        ActionPanel.toggle(at:self, navigate:{ key in search && choices.navigate(key) }) { close in
            ActionList(choices:choices,search:search,close:close)
        }
    }
    func handle(_ event:NSEvent) -> Bool {
        guard let window, window.isKeyWindow, window.attachedSheet == nil,
              event.modifierFlags.intersection([.command,.control,.shift,.option]) == .command,
              let key = event.charactersIgnoringModifiers?.lowercased(), key == "k" || key == "f",
              (window.firstResponder as? NSTextView)?.hasMarkedText() != true else { return false }
        if key == "f" {
            guard let session = (window.delegate as? InputWindowController)?.viewModel?.session,
                  !session.chat.turns.isEmpty else { return false }
            if !event.isARepeat { session.requestFindFocus = true; session.finding = true }
        } else if !event.isARepeat { present(search:true) }
        return true
    }
}

struct ActionButton: View {
    let actions: (Bool) -> [ChatAction]
    @State private var anchor = Anchor()
    private final class Anchor { weak var view: CommandAnchor? }
    private struct Location: NSViewRepresentable {
        let anchor: Anchor
        let actions: (Bool) -> [ChatAction]
        func makeNSView(context: Context) -> CommandAnchor { CommandAnchor() }
        func updateNSView(_ view: CommandAnchor, context: Context) {
            anchor.view = view
            view.actions = actions
        }
    }
    var body: some View {
        Button { anchor.view?.present(search:false) } label: {
            Image(systemName:"ellipsis.circle").font(.system(size:14,weight:.medium))
                .foregroundStyle(.secondary).frame(width:26,height:26).contentShape(Rectangle())
        }.buttonStyle(.plain).background(Location(anchor:anchor,actions:actions))
            .help("More actions (⌘K)").accessibilityLabel("More actions")
    }
}

@MainActor @Observable private final class ActionChoices {
    let actions: [ChatAction]
    weak var controller: InputWindowController?
    var results: [ChatAction] = []
    private var installed: [AgentEngine] = []
    func discoverAgents() async {
        guard actions.contains(where:{ $0.agent != nil }) else { return }
        let found = await Task.detached(priority:.userInitiated) {
            let paths = LocalAgent.searchPaths()
            return AgentEngine.allCases.filter { $0.local?.find(in:paths,apps:[]) != nil }
        }.value
        guard !Task.isCancelled else { return }
        installed = found
    }
    func lookup() async {
        let term = query.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !term.isEmpty, let host = controller?.coordinator, let db = host.modelContainer else { return }
        do {
            try await Task.sleep(for:.milliseconds(180))
            let rows = try await SessionSummary.page(db,query:term,limit:5)
            try Task.checkCancellation()
            results = rows.map { row in
                ChatAction(row.title,"bubble.left") { [weak host] in
                    guard let host else { return }
                    Task {
                        do {
                            try await host.selectSession(row.id,context:db.mainContext)
                            if let session = host.inputController.viewModel?.session, session.chat.id == row.id {
                                session.findQuery = term
                                session.finding = true
                            }
                        } catch { host.openHistoryWindow() }
                    }
                }
            }
        } catch { /* Keep the full history search action available. */ }
    }
    var searchChats: ((String) -> Void)?
    var query = "" { didSet { if oldValue != query { index = 0; results = [] } } }
    private static var recents: [String] = []
    static func remember(_ item:ChatAction) {
        guard item.icon != "bubble.left", item.icon != "magnifyingglass", !item.destructive, !item.name.hasPrefix("In progress"), !item.name.hasPrefix("Search chats") else { return }
        recents.removeAll { $0 == item.name }
        recents.insert(item.name,at:0)
        if recents.count > 5 { recents.removeLast() }
    }
    var index = 0
    init(_ actions:[ChatAction], search:Bool) {
        guard search else { self.actions = actions; return }
        var available = actions.filter(\.enabled)
        var recent: [ChatAction] = []
        for name in Self.recents {
            if let i = available.firstIndex(where:{ $0.name == name && !$0.destructive }) {
                recent.append(available.remove(at:i))
            }
        }
        self.actions = recent + available
    }
    var items: [ChatAction] {
        let term = query.trimmingCharacters(in:.whitespacesAndNewlines)
        let actions = self.actions.filter { item in
            guard let agent = item.agent else { return true }
            return installed.contains(agent)
        }
        var matches = actions
        if !term.isEmpty {
            let direct = actions.filter { $0.name.localizedStandardContains(term) }
            matches = direct + actions.filter { item in
                guard !item.destructive, !item.name.localizedStandardContains(term) else { return false }
                var suffix = item.name.lowercased()[...]
                for c in term.lowercased() where !c.isWhitespace {
                    guard let i = suffix.firstIndex(of:c) else { return false }
                    suffix = suffix[suffix.index(after:i)...]
                }
                return true
            }
        }
        if let searchChats {
            let title = String(localized:"Search chats")
            let text = title.localizedCaseInsensitiveCompare(term) == .orderedSame ? "" : term
            let name = text.isEmpty ? title : title + " · " + String(text.prefix(48))
            matches.insert(ChatAction(name,"magnifyingglass") { searchChats(text) },
                           at: term.isEmpty ? min(2,matches.count) : matches.count)
        }
        return matches + results
    }
    // Field editors normally consume arrow keys before SwiftUI receives them.
    func navigate(_ key:UInt16) -> Bool {
        guard key == 125 || key == 126 else { return false }
        let count = items.count
        if count > 0 { index = (index + (key == 126 ? -1 : 1) + count) % count }
        return true
    }
}

private struct ActionList: View {
    @Bindable var choices: ActionChoices
    let search: Bool
    let close: () -> Void
    @FocusState private var focused: Bool

    private func run(_ item:ChatAction) {
        guard item.enabled else { return }
        if search { ActionChoices.remember(item) }
        close()
        item.perform()
    }

    var body: some View {
        let items = choices.items
        let index = choices.index
        VStack(alignment:.leading,spacing:2) {
            if search {
                HStack {
                    Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search actions or chats",text:$choices.query).textFieldStyle(.plain)
                        .focused($focused).onAppear { focused = true }
                        .task { await choices.discoverAgents() }
                        .task(id:choices.query) { await choices.lookup() }
                        .onSubmit {
                            let matches = choices.items
                            if matches.indices.contains(choices.index) { run(matches[choices.index]) }
                        }
                    Text("⌘K").interfaceFont(.caption).foregroundStyle(.secondary)
                }.padding(9)
                Divider()
            }
            let rows = Group {
                if items.isEmpty { Text("No matching actions").foregroundStyle(.secondary).padding(10) }
                ForEach(items.indices,id:\.self) { i in
                    let item = items[i]
                    Button(role:item.destructive ? .destructive : nil) { run(item) } label: {
                        HStack {
                            Label(item.name,systemImage:item.icon).lineLimit(1)
                            Spacer()
                            if item.checked { Image(systemName:"checkmark").foregroundStyle(.secondary) }
                            if search && index == i { Image(systemName:"return").interfaceFont(.caption) }
                        }
                    }.buttonStyle(ActionRowStyle(highlighted:search ? index == i : nil))
                        .onHover { inside in
                            if search, inside, choices.index != i { choices.index = i }
                        }
                        .accessibilityAddTraits(item.checked ? .isSelected : [])
                        .disabled(!item.enabled).id(i)
                }
            }
            if search {
                ScrollViewReader { proxy in
                    ScrollView { LazyVStack(alignment:.leading,spacing:2) { rows } }.frame(height:260)
                        .onChange(of:index) { proxy.scrollTo(index) }
                        .onChange(of:choices.query) { proxy.scrollTo(0,anchor:.top) }
                }
            } else { VStack(alignment:.leading,spacing:2) { rows } }
        }.padding(6).frame(width:search ? 324 : 242)
    }
}

struct ActionRowStyle: ButtonStyle {
  var highlighted: Bool? = nil
  func makeBody(configuration: Configuration) -> some View {
    Row(configuration: configuration, highlighted:highlighted)
  }
  private struct Row: View {
    let configuration: ButtonStyle.Configuration
    let highlighted: Bool?
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false
    var body: some View {
      let selected = enabled && ((highlighted ?? hovering) || configuration.isPressed)
      configuration.label
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 9).padding(.vertical, 5)
        .foregroundStyle(
          selected ? Color.white : configuration.role == .destructive ? Color.red : Color.primary
        )
        .background(selected ? Color.accentColor : .clear, in: .rect(cornerRadius: 7))
        .contentShape(Rectangle()).opacity(enabled ? 1 : 0.45)
        .onHover { if highlighted == nil { hovering = $0 } }
    }
  }
}

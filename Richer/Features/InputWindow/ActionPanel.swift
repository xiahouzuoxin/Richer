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
  private var spaceObserver: NSObjectProtocol?
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }

  static func toggle<Content: View>(
    at view: NSView, status: Bool = false,
    @ViewBuilder content: (_ close: @escaping () -> Void) -> Content
  ) {
    let same = active?.anchor === view
    active?.dismiss()
    guard !same, let owner = view.window else { return }
    let rect = owner.convertToScreen(view.convert(view.bounds, to: nil))
    let point = status ? NSEvent.mouseLocation : NSPoint(x: rect.midX, y: rect.midY)
    guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? owner.screen
    else { return }
    let panel = ActionPanel(
      contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered, defer: false)
    panel.anchor = view
    panel.previousKey = NSApp.keyWindow
    panel.isReleasedWhenClosed = false
    panel.hidesOnDeactivate = false
    panel.hasShadow = true
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.animationBehavior = .none
    panel.collectionBehavior = [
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
    panel.orderFrontRegardless()
    panel.makeKey()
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
        if event.keyCode == 53 {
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
    ) { [weak self] _ in MainActor.assumeIsolated { self?.dismiss() } }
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

struct ActionButton<Content: View>: View {
  @ViewBuilder let content: (_ close: @escaping () -> Void) -> Content
  @State private var anchor = Anchor()
  private final class Anchor { weak var view: NSView? }
  private struct Location: NSViewRepresentable {
    let anchor: Anchor
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) { anchor.view = view }
  }
  var body: some View {
    Button {
      guard let view = anchor.view else { return }
      ActionPanel.toggle(at: view) { close in
        VStack(alignment: .leading, spacing: 2) { content(close) }
          .buttonStyle(ActionRowStyle()).padding(6).frame(width: 238)
      }
    } label: {
      Image(systemName: "ellipsis.circle").font(.system(size: 14, weight: .medium))
        .foregroundStyle(.secondary).frame(width: 26, height: 26).contentShape(Rectangle())
    }.buttonStyle(.plain).background(Location(anchor: anchor))
      .help("More actions").accessibilityLabel("More actions")
  }
}

struct ActionRowStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    Row(configuration: configuration)
  }
  private struct Row: View {
    let configuration: ButtonStyle.Configuration
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false
    var body: some View {
      let selected = enabled && (hovering || configuration.isPressed)
      configuration.label
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 9).padding(.vertical, 5)
        .foregroundStyle(
          selected ? Color.white : configuration.role == .destructive ? Color.red : Color.primary
        )
        .background(selected ? Color.accentColor : .clear, in: .rect(cornerRadius: 7))
        .contentShape(Rectangle()).opacity(enabled ? 1 : 0.45)
        .onHover { hovering = $0 }
    }
  }
}

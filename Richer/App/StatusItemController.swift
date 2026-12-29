import SwiftData
import SwiftUI

@MainActor
final class StatusItemController: NSObject {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let coordinator: Coordinator
    private let container: ModelContainer
    init(coordinator: Coordinator, container: ModelContainer) {
        self.coordinator = coordinator
        self.container = container
        super.init()
        guard let button = item.button else { return }
        button.image = NSImage(named: "MenuBarIcon")
        button.image?.isTemplate = true
        button.setAccessibilityLabel("Richer")
        coordinator.attentionChanged = { [weak self] in
            guard let self, let button = self.item.button else { return }
            let waiting = self.coordinator.liveSessions.contains(where: \.awaitingApproval)
            button.image = waiting ? NSImage(systemSymbolName:"hand.raised.fill", accessibilityDescription:String(localized:"Needs approval")) : NSImage(named:"MenuBarIcon")
            button.image?.isTemplate = true
            button.toolTip = waiting ? String(localized:"Richer needs approval") : "Richer"
        }
        button.target = self
        button.action = #selector(toggle)
        let target = StatusDropTarget(frame: button.bounds)
        target.autoresizingMask = [.width, .height]
        target.registerForDraggedTypes([.fileURL, .png, .tiff])
        target.click = { [weak self] in self?.toggle() }
        target.reveal = { [weak coordinator] in coordinator?.openInputWindow() }
        target.receive = { [weak coordinator] in coordinator?.attach($0) }
        button.addSubview(target)
    }

    @objc private func toggle() {
        guard let button = item.button else { return }
        // Native menu tracking works in the frontmost Space without stealing
        // the selection from the app underneath the status item.
        let menu = NSMenu()
        menu.autoenablesItems = false
        let row = NSMenuItem()
        let content = NSHostingView(rootView:
            MenuBarContent(closeMenu: { [weak menu] in menu?.cancelTracking() })
                .environment(coordinator).modelContainer(container))
        content.setFrameSize(content.fittingSize)
        row.view = content
        menu.addItem(row)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.isFlipped ? button.bounds.height : 0), in: button)
    }
}

private final class StatusDropTarget: NSView {
    var click: (() -> Void)?
    var reveal: (() -> Void)?
    var receive: (([Material]) -> Void)?
    private var hover: Task<Void, Never>?

    override func mouseDown(with event: NSEvent) { click?() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        hover?.cancel()
        hover = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            if !Task.isCancelled { self?.reveal?() }
        }
        return .copy
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { hover?.cancel() }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        hover?.cancel()
        let items = Material.pasteboard(sender.draggingPasteboard)
        guard !items.isEmpty else { return false }
        receive?(items)
        return true
    }
}

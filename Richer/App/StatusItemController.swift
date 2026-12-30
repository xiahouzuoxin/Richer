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
            let done = self.coordinator.completedInBackground != nil
            let normal = done ? NSImage(systemSymbolName:"checkmark.circle",accessibilityDescription:"Task completed") : NSImage(named:"MenuBarIcon")
            button.image = waiting ? NSImage(systemSymbolName:"hand.raised.fill", accessibilityDescription:String(localized:"Needs approval")) : normal
            button.image?.isTemplate = true
            button.toolTip = waiting ? String(localized:"Richer needs approval") : (done ? String(localized:"Task completed · Resume last task") : "Richer")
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
        ActionPanel.toggle(at: button, status: true) { close in
            MenuBarContent(closeMenu: close)
                .environment(coordinator).modelContainer(container)
        }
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

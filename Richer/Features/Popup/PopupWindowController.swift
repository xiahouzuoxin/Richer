import AppKit
import SwiftData
import SwiftUI

@MainActor
final class PopupWindowController {
    private var panel: PopupPanel?
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private var keyMonitor: Any?

    func show(viewModel: PopupViewModel, at point: NSPoint, modelContainer: ModelContainer) {
        NSLog("[Richer] PopupWindowController.show entered")
        dismiss()

        let view = PopupView(viewModel: viewModel) { [weak self] in
            Task { @MainActor in if self?.panel?.attachedSheet == nil { self?.dismiss() } }
        }
        .modelContainer(modelContainer)

        let hosting = NSHostingView(rootView: view)
        hosting.translatesAutoresizingMaskIntoConstraints = false

        let panelRect = NSRect(x: 0, y: 0, width: 510, height: 342)
        let panel = PopupPanel(contentRect: panelRect, canBecomeKey: true)

        let container = NSView(frame: panelRect)
        container.autoresizingMask = [.width, .height]
        container.addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: container.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        panel.contentMinSize = NSSize(width: 480, height: 320)
        panel.contentView = container

        FloatingPlacement.place(panel,at:point,minimum:panel.minSize)
        panel.orderFrontRegardless()

        self.panel = panel
        installMonitors()
        NSLog("[Richer] popup panel shown at \(panel.frame)")
    }

    func dismiss() {
        removeMonitors()
        panel?.orderOut(nil)
        panel = nil
    }

    private func installMonitors() {
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) {
            [weak self] _ in
            Task { @MainActor in if self?.panel?.attachedSheet == nil { self?.dismiss() } }
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            if event.keyCode == 53, event.window === self?.panel, self?.panel?.attachedSheet == nil {
                Task { @MainActor in if self?.panel?.attachedSheet == nil { self?.dismiss() } }
                return nil
            }
            return event
        }
    }

    private func removeMonitors() {
        [localMonitor, globalMonitor, keyMonitor].forEach { if let m = $0 { NSEvent.removeMonitor(m) } }
        localMonitor = nil
        globalMonitor = nil
        keyMonitor = nil
    }
}

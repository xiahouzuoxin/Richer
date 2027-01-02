import AppKit
import SwiftData
import SwiftUI

@MainActor
final class PopupWindowController {
    private var panel: PopupPanel?
    private var globalMonitor: Any?
    private var keyMonitor: Any?

    func show(viewModel: PopupViewModel, at point: NSPoint, modelContainer: ModelContainer) {
        dismiss()

        let view = PopupView(viewModel: viewModel) { [weak self] in
            Task { @MainActor in if self?.panel?.attachedSheet == nil { self?.dismiss() } }
        }
        .modelContainer(modelContainer)

        let hosting = NSHostingView(rootView: view)
        hosting.translatesAutoresizingMaskIntoConstraints = false

        let panelRect = NSRect(x: 0, y: 0, width: 510, height: 342)
        let panel = PopupPanel(contentRect: panelRect, kind: .popup)

        panel.contentMinSize = NSSize(width: 480, height: 320)
        panel.host(hosting)

        FloatingPlacement.place(panel,at:point,minimum:panel.minSize)
        panel.orderFrontRegardless()

        self.panel = panel
        installMonitors()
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
        [globalMonitor, keyMonitor].forEach { if let m = $0 { NSEvent.removeMonitor(m) } }
        globalMonitor = nil
        keyMonitor = nil
    }
}

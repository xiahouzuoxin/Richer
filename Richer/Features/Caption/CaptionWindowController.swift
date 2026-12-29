import AppKit
import SwiftUI

@MainActor
final class CaptionWindowController {
    var startedByAgent = false
    private var panel: CaptionPanel?
    private(set) var viewModel: CaptionViewModel?
    private var keyMonitor: Any?

    /// Toggle: if the bar is already up, close it. Otherwise show.
    func show(coordinator: Coordinator, startImmediately: Bool = true) {
        if panel != nil {
            close()
            return
        }
        prepare(coordinator:coordinator,startImmediately:startImmediately)
        panel?.orderFrontRegardless()
        installKeyMonitor()
    }

    func prepare(coordinator: Coordinator, startImmediately: Bool) {
        guard panel == nil else { return }
        let vm = CaptionViewModel(startImmediately:startImmediately)
        self.viewModel = vm

        let view = CaptionView(
            viewModel: vm,
            onCopy: { [weak self] in
                guard let text = self?.viewModel?.displayText, !text.isEmpty else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            },
            onSendToInput: { [weak coordinator, weak self] in
                guard let text = self?.viewModel?.displayText, !text.isEmpty else { return }
                coordinator?.openInputWindow(prefilledText: text)
            },
            onClose: { [weak self] in
                self?.close()
            }
        )

        let hosting = NSHostingView(rootView: view)
        hosting.translatesAutoresizingMaskIntoConstraints = false

        let width = min(660, (NSScreen.main?.visibleFrame.width ?? 700) - 36)
        let panelRect = NSRect(x: 0, y: 0, width: width, height: 148)
        let panel = CaptionPanel(contentRect: panelRect)

        let container = NSView(frame: panelRect)
        container.autoresizingMask = [.width, .height]
        container.addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: container.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        panel.contentView = container

        // Position: bottom-center of the screen the cursor is currently on, with a
        // generous bottom margin so it doesn't collide with the Dock.
        let origin = bottomCenter(for: panel.frame.size)
        panel.setFrameOrigin(origin)
        self.panel = panel
    }

    func close() {
        startedByAgent = false
        viewModel?.tearDown()
        viewModel = nil
        removeKeyMonitor()
        panel?.orderOut(nil)
        panel = nil
    }

    // MARK: - Internal

    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            if event.keyCode == 53, event.window === self?.panel {  // Escape
                Task { @MainActor in self?.close() }
                return nil
            }
            return event
        }
    }

    private func removeKeyMonitor() {
        if let m = keyMonitor {
            NSEvent.removeMonitor(m)
            keyMonitor = nil
        }
    }

    private func bottomCenter(for size: NSSize) -> NSPoint {
        let screen =
            NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else {
            return NSPoint(x: 100, y: 100)
        }
        let x = visible.minX + (visible.width - size.width) / 2
        let y = visible.minY + 80  // sit above the Dock
        return NSPoint(x: x, y: y)
    }
}

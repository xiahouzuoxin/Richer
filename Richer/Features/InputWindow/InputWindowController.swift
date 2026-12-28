import SwiftData
import SwiftUI

@MainActor
final class InputWindowController: NSObject, NSWindowDelegate {
    private var panel: InputPanel?
    private(set) var viewModel: InputViewModel?
    private var globalMonitor: Any?
    private var isPinned: Bool = false

    func show(viewModel: InputViewModel, modelContainer: ModelContainer, onOpenHistory: @escaping @MainActor () -> Void)
    {
        NSLog("[Richer] InputWindowController.show entered")
        // A regular app (including one with the Dock icon enabled) cannot host
        // this overlay's text-input UI reliably in another app's full-screen Space.
        // Temporarily act as a utility; restore the Dock preference on dismissal.
        NSApp.setActivationPolicy(.accessory)

        if let existing = panel {
            if existing.isVisible && existing.isKeyWindow { return }
            NSLog("[Richer] reusing existing input panel")
            existing.setFrameOrigin(originNearMouse(for: existing.frame.size))
            existing.presentForTextInput()
            installOutsideMonitorIfNeeded()
            return
        }
        let onPinChanged: (Bool) -> Void = { [weak self] pinned in
            guard let self else { return }
            self.isPinned = pinned
            self.panel?.level = InputPanel.presentationLevel
        }
        viewModel.hide = { [weak self] in self?.minimize() }
        viewModel.resize = { [weak self] height in
            guard let panel = self?.panel else { return }
            var frame = panel.frame
            let screen = panel.screen?.visibleFrame ?? .zero
            let top = frame.maxY
            frame.size.height = min(height, max(220, screen.height * 0.7))
            frame.origin.y = max(screen.minY, top - frame.height)
            panel.setFrame(frame, display: true)
        }
        let view = InputView(
            viewModel: viewModel,
            onClose: { [weak self] in
                Task { @MainActor in self?.close() }
            },
            onPinChanged: onPinChanged,
            onOpenHistory: onOpenHistory
        )
        .modelContainer(modelContainer)

        let hosting = NSHostingView(rootView: view)
        let panel = InputPanel(contentRect: NSRect(x: 0, y: 0, width: 680, height: 212))
        panel.delegate = self
        panel.titleVisibility = .hidden
        panel.title = "Richer"
        panel.contentView = hosting
        panel.setFrameOrigin(originNearMouse(for: panel.frame.size))
        self.panel = panel
        self.viewModel = viewModel
        panel.presentForTextInput()
        installOutsideMonitorIfNeeded()
        NSLog("[Richer] input panel shown at \(panel.frame)")
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        close()
        return false
    }

    /// Full close: tear the panel down and let next show() create a fresh one.
    func close() {
        guard panel != nil else { return }
        removeOutsideMonitor()
        isPinned = false
        viewModel?.cancelAll()
        viewModel?.session.stop()
        viewModel?.session.materials.clear()
        viewModel?.stopDictation()
        panel?.orderOut(nil)
        panel = nil
        viewModel = nil
        restoreActivationPolicy()
    }

    /// Hide without destroying: next show() reuses the panel and preserves all state
    /// (typed text, expanded cards, streamed results).
    func minimize() {
        guard let panel else { return }
        removeOutsideMonitor()
        viewModel?.stopDictation()
        panel.orderOut(nil)
        restoreActivationPolicy()
    }

    private func restoreActivationPolicy() {
        let showDockIcon = UserDefaults.standard.bool(forKey: "richer.showDockIcon")
        NSApp.setActivationPolicy(showDockIcon ? .regular : .accessory)
    }

    private func installOutsideMonitorIfNeeded() {
        guard globalMonitor == nil else { return }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) {
            [weak self] _ in
            Task { @MainActor in
                guard let self, !self.isPinned, self.panel?.attachedSheet == nil else { return }
                // Candidate selection belongs to the input session even though
                // the IME's candidate window is owned by another process.
                if let editor = self.panel?.firstResponder as? NSTextView,
                    editor.hasMarkedText()
                {
                    return
                }
                // Finder drags begin with a mouse-down outside the panel.
                while NSEvent.pressedMouseButtons != 0 {
                    try? await Task.sleep(for: .milliseconds(35))
                }
                guard self.globalMonitor != nil, self.panel?.attachedSheet == nil,
                    self.panel?.frame.contains(NSEvent.mouseLocation) != true,
                    !self.isPinned
                else { return }
                self.minimize()
            }
        }
    }

    private func removeOutsideMonitor() {
        if let m = globalMonitor { NSEvent.removeMonitor(m) }
        globalMonitor = nil
    }

    private func originNearMouse(for size: NSSize) -> NSPoint {
        let point = NSEvent.mouseLocation
        let screen =
            NSScreen.screens.first(where: { $0.frame.contains(point) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else {
            return NSPoint(x: point.x + 16, y: point.y - size.height - 16)
        }

        return NSPoint(
            x: visible.midX - size.width / 2,
            y: visible.minY + max(0, (visible.height - size.height) * 0.62))
    }
}

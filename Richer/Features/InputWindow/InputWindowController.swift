import SwiftData
import SwiftUI

@MainActor
final class InputWindowController: NSObject, NSWindowDelegate {
    private(set) var panel: InputPanel?
    private(set) var viewModel: InputViewModel?
    private var relief: Task<Void,Never>?
    private var retirement: Task<Void, Never>?
    private var globalMonitor: Any?
    private var isPinned: Bool = false
    var onCloseTasks: () -> Void = {}

    func show(viewModel: InputViewModel, modelContainer: ModelContainer, onOpenHistory: @escaping @MainActor () -> Void)
    {
        // A regular app (including one with the Dock icon enabled) cannot host
        // this overlay's text-input UI reliably in another app's full-screen Space.
        // Temporarily act as a utility; restore the Dock preference on dismissal.
        if NSApp.activationPolicy() != .accessory { NSApp.setActivationPolicy(.accessory) }

        prepare(viewModel: viewModel, modelContainer: modelContainer, onOpenHistory: onOpenHistory)
        guard let panel else { return }
        if panel.isVisible && panel.isKeyWindow {
            panel.focusEditor()
            return
        }
        let origin = originNearMouse(for: panel.frame.size)
        if panel.frame.origin != origin { panel.setFrameOrigin(origin) }
        panel.presentForTextInput()
        installOutsideMonitorIfNeeded()
    }

    func prepare(
        viewModel: InputViewModel, modelContainer: ModelContainer,
        onOpenHistory: @escaping @MainActor () -> Void
    ) {
        retirement?.cancel()
        retirement = nil
        relief?.cancel()
        relief = nil
        if panel != nil && self.viewModel === viewModel { return }
        self.viewModel?.resize = { _ in }
        self.viewModel?.hide = {}
        viewModel.pinned = isPinned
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
            if frame != panel.frame { panel.setFrame(frame, display: true) }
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
        let panel = self.panel ?? InputPanel(contentRect: NSRect(x: 0, y: 0, width: 660, height: 170))
        panel.initialFirstResponder = nil
        panel.makeFirstResponder(nil)
        hosting.frame = NSRect(origin: .zero, size: panel.frame.size)
        panel.delegate = self
        panel.titleVisibility = .hidden
        panel.title = "Richer"
        hosting.sizingOptions = []
        panel.minSize = NSSize(width: 560, height: 170)
        panel.contentView = hosting
        self.panel = panel
        self.viewModel = viewModel
        hosting.layoutSubtreeIfNeeded()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        close()
        return false
    }

    /// Full close: tear the panel down and let next show() create a fresh one.
    func close() {
        retirement?.cancel()
        retirement = nil
        guard panel != nil || viewModel != nil else { return }
        removeOutsideMonitor()
        onCloseTasks()
        isPinned = false
        viewModel?.cancelAll()
        viewModel?.session.stop()
        viewModel?.session.materials.clear()
        viewModel?.stopDictation()
        releasePanel()
        viewModel = nil
        restoreActivationPolicy()
    }

    private func releasePanel() {
        panel?.delegate = nil
        panel?.initialFirstResponder = nil
        panel?.makeFirstResponder(nil)
        panel?.close()
        panel?.contentView = nil
        panel = nil
        // Let AppKit finish releasing backing stores before returning idle heap pages.
        relief?.cancel()
        relief = Task.detached(priority:.utility) {
            do { try await Task.sleep(for:.milliseconds(300)) } catch { return }
            _ = malloc_zone_pressure_relief(nil, 0)
        }
    }

    /// Keep short hides instant, then release the presentation, never the draft.
    func minimize() {
        guard let panel else { return }
        removeOutsideMonitor()
        viewModel?.stopDictation()
        panel.orderOut(nil)
        restoreActivationPolicy()
        retirement?.cancel()
        retirement = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                guard let self, let panel = self.panel, !panel.isVisible, let vm = self.viewModel else { return }
                guard panel.attachedSheet == nil, !vm.session.running, !vm.isRecording,
                      !vm.comparisons.values.contains(where: { $0.isStreaming }) else { continue }
                self.releasePanel()
                return
            }
        }
    }

    private func restoreActivationPolicy() {
        let showDockIcon = UserDefaults.standard.bool(forKey: "richer.showDockIcon")
        let desired: NSApplication.ActivationPolicy = showDockIcon ? .regular : .accessory
        if NSApp.activationPolicy() != desired { NSApp.setActivationPolicy(desired) }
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

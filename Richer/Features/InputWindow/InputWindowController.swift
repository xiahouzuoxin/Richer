import SwiftData
import SwiftUI
import Observation

@MainActor @Observable final class SidebarState {
    var searchRequest = 0
    var selected: UUID?
}

final class ChatWindow: NSWindow, ChatEditorWindow {
    weak var owner: InputWindowController?
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let key = event.charactersIgnoringModifiers?.lowercased()
        if attachedSheet == nil {
            if flags == .command && key == "n" { owner?.viewModel?.newTask?(); return true }
            if flags == .command && key == "w" { performClose(nil); return true }
            if flags == .command && key == "m" { miniaturize(nil); return true }
            if flags == [.command,.shift] && key == "s" { owner?.toggleSidebar(); return true }
            if flags == [.command,.control] && key == "f" { toggleFullScreen(nil); return true }
        }
        return super.performKeyEquivalent(with:event)
    }
}

@MainActor
final class InputWindowController: NSObject, NSWindowDelegate {
    private(set) var panel: InputPanel?
    private(set) var window: ChatWindow?
    weak var coordinator: Coordinator?
    private var sidebar: NSView?
    private var workspace: NSStackView?
    let browser = SidebarState()
    private var wantsPanel = false
    private var floatingSize = NSSize(width: 660, height: 170)
    private var host: NSView?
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
        prepare(viewModel: viewModel, modelContainer: modelContainer, onOpenHistory: onOpenHistory)
        present()
    }

    private func present() {
        if let window {
            if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
            if window.isMiniaturized { window.deminiaturize(nil) }
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            if let editor = window.initialFirstResponder { window.makeFirstResponder(editor) }
            return
        }
        if NSApp.activationPolicy() != .accessory { NSApp.setActivationPolicy(.accessory) }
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
        if host != nil && self.viewModel === viewModel {
            browser.selected = viewModel.session.chat.id
            return
        }
        viewModel.standard = window != nil
        viewModel.switchWindow = { [weak self] in self?.toggleMode() }
        viewModel.toggleSidebar = { [weak self] in self?.toggleSidebar() }
        browser.selected = viewModel.session.chat.id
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
            guard let self else { return }
            self.floatingSize.height = height
            guard let panel = self.panel else { return }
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
                Task { @MainActor in self?.dismiss() }
            },
            onPinChanged: onPinChanged,
            onOpenHistory: onOpenHistory
        )
        .modelContainer(modelContainer)

        let hosting = NSHostingView(rootView: view)
        hosting.sizingOptions = []
        self.viewModel = viewModel
        if let workspace, let window {
            window.makeFirstResponder(nil)
            window.initialFirstResponder = nil
            if let host { host.removeFromSuperview() }
            host = hosting
            workspace.addArrangedSubview(hosting)
        } else {
            host = hosting
            attachPanel()
        }
        hosting.layoutSubtreeIfNeeded()
    }

    private func attachPanel() {
        guard let host else { return }
        let panel = panel ?? InputPanel(contentRect: NSRect(origin:.zero, size:floatingSize))
        panel.initialFirstResponder = nil
        panel.makeFirstResponder(nil)
        panel.delegate = self
        panel.title = "Richer"
        panel.minSize = NSSize(width: 560, height: 170)
        host.frame = NSRect(origin:.zero, size:panel.frame.size)
        host.translatesAutoresizingMaskIntoConstraints = true
        host.autoresizingMask = [.width,.height]
        panel.contentView = host
        self.panel = panel
    }

    func openBrowser() {
        if window == nil { toggleMode() } else { present() }
        sidebar?.isHidden = false
        browser.searchRequest += 1
    }

    func toggleSidebar() {
        guard let sidebar else { return }
        sidebar.isHidden.toggle()
        if sidebar.isHidden, let editor = window?.initialFirstResponder { window?.makeFirstResponder(editor) }
    }

    func toggleMode(presentPanel: Bool = true) {
        guard let vm = viewModel, let host, let coordinator,
              let container = coordinator.modelContainer,
              panel?.attachedSheet == nil, window?.attachedSheet == nil else { return }
        if let window {
            if window.styleMask.contains(.fullScreen) {
                if !wantsPanel { wantsPanel = true; window.toggleFullScreen(nil) }
                return
            }
            releaseWindow()
            vm.standard = false
            attachPanel()
            if !presentPanel { restoreActivationPolicy(); return }
        } else {
            if let panel { floatingSize = panel.frame.size }
            removeOutsideMonitor()
            retirement?.cancel()
            retirement = nil
            panel?.delegate = nil
            panel?.makeFirstResponder(nil)
            panel?.contentView = nil
            panel?.close()
            panel = nil
            vm.standard = true
            let win = ChatWindow(contentRect: NSRect(x:0,y:0,width:1000,height:720),
                styleMask:[.titled,.closable,.miniaturizable,.resizable], backing:.buffered, defer:false)
            win.owner = self
            win.title = "Richer"
            win.isOpaque = false
            win.backgroundColor = .clear
            win.isReleasedWhenClosed = false
            win.collectionBehavior = [.fullScreenPrimary]
            win.contentMinSize = NSSize(width:810,height:440)
            win.center()
            win.setFrameAutosaveName("RicherWorkspace")
            let list = NSHostingView(rootView: SessionSidebar(state:browser).environment(coordinator).modelContainer(container))
            list.sizingOptions = []
            list.widthAnchor.constraint(equalToConstant:228).isActive = true
            let split = NSStackView(views:[list, host])
            split.orientation = .horizontal
            split.alignment = .height
            split.spacing = 0
            split.distribution = .fill
            host.setContentHuggingPriority(.defaultLow, for:.horizontal)
            win.contentView = split
            workspace = split
            sidebar = list
            window = win
            win.delegate = self
        }
        present()
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        if wantsPanel { wantsPanel = false; toggleMode() }
    }

    func windowDidFailToExitFullScreen(_ window: NSWindow) { wantsPanel = false }

    private func releaseWindow() {
        wantsPanel = false
        window?.delegate = nil
        window?.makeFirstResponder(nil)
        host?.removeFromSuperview()
        window?.close()
        window?.contentView = nil
        window = nil
        workspace = nil
        sidebar = nil
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        DispatchQueue.main.async { [weak self] in self?.dismiss() }
        return false
    }

    private func dismiss() {
        if window != nil {
            releaseWindow()
            viewModel?.standard = false
            viewModel?.stopDictation()
            host = nil
            restoreActivationPolicy()
        } else { close() }
    }

    func close() {
        retirement?.cancel()
        retirement = nil
        removeOutsideMonitor()
        onCloseTasks()
        isPinned = false
        viewModel?.cancelAll()
        viewModel?.session.stop()
        viewModel?.session.materials.clear()
        viewModel?.stopDictation()
        if window != nil { releaseWindow() }
        releasePanel()
        viewModel = nil
        restoreActivationPolicy()
    }

    private func releasePanel() {
        host = nil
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
        if let window { window.orderOut(nil); return }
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
                      !vm.parallelBusy else { continue }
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

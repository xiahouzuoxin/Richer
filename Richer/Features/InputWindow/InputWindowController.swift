import SwiftData
import SwiftUI
import Observation

// AppKit coordinates increase upwards, including on displays above or left of the primary.
enum FloatingPlacement {
    static func frame(at point:NSPoint, size:NSSize, in visible:NSRect) -> NSRect {
        let bounds = visible.insetBy(dx:min(8,visible.width/4),dy:min(8,visible.height/4))
        let width = min(size.width,bounds.width)
        let height = min(size.height,bounds.height)
        let gap:CGFloat = 12
        let x = point.x <= bounds.midX ? point.x + gap : point.x - width - gap
        let y = point.y >= bounds.midY ? point.y - height - gap : point.y + gap
        return NSRect(x:max(bounds.minX,min(x,bounds.maxX-width)),
                      y:max(bounds.minY,min(y,bounds.maxY-height)),width:width,height:height)
    }

    @MainActor static func place(_ panel:NSPanel, at point:NSPoint, minimum:NSSize) {
        guard let screen = NSScreen.screens.first(where:{ $0.frame.contains(point) }) ?? NSScreen.main else { return }
        let rect = frame(at:point,size:panel.frame.size,in:screen.visibleFrame)
        let size = NSSize(width:min(minimum.width,rect.width),height:min(minimum.height,rect.height))
        if panel.minSize != size { panel.minSize = size }
        if panel.frame != rect { panel.setFrame(rect,display:false) }
    }
}

@MainActor @Observable final class SidebarState {
    var searchRequest = 0
    var searchText = ""
    var current: InputViewModel?
    var scheduleSearchRequest = 0
    var scheduled = false
    var selected: UUID? { scheduled ? nil : current?.session.chat.id }
}

// The sidebar owns its separator. No painted divider can outlive the pane.
private final class ChatSplitView: NSSplitView {
    override var dividerColor: NSColor { .windowBackgroundColor }
}

extension NSWindow {
    // AppKit restores saved frames even when the display layout has changed.
    // Avoid moving a window the user intentionally spans across two displays.
    func restoreVisibleFrame() {
        guard !styleMask.contains(.fullScreen), let display = screen ?? NSScreen.main else { return }
        let area = display.visibleFrame
        if NSScreen.screens.filter({ $0.frame.intersects(frame) }).count > 1 { return }
        var rect = frame
        rect.size.width = min(rect.width, area.width)
        rect.size.height = min(rect.height, area.height)
        rect.origin.x = max(area.minX, min(rect.minX, area.maxX - rect.width))
        rect.origin.y = max(area.minY, min(rect.minY, area.maxY - rect.height))
        if frame != rect { setFrame(rect, display: false) }
    }
}

final class ChatWindow: NSWindow, ChatEditorWindow {
    convenience init(contentRect: NSRect) {
        self.init(contentRect: contentRect, styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                  backing: .buffered, defer: false)
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        titlebarSeparatorStyle = .none
        AppAppearance.applySolidBackground(to: self)
    }

    // Match the center of the system controls without repositioning AppKit buttons.
    lazy var toolbarInset: CGFloat = {
        guard let button = standardWindowButton(.zoomButton), button.window === self else { return 3 }
        let center = frame.height - button.convert(button.bounds, to: nil).midY
        return max(0, center - InputView.toolbarHeight / 2)
    }()

    weak var owner: InputWindowController?
    weak var commandAnchor: CommandAnchor?
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let key = event.charactersIgnoringModifiers?.lowercased()
        if attachedSheet == nil {
            if flags == .command, key == "f", let browser = owner?.browser, browser.scheduled,
               (firstResponder as? NSTextView)?.hasMarkedText() != true {
                browser.scheduleSearchRequest += 1
                return true
            }
            if ChatZoom.handle(event, in: self) || commandAnchor?.handle(event) == true { return true }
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
final class InputWindowController: NSObject, NSWindowDelegate, NSSplitViewDelegate {
    private(set) var panel: InputPanel?
    // At most one empty shell. Never pool a hosting view, responder or its undo history.
    private var retiredPanel: InputPanel?
    private(set) var window: ChatWindow?
    weak var coordinator: Coordinator?
    private var sidebar: NSView?
    private var workspace: NSSplitView?
    private static let workspaceFrame = "RicherWorkspace"
    private var savedFrame: NSRect?
    private var changingSpace = false
    private static let widthKey = "richer.chatSidebarWidth"
    private var sidebarWidth: CGFloat = {
        let saved = UserDefaults.standard.double(forKey: InputWindowController.widthKey)
        return saved > 0 ? saved : 228
    }()
    let browser = SidebarState()
    private var afterFullScreen: (() -> Void)?
    private var placement: (point:NSPoint, frame:NSRect)?
    private static let initialPanelSize = NSSize(width:660,height:170)
    private var floatingSize = InputWindowController.initialPanelSize
    private var floatingChat: UUID?

    // Window reuse and conversation reuse are independent. Reset both axes
    // before presentation, even when SwiftUI reuses an unchanged editor.
    private func preparePanelSize(for vm:InputViewModel) {
        let chat = vm.session.chat
        guard floatingChat != chat.id else { return }
        floatingChat = chat.id
        guard chat.turns.isEmpty, chat.pending == nil, !vm.executing else { return }
        floatingSize = Self.initialPanelSize
        guard let shell = panel ?? retiredPanel, shell.frame.size != floatingSize else { return }
        var rect = shell.frame
        rect.origin.y = rect.maxY - floatingSize.height
        rect.size = floatingSize
        if let anchor = placement, shell.frame == anchor.frame, let screen = shell.screen {
            rect = FloatingPlacement.frame(at:anchor.point,size:floatingSize,in:screen.visibleFrame)
            placement = (anchor.point,rect)
        }
        shell.setFrame(rect,display:shell.isVisible)
    }
    // Sample only on departure. No wheel listener or per-frame preferences.
    private var positions: [(id: UUID, fraction: CGFloat)] = []
    private func transcript(in view:NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView, let document = scroll.documentView,
           !(document is NSTextView), document.frame.height > scroll.contentSize.height + 48 {
            return scroll
        }
        for child in view.subviews {
            if let found = transcript(in:child) { return found }
        }
        return nil
    }
    private func rememberPosition() {
        guard let host, let vm = viewModel, vm.standard, !vm.session.chat.turns.isEmpty else { return }
        let id = vm.session.chat.id
        positions.removeAll { $0.id == id }
        guard let scroll = transcript(in:host), let doc = scroll.documentView else { return }
        let maximum = doc.frame.height - scroll.contentSize.height
        let offset = scroll.contentView.bounds.minY
        guard maximum > 0, offset >= 0, maximum - offset > 48 else { return }
        if positions.count >= 32 { positions.removeFirst() }
        positions.append((id,offset / maximum))
    }
    private func restorePosition(_ vm:InputViewModel) {
        guard let position = positions.last(where:{ $0.id == vm.session.chat.id }) else { return }
        DispatchQueue.main.async { [weak self, weak vm] in
            guard let self, let vm, self.viewModel === vm, vm.session.chat.id == position.id,
                  !vm.session.finding, let host = self.host, let scroll = self.transcript(in:host),
                  let doc = scroll.documentView else { return }
            let offset = position.fraction * (doc.frame.height - scroll.contentSize.height)
            scroll.contentView.scroll(to:NSPoint(x:0,y:offset))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }

    private var host: NSView?
    var viewModel: InputViewModel? { browser.current }
    private var relief: Task<Void,Never>?
    private var retirement: Task<Void, Never>?
    private var globalMonitor: Any?
    private var isPinned: Bool = false
    var onCloseTasks: () -> Void = {}

    func show(viewModel: InputViewModel, modelContainer: ModelContainer, updateDetail: Bool = false, onOpenHistory: @escaping @MainActor () -> Void)
    {
        // A regular app (including one with the Dock icon enabled) cannot host
        // this overlay's text-input UI reliably in another app's full-screen Space.
        // Temporarily act as a utility; restore the Dock preference on dismissal.
        let editing = window?.firstResponder is RicherInputTextView
        prepare(viewModel: viewModel, modelContainer: modelContainer, onOpenHistory: onOpenHistory)
        if !updateDetail || window == nil { present() }
        else if editing, let window, window.isKeyWindow, let editor = window.initialFirstResponder {
            window.makeFirstResponder(editor)
        }
    }

    private func present() {
        viewModel?.session.presentationHidden = false
        if let window {
            if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
            if window.isMiniaturized { window.deminiaturize(nil) }
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            if let editor = window.initialFirstResponder { window.makeFirstResponder(editor) }
            return
        }
        if !UserDefaults.standard.bool(forKey:"richer.showDockIcon"), NSApp.activationPolicy() != .accessory {
            NSApp.setActivationPolicy(.accessory)
        }
        guard let panel else { return }
        if panel.isVisible && panel.isKeyWindow {
            panel.focusEditor()
            return
        }
        let point = NSEvent.mouseLocation
        FloatingPlacement.place(panel,at:point,minimum:NSSize(width:560,height:170))
        placement = (point,panel.frame)
        panel.presentForTextInput()
        installOutsideMonitorIfNeeded()
    }

    func prepare(
        viewModel: InputViewModel, modelContainer: ModelContainer, openingStandard: Bool = false,
        onOpenHistory: @escaping @MainActor () -> Void
    ) {
        retirement?.cancel()
        retirement = nil
        relief?.cancel()
        relief = nil
        browser.scheduled = false
        viewModel.session.presentationHidden = false
        if host != nil && self.viewModel === viewModel {
            if panel != nil { preparePanelSize(for:viewModel) }
            return
        }
        if let previous = self.viewModel, previous !== viewModel {
            previous.session.presentationHidden = true
            previous.discardPresentationCache()
        }
        rememberPosition()
        viewModel.standard = openingStandard || window != nil
        viewModel.switchWindow = { [weak self] in self?.toggleMode() }
        viewModel.toggleSidebar = { [weak self] in self?.toggleSidebar() }
        self.viewModel?.resize = { _ in }
        self.viewModel?.hide = {}
        viewModel.pinned = isPinned
        let onPinChanged: (Bool) -> Void = { [weak self] pinned in
            guard let self else { return }
            self.isPinned = pinned
        }
        viewModel.hide = { [weak self] in
            if let window = self?.window { window.performClose(nil) }
            else { self?.minimize() }
        }
        viewModel.resize = { [weak self] height in
            guard let self else { return }
            let target = max(Self.initialPanelSize.height, height)
            self.floatingSize.height = target
            guard let panel = self.panel, panel.frame.height != target else { return }
            guard let screen = panel.screen?.visibleFrame else { return }
            var frame = panel.frame
            let top = frame.maxY
            frame.size.height = min(target,max(220,screen.height * 0.7),screen.height)
            if let anchor = self.placement, anchor.frame == panel.frame {
                frame = FloatingPlacement.frame(at:anchor.point,size:frame.size,in:screen)
                if frame != panel.frame { panel.setFrame(frame,display:true) }
                self.placement = (anchor.point,panel.frame)
            } else {
                // Respect manual moves and resizes until the next presentation.
                self.placement = nil
                frame.origin.y = max(screen.minY,min(top,screen.maxY) - frame.height)
                if frame != panel.frame { panel.setFrame(frame,display:true) }
            }
        }
        let view = InputView(
            viewModel: viewModel,
            onPinChanged: onPinChanged,
            onOpenHistory: onOpenHistory
        )
        .modelContainer(modelContainer)

        let hosting = NSHostingView(rootView: view)
        hosting.sizingOptions = []
        if let window { viewModel.toolbarInset = window.toolbarInset }
        viewModel.sidebarHidden = workspace != nil && sidebar?.superview == nil
        browser.current = viewModel
        if let workspace, let window {
            // A sidebar selection replaces only the detail. Never resign the
            // list or its search field when asynchronous restoration finishes.
            if let old = host, let responder = window.firstResponder as? NSView,
               responder === old || responder.isDescendant(of:old) {
                window.makeFirstResponder(nil)
            }
            window.initialFirstResponder = nil
            // Replacing a detail normally leaves the split unchanged. Avoid
            // proposing full-window width to SwiftUI before the sidebar inset.
            hosting.frame = host?.frame ?? workspace.bounds
            host?.removeFromSuperview()
            host = hosting
            workspace.addSubview(hosting)
            layoutPanes(workspace)
        } else {
            host = hosting
            // Reopening a standard window needs just one layout at the final
            // width. showStandard attaches this host before presenting it.
            if openingStandard { return }
            attachPanel()
        }
        // Coalesce detail replacements with AppKit's layout pass. Restoring
        // an existing scroll anchor still requires a laid-out document.
        if !viewModel.standard || positions.contains(where:{ $0.id == viewModel.session.chat.id }) {
            hosting.layoutSubtreeIfNeeded()
            if viewModel.standard { restorePosition(viewModel) }
        }
    }

    private func attachPanel() {
        guard let host, let viewModel else { return }
        preparePanelSize(for:viewModel)
        let panel = panel ?? retiredPanel ?? InputPanel(contentRect: NSRect(origin:.zero, size:floatingSize))
        retiredPanel = nil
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

    func showStandard(search: Bool, query: String = "") {
        viewModel?.session.presentationHidden = false
        afterFullScreen = nil
        if window == nil { toggleMode() } else { present() }
        guard search, window != nil else { return }
        browser.scheduled = false
        if sidebar?.superview == nil { toggleSidebar() }
        browser.searchText = query
        browser.searchRequest += 1
    }

    func toggleSidebar() {
        guard let sidebar, let workspace else { return }
        if sidebar.superview == nil {
            workspace.addSubview(sidebar, positioned:.below, relativeTo:host)
        } else {
            if let editor = window?.initialFirstResponder { window?.makeFirstResponder(editor) }
            sidebar.removeFromSuperview()
        }
        viewModel?.sidebarHidden = sidebar.superview == nil
        layoutPanes(workspace)
        workspace.needsDisplay = true
        workspace.window?.invalidateCursorRects(for:workspace)
    }

    private func maximumSidebar(_ split: NSSplitView) -> CGFloat {
        max(190, min(440, split.bounds.width - 580 - split.dividerThickness))
    }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat,
                   ofSubviewAt dividerIndex: Int) -> CGFloat { 190 }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat,
                   ofSubviewAt dividerIndex: Int) -> CGFloat { maximumSidebar(splitView) }

    func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) {
        layoutPanes(splitView)
    }

    private func layoutPanes(_ split: NSSplitView) {
        guard let sidebar, let host, host.superview === split else { return }
        var frame = split.bounds
        if sidebar.superview === split {
            let width = min(maximumSidebar(split), max(190, sidebarWidth))
            let listFrame = NSRect(x:0,y:0,width:width,height:frame.height)
            if sidebar.frame != listFrame { sidebar.frame = listFrame }
            frame.origin.x = width + split.dividerThickness
            frame.size.width = max(0, frame.width - frame.origin.x)
        }
        if host.frame != frame { host.frame = frame }
    }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        guard let split = workspace, let sidebar, sidebar.superview === split,
              split === notification.object as? NSSplitView, !split.inLiveResize,
              sidebar.frame.width >= 190, sidebar.frame.width <= maximumSidebar(split) else { return }
        sidebarWidth = sidebar.frame.width
    }

    func prepareFloating(_ action: @escaping () -> Void) {
        guard window?.attachedSheet == nil, panel?.attachedSheet == nil else { return }
        if let window, window.styleMask.contains(.fullScreen) {
            exitFullScreen(window) { [weak self] in self?.prepareFloating(action) }
            return
        }
        if window != nil { toggleMode(presentPanel: false) }
        if window == nil { action() }
    }

    private func exitFullScreen(_ window: NSWindow, then action: @escaping () -> Void) {
        let exiting = afterFullScreen != nil
        afterFullScreen = action
        if !exiting { window.toggleFullScreen(nil) }
    }

    func toggleMode(presentPanel: Bool = true) {
        guard let vm = viewModel, host != nil, coordinator?.modelContainer != nil,
              panel?.attachedSheet == nil, window?.attachedSheet == nil else { return }
        if let window {
            if window.styleMask.contains(.fullScreen) {
                exitFullScreen(window) { [weak self] in self?.toggleMode() }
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
            // Release nonactivating panel key focus before switching the app
            // to regular mode, including the text input session it owns.
            panel?.makeFirstResponder(nil)
            panel?.orderOut(nil)
            panel?.contentView = nil
            panel?.close()
            panel = nil
            // Create the document window only after leaving accessory mode.
            if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
            attachWorkspace()
        }
        present()
    }

    /// Build the split view without changing activation or keyboard focus.
    func attachWorkspace() {
        guard window == nil, panel == nil, let vm = viewModel, let host,
              let coordinator, let container = coordinator.modelContainer else { return }
        vm.sidebarHidden = false
        vm.standard = true
        let win = ChatWindow(contentRect: NSRect(x:0,y:0,width:1000,height:720))
        win.level = .normal
        win.owner = self
        win.title = "Richer"
        win.isReleasedWhenClosed = false
        win.collectionBehavior = [.managed, .participatesInCycle, .fullScreenPrimary]
        win.contentMinSize = NSSize(width:810,height:440)
        win.center()
        // Use the existing AppKit record without enabling a write on every
        // intermediate size. The standard window is also closed on app quit.
        win.setFrameUsingName(Self.workspaceFrame)
        win.restoreVisibleFrame()
        let list = NSHostingView(rootView: SessionSidebar(state:browser).environment(coordinator).modelContainer(container))
        list.sizingOptions = []
        list.safeAreaRegions = []
        let split = ChatSplitView(frame:win.contentView!.bounds)
        split.isVertical = true
        split.dividerStyle = .thin
        split.addSubview(list)
        host.frame = split.bounds
        split.addSubview(host)
        win.contentView = split
        vm.toolbarInset = win.toolbarInset
        workspace = split
        sidebar = list
        split.delegate = self
        layoutPanes(split)
        window = win
        win.delegate = self
        host.layoutSubtreeIfNeeded()
        restorePosition(vm)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        if let key = notification.object as? NSWindow, key === window || key === panel,
           let viewModel { coordinator?.viewed(viewModel.session.chat.id) }
        guard let window, window === notification.object as? NSWindow,
              let editor = window.firstResponder as? RicherInputTextView else { return }
        editor.inputContext?.invalidateCharacterCoordinates()
    }

    private func saveWorkspaceFrame() {
        guard let window, !changingSpace, !window.styleMask.contains(.fullScreen),
              !window.isMiniaturized, window.frame != savedFrame else { return }
        window.saveFrame(usingName: Self.workspaceFrame)
        savedFrame = window.frame
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        guard let window, notification.object as? NSWindow === window,
              !changingSpace, !window.styleMask.contains(.fullScreen) else { return }
        saveWorkspaceFrame()
        // The transcript finishes reflow after the drag. Coalesce with pending
        // window cleanup and return idle allocator pages off the UI thread.
        scheduleMemoryRelief(after: .milliseconds(160))
    }

    func windowDidResignKey(_ notification: Notification) {
        if let window, notification.object as? NSWindow === window, !window.inLiveResize {
            saveWorkspaceFrame()
        }
    }

    func windowWillEnterFullScreen(_ notification: Notification) {
        saveWorkspaceFrame()
        changingSpace = true
    }

    func windowDidFailToEnterFullScreen(_ window: NSWindow) { changingSpace = false }

    func windowDidExitFullScreen(_ notification: Notification) {
        changingSpace = false
        let action = afterFullScreen
        afterFullScreen = nil
        action?()
    }

    func windowDidFailToExitFullScreen(_ window: NSWindow) { afterFullScreen = nil }

    private func releaseWindow() {
        browser.scheduled = false
        saveWorkspaceFrame()
        savedFrame = nil
        changingSpace = false
        afterFullScreen = nil
        window?.delegate = nil
        window?.initialFirstResponder = nil
        window?.makeFirstResponder(nil)
        workspace?.delegate = nil
        UserDefaults.standard.set(sidebarWidth, forKey:Self.widthKey)
        host?.removeFromSuperview()
        window?.contentView = nil
        window?.orderOut(nil)
        window?.close()
        window = nil
        workspace = nil
        sidebar = nil
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if sender === window {
            rememberPosition()
            // Commit visibility before AppKit detaches the window. Otherwise
            // the compositor can keep the last transcript surfaces after close.
            sender.animationBehavior = .none
            sender.contentView?.isHidden = true
            CATransaction.flush()
        }
        DispatchQueue.main.async { [weak self, weak sender] in
            guard let self, let sender, sender === self.window || sender === self.panel else { return }
            self.dismiss()
        }
        return false
    }

    func windowDidMiniaturize(_ notification:Notification) {
        guard let sender = notification.object as? NSWindow, sender === window else { return }
        viewModel?.session.presentationHidden = true
        coordinator?.captionController.detach()
    }

    func windowDidDeminiaturize(_ notification:Notification) {
        guard let sender = notification.object as? NSWindow, sender === window else { return }
        viewModel?.session.presentationHidden = false
    }

    private func dismiss() {
        viewModel?.session.presentationHidden = true
        coordinator?.captionController.detach()
        if window != nil {
            releaseWindow()
            viewModel?.standard = false
            viewModel?.stopDictation()
            host = nil
            coordinator?.windowRetired()
            scheduleMemoryRelief()
            restoreActivationPolicy()
        } else {
            removeOutsideMonitor()
            viewModel?.stopDictation()
            releasePanel()
            coordinator?.windowRetired()
            restoreActivationPolicy()
        }
    }

    func close() {
        coordinator?.captionController.detach()
        retirement?.cancel()
        retirement = nil
        removeOutsideMonitor()
        onCloseTasks()
        isPinned = false
        viewModel?.session.stop(discard:true)
        viewModel?.session.materials.clear()
        viewModel?.stopDictation()
        if window != nil { releaseWindow() }
        releasePanel()
        browser.current = nil
        restoreActivationPolicy()
    }

    private func releasePanel(reuse: Bool = false) {
        viewModel?.session.presentationHidden = true
        host = nil
        panel?.delegate = nil
        panel?.initialFirstResponder = nil
        panel?.makeFirstResponder(nil)
        panel?.commandAnchor = nil
        panel?.contentView = nil
        if reuse, let panel, panel.childWindows?.isEmpty != false {
            panel.undoManager?.removeAllActions()
            retiredPanel = panel
        } else {
            panel?.close()
            retiredPanel?.close()
            retiredPanel = nil
        }
        placement = nil
        panel = nil
        scheduleMemoryRelief()
    }

    func scheduleMemoryRelief(after delay: Duration = .milliseconds(300)) {
        // Let AppKit finish releasing backing stores before returning idle heap pages.
        relief?.cancel()
        relief = Task.detached(priority:.utility) {
            do { try await Task.sleep(for:delay) } catch { return }
            _ = malloc_zone_pressure_relief(nil, 0)
        }
    }

    /// Keep short hides instant, then release the presentation, never the draft.
    func minimize() {
        viewModel?.session.presentationHidden = true
        coordinator?.captionController.detach()
        if let window { window.orderOut(nil); return }
        guard let panel else { return }
        removeOutsideMonitor()
        viewModel?.stopDictation()
        panel.orderOut(nil)
        restoreActivationPolicy()
        retirement?.cancel()
        retirement = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(5), tolerance:.seconds(1)) } catch { return }
            self?.retireIfHidden()
        }
    }

    func retireIfHidden(reuse: Bool = true) {
        if !reuse {
            retiredPanel?.close()
            retiredPanel = nil
        }
        guard let panel, !panel.isVisible, panel.attachedSheet == nil, let vm = viewModel,
              !vm.isRecording, vm.session.grant == nil else { return }
        releasePanel(reuse:reuse)
        coordinator?.windowRetired()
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
}

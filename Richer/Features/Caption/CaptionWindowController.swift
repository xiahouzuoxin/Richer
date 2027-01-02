import AppKit
import SwiftUI
import Observation

@Observable @MainActor
final class CaptionWindowController {
    var startedByAgent = false
    static let height:CGFloat = 126
    @ObservationIgnored private var panel: PopupPanel?
    @ObservationIgnored private weak var owner:Coordinator?
    @ObservationIgnored private var keyMonitor: Any?
    @ObservationIgnored private var dragMonitor: Any?
    private(set) var viewModel: CaptionViewModel?
    private(set) var embedded = false

    func show(coordinator: Coordinator, startImmediately: Bool = true) {
        guard viewModel == nil else { close(); return }
        let input = coordinator.inputController
        let inChat = input.panel?.isVisible == true ||
            (input.window?.isVisible == true && input.window?.isMiniaturized != true)
        prepare(coordinator:coordinator,startImmediately:startImmediately,embedded:inChat)
        reveal()
    }

    func prepare(coordinator: Coordinator, startImmediately: Bool, embedded:Bool = false) {
        guard viewModel == nil else { return }
        let vm = CaptionViewModel(startImmediately:startImmediately)
        owner = coordinator
        self.viewModel = vm
        self.embedded = embedded
        if !embedded { makePanel(at:nil) }
    }

    // Never transplant a hosting view between SwiftUI graphs during a drag.
    // Each window owns its own view. Only the live session moves.
    func surface(_ vm:CaptionViewModel) -> CaptionView {
        CaptionView(
            viewModel: vm,
            onCopy: { [weak vm] in
                guard let text = vm?.visibleText, !text.isEmpty else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType:.string)
            },
            onSendToInput: { [weak self, weak vm] in
                guard let self, let text = vm?.visibleText, !text.isEmpty else { return }
                vm?.sendWithMessage = false
                self.owner?.openInputWindow(prefilledText:text)
            },
            onClose: { [weak self] in self?.close() },
            controller:self
        )
    }

    func makePanel(at point:NSPoint?) {
        guard let viewModel, panel == nil else { return }
        embedded = false
        let content = NSHostingView(rootView:surface(viewModel))
        content.sizingOptions = []
        content.autoresizingMask = [.width,.height]
        let location = point ?? NSEvent.mouseLocation
        let visible = NSScreen.screens.first { $0.frame.contains(location) }?.visibleFrame ?? NSScreen.main?.visibleFrame
        let size = NSSize(width:min(660,max(1,(visible?.width ?? 696) - 36)),height:148)
        let origin = point.flatMap { p in visible.map { Self.origin(at:p,size:size,in:$0) } } ?? bottomCenter(for:size)
        let next = PopupPanel(contentRect:NSRect(origin:origin,size:size),kind:.caption)
        content.frame = NSRect(origin:.zero,size:size)
        next.contentView = content
        panel = next
    }

    static func origin(at point:NSPoint,size:NSSize,in area:NSRect) -> NSPoint {
        NSPoint(x:max(area.minX,min(point.x - size.width/2,area.maxX - size.width)),
                y:max(area.minY,min(point.y + 10 - size.height,area.maxY - size.height)))
    }

    func reveal() {
        guard let panel else { return }
        panel.orderFrontRegardless()
        if keyMonitor == nil { installKeyMonitor() }
    }

    func detach(at point:NSPoint? = nil) {
        guard embedded, viewModel != nil else { return }
        makePanel(at:point)
        reveal()
    }

    func dock() {
        guard !embedded, let owner, viewModel != nil else { return }
        let input = owner.inputController
        if input.panel?.isVisible != true && (input.window?.isVisible != true || input.window?.isMiniaturized == true) {
            owner.openInputWindow(returning:true)
        }
        guard input.panel?.isVisible == true || (input.window?.isVisible == true && input.window?.isMiniaturized != true) else { return }
        moveIntoChat()
    }

    func moveIntoChat() {
        guard viewModel != nil, !embedded else { return }
        releasePanel()
        embedded = true
    }

    func beginDrag(from start:NSPoint) {
        endDrag()
        dragMonitor = NSEvent.addLocalMonitorForEvents(matching:[.leftMouseDragged,.leftMouseUp,.leftMouseDown,.keyDown]) { [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown && event.keyCode == 53 {
                self.endDrag()
                self.dock()
                return nil
            }
            if event.type == .leftMouseUp, !self.embedded,
               let panel = self.panel, let screen = panel.screen {
                let point = NSEvent.mouseLocation
                panel.setFrameOrigin(Self.origin(at:point,size:panel.frame.size,in:screen.visibleFrame))
            }
            guard event.type == .leftMouseDragged else {
                self.endDrag()
                return event
            }
            let point = NSEvent.mouseLocation
            if self.embedded {
                guard hypot(point.x - start.x, point.y - start.y) >= 5 else { return nil }
                self.detach(at:point)
            }
            if let panel = self.panel, let screen = NSScreen.screens.first(where:{ $0.frame.contains(point) }) {
                panel.setFrameOrigin(Self.origin(at:point,size:panel.frame.size,in:screen.visibleFrame))
            }
            return nil
        }
    }

    private func endDrag() {
        if let dragMonitor { NSEvent.removeMonitor(dragMonitor); self.dragMonitor = nil }
    }

    private func releasePanel() {
        endDrag()
        removeKeyMonitor()
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }

    func close() {
        startedByAgent = false
        viewModel?.tearDown()
        releasePanel()
        embedded = false
        viewModel = nil
        owner = nil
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

struct CaptionGrip: NSViewRepresentable {
    let controller:CaptionWindowController
    func makeNSView(context:Context) -> Grip { Grip() }
    func updateNSView(_ view:Grip,context:Context) { view.controller = controller }
    final class Grip:NSView {
        weak var controller:CaptionWindowController?
        override var mouseDownCanMoveWindow:Bool { false }
        override func resetCursorRects() { addCursorRect(bounds,cursor:.openHand) }
        override func mouseDown(with event:NSEvent) { controller?.beginDrag(from:window?.convertPoint(toScreen:event.locationInWindow) ?? NSEvent.mouseLocation) }
    }
}

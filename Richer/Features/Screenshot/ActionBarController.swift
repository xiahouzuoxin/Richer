import AppKit
import SwiftUI

/// Shows the screenshot action bar near the captured rect, dispatches button taps to
/// the caller, and tears itself down on outside click / Esc / button activation.
@MainActor
final class ActionBarController {
    private var captureID:UUID?
    private var panel: PopupPanel?
    private var globalMonitor: Any?
    private var keyMonitor: Any?

    /// Show the action bar. `nearRect` is in global AppKit coordinates (the same
    /// rect produced by `ScreenshotRegionController.pickRegion`). `onAction` is
    /// invoked once when the user picks a button (or never, if dismissed).
    func show(image:CGImage, nearRect:NSRect, onAction:@escaping (ActionBarView.Action,String?) -> Void) {
        dismiss()
        let id = UUID()
        captureID = id
        let view = ActionBarView(image:image) { [weak self] action,text in
            guard let self, self.captureID == id else { return }
            self.dismiss()
            onAction(action,text)
        }
        let hosting = NSHostingView(rootView: view)
        hosting.translatesAutoresizingMaskIntoConstraints = false

        // Size: SwiftUI provides intrinsic sizing; cap width and let height auto-fit.
        let intrinsic = hosting.fittingSize
        let width = min(max(intrinsic.width, 360), 760)
        let height = max(intrinsic.height, 102)
        let panelRect = NSRect(x: 0, y: 0, width: width, height: height)
        let panel = PopupPanel(contentRect: panelRect, kind: .screenshot)

        panel.host(hosting)

        // Prefer a side that leaves the selection visible.
        let below = nearRect.minY - height - 8
        let above = nearRect.maxY + 8
        let visible = NSScreen.screens.first { $0.frame.contains(NSPoint(x:nearRect.midX,y:nearRect.midY)) }?.visibleFrame
        let placeAbove = visible.map { below < $0.minY && above + height <= $0.maxY } ?? false
        let origin = clamp(
            origin: NSPoint(x: nearRect.midX - width / 2, y: placeAbove ? above : below),
            panelSize: panelRect.size)
        panel.setFrameOrigin(origin)
        panel.orderFrontRegardless()

        self.panel = panel
        installMonitors()
    }

    func dismiss() {
        captureID = nil
        panel?.contentView = nil
        removeMonitors()
        panel?.orderOut(nil)
        panel = nil
    }

    // MARK: - Monitors

    private func installMonitors() {
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) {
            [weak self] _ in
            Task { @MainActor in self?.dismiss() }
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            if event.keyCode == 53 {  // Esc
                Task { @MainActor in self?.dismiss() }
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

    // MARK: - Positioning

    private func clamp(origin: NSPoint, panelSize: NSSize) -> NSPoint {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(origin) }) ?? NSScreen.main else {
            return origin
        }
        let visible = screen.visibleFrame
        var x = origin.x
        var y = origin.y
        if x + panelSize.width > visible.maxX { x = visible.maxX - panelSize.width - 10 }
        if x < visible.minX { x = visible.minX + 10 }
        if y < visible.minY { y = visible.minY + 10 }
        if y + panelSize.height > visible.maxY { y = visible.maxY - panelSize.height - 10 }
        return NSPoint(x: x, y: y)
    }
}

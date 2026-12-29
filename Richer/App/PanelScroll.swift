import SwiftUI

/// A window-local adapter for vertical forms, utility panels and popovers.
/// Chat transcripts, editors and table/list tracking retain their own scrolling.
struct PanelScrollHost: NSViewRepresentable {
    func makeNSView(context:Context) -> Anchor { Anchor() }
    func updateNSView(_ view:Anchor, context:Context) {}
    static func dismantleNSView(_ view:Anchor, coordinator:()) { view.detach() }

    final class Anchor: NSView {
        let gesture = PanelScroll()
        private var monitor: Any?

        override func hitTest(_ point:NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            detach()
            guard let window else { return }
            let center = NotificationCenter.default
            center.addObserver(self,selector:#selector(start),name:NSWindow.didBecomeKeyNotification,object:window)
            center.addObserver(self,selector:#selector(stop),name:NSWindow.willCloseNotification,object:window)
            start()
        }

        @objc private func start() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching:.scrollWheel) { [weak self] event in
                MainActor.assumeIsolated {
                    guard let self, let window = self.window, event.window === window,
                          window.attachedSheet == nil, let root = window.contentView else { return event }
                    return self.gesture.consume(event,in:root,at:event.locationInWindow) ? nil : event
                }
            }
        }

        @objc private func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            gesture.reset()
        }

        func detach() {
            stop()
            NotificationCenter.default.removeObserver(self)
        }
    }
}

/// Apply system touch and momentum deltas to the same clip view. Clamp before
/// scrolling so a pending elastic return cannot absorb the next gesture.
@MainActor final class PanelScroll {
    private weak var target: NSScrollView?
    func reset() { target = nil }

    func consume(_ event:NSEvent, in root:NSView, at point:NSPoint) -> Bool {
        guard event.hasPreciseScrollingDeltas,
              !event.phase.isEmpty || !event.momentumPhase.isEmpty,
              event.modifierFlags.intersection([.command,.control,.option,.shift]).isEmpty else {
            target = nil
            return false
        }
        if event.phase == .mayBegin || event.phase == .began {
            target = nil
            // Resolve at gesture start. A field can move away from the pointer
            // as its row scrolls. Momentum still belongs to the original pane.
            let location = root.superview?.convert(point,from:nil) ?? point
            guard event.scrollingDeltaY != 0 || event.scrollingDeltaX == 0,
                  let hit = root.hitTest(location), !(hit is NSScroller),
                  let scroll = hit.enclosingScrollView,
                  scroll.hasVerticalScroller, !scroll.hasHorizontalScroller,
                  let document = scroll.documentView, document.isFlipped,
                  !(document is NSTextView), !(document is NSTableView),
                  document.bounds.height > scroll.documentVisibleRect.height,
                  scroll.enclosingScrollView == nil else { return false }
            target = scroll
        }
        guard let scroll = target, scroll.window === root.window else { return false }
        if event.phase == .cancelled || event.momentumPhase == .cancelled {
            target = nil
            return true
        }
        if event.momentumPhase == .ended { target = nil }
        // An ended touch can immediately transition into system momentum.
        // The clip view also accounts for the title bar's negative top inset.
        let dy = event.scrollingDeltaY
        if dy != 0 {
            let clip = scroll.contentView
            var bounds = clip.bounds
            bounds.origin.y -= dy
            let origin = clip.constrainBoundsRect(bounds).origin
            if origin != clip.bounds.origin { clip.scroll(to:origin) }
        }
        return true
    }
}

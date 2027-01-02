import AppKit

/// Nonactivating panels share Space behavior but differ in focus and stacking.
final class PopupPanel: NSPanel {
    enum Kind { case popup, screenshot, caption }
    private let kind: Kind

    init(contentRect: NSRect, kind: Kind) {
        self.kind = kind
        let mask: NSWindow.StyleMask = kind == .popup
            ? [.titled, .closable, .fullSizeContentView, .resizable, .nonactivatingPanel]
            : [.borderless, .nonactivatingPanel, .hudWindow]
        super.init(contentRect:contentRect, styleMask:mask, backing:.buffered, defer:false)
        if kind == .popup {
            for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                standardWindowButton(type)?.isHidden = true
            }
            titleVisibility = .hidden
            titlebarAppearsTransparent = true
        }
        isMovableByWindowBackground = kind == .popup
        hasShadow = true
        isOpaque = false
        backgroundColor = .clear
        level = kind == .screenshot ? .popUpMenu : .floating
        collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary,
                              kind == .caption ? .stationary : .transient]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
    }

    override var canBecomeKey: Bool { kind != .screenshot }
    override var canBecomeMain: Bool { false }

    func host(_ hosting:NSView) {
        let container = NSView(frame: NSRect(origin:.zero, size:frame.size))
        container.autoresizingMask = [.width, .height]
        container.addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: container.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        contentView = container

    }
}

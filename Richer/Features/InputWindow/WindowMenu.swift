import SwiftUI

/// Anchor menu tracking to the actual control, even when another app owns
/// the menu bar. Never activate Richer or change the editor's window level.
struct WindowMenu<Content: View, Label: View>: View {
    @ViewBuilder let content: () -> Content
    @ViewBuilder let label: () -> Label
    @State private var anchor = MenuAnchor()

    var body: some View {
        if #available(macOS 14.4, *) {
            Button {
                guard let view = anchor.view, view.window?.isVisible == true else { return }
                let menu = NSHostingMenu(rootView: content())
                menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.isFlipped ? view.bounds.height : 0), in: view)
            } label: { label().contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .background(AnchorView(anchor: anchor))
        } else {
            Menu(content: content, label: label)
        }
    }

    private final class MenuAnchor { weak var view: NSView? }
    private struct AnchorView: NSViewRepresentable {
        let anchor: MenuAnchor
        func makeNSView(context: Context) -> NSView {
            let view = NSView()
            anchor.view = view
            return view
        }
        func updateNSView(_ view: NSView, context: Context) { anchor.view = view }
    }
}

/// AppKit may assign the final popover window after show() returns.
struct MenuWindowLayer: NSViewRepresentable {
    static func present(_ window: NSWindow) {
        guard !(window is InputPanel), !(window is ChatEditorWindow) else { return }
        window.hidesOnDeactivate = false
        if window.collectionBehavior.isDisjoint(with: [.fullScreenPrimary, .fullScreenNone, .primary, .auxiliary]) {
            window.collectionBehavior.insert([.canJoinAllApplications, .fullScreenAuxiliary])
        }
        window.level = .popUpMenu
        window.orderFrontRegardless()
    }

    final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            DispatchQueue.main.async { [weak self, weak window] in
                guard let window, window.isVisible, self?.window === window else { return }
                MenuWindowLayer.present(window)
            }
        }
    }
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) {}
}

extension View {
    func windowPopover<Content: View>(isPresented: Binding<Bool>, arrowEdge: Edge = .bottom,
                                     @ViewBuilder content: @escaping () -> Content) -> some View {
        popover(isPresented: isPresented, arrowEdge: arrowEdge) {
            content().background(MenuWindowLayer()).background(PanelScrollHost())
        }
    }
}

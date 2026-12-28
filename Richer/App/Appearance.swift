import SwiftUI

enum AppAppearance {
    @MainActor static func apply(_ mode: String) {
        switch mode {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: NSApp.appearance = nil
        }
    }

    static func transparency(_ value: Double, reduced: Bool) -> Double {
        reduced ? 0 : min(1, max(0, value))
    }
}

extension View {
    func richerSurface() -> some View {
        scrollContentBackground(.hidden).background { RicherSurface().ignoresSafeArea() }
    }
}

struct RicherSurface: View {
    var tint: Color? = nil
    var override: Double? = nil
    @Environment(\.accessibilityReduceTransparency) private var reduced
    @AppStorage("richer.transparency") private var amount = 0.8
    var body: some View {
        let strength = AppAppearance.transparency(override ?? amount, reduced: reduced)
        ZStack {
            if strength > 0 { Backdrop() }
            (tint ?? Color(nsColor: .windowBackgroundColor)).opacity(1 - strength)
        }.allowsHitTesting(false)
    }
}

// Vary the solid fill above a single native blur. Never fade text or controls.
private struct Backdrop: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

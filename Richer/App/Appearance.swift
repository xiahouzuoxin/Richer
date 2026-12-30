import SwiftUI

extension EnvironmentValues {
    @Entry var compactTranscript = AppAppearance.compactByDefault
}

enum AppAppearance {
    static let compactKey = "richer.compact"
    static let compactByDefault = true

    static let paper = NSColor(name:nil) { appearance in
        let dark = appearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
        if [NSAppearance.Name.accessibilityHighContrastDarkAqua,.accessibilityHighContrastAqua].contains(appearance.name) {
            return dark ? .black : .white
        }
        return dark ? NSColor(srgbRed:0.125,green:0.13,blue:0.14,alpha:1) :
            NSColor(srgbRed:0.988,green:0.988,blue:0.992,alpha:1)
    }

    // Titled windows use native corners. Keep a solid backing even while
    // SwiftUI replaces or resizes the content above it.
    @MainActor static func applySolidBackground(to window: NSWindow) {
        window.backgroundColor = paper
        window.isOpaque = true
    }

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

enum AccentChoice: String, CaseIterable {
    case system, blue, violet, teal
    var color: Color {
        switch self {
        case .system: Color(nsColor:.controlAccentColor)
        case .blue: .blue
        case .violet: .indigo
        case .teal: Color(red:0.02,green:0.48,blue:0.49)
        }
    }
    var title: LocalizedStringKey {
        switch self {
        case .system: "Follow System"
        case .blue: "Blue"
        case .violet: "Indigo"
        case .teal: "Teal"
        }
    }
}

private struct WindowTheme: ViewModifier {
    @AppStorage("richer.accent") private var accent = AccentChoice.system
    func body(content: Content) -> some View {
        // Inherit native tint without overriding the environment twice.
        content.accentColor(accent == .system ? nil : accent.color)
    }
}

extension View {
    func richerTheme() -> some View { modifier(WindowTheme()) }

    func richerSurface() -> some View {
        scrollContentBackground(.hidden).background { RicherSurface().ignoresSafeArea() }.richerTheme()
    }
}

struct RicherSurface: View {
    var tint: Color? = nil
    var override: Double? = nil
    @Environment(\.accessibilityReduceTransparency) private var reduced
    var body: some View {
        let strength = AppAppearance.transparency(override ?? 0, reduced: reduced)
        let color = tint ?? Color(nsColor:AppAppearance.paper)
        if strength > 0 {
            color.opacity(1 - strength).background(Backdrop()).allowsHitTesting(false)
        } else {
            color.allowsHitTesting(false)
        }
    }
}

// Vary the solid fill above a single native blur. Never fade text or controls.
private struct Backdrop: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

import SwiftUI

// Read the preference at window boundaries. Chat content and captions have
// their own point sizes and don't participate in interface scaling.
enum InterfaceSize: String, CaseIterable {
    case small, standard, large
    static let key = "richer.interfaceSize"

    private var delta: CGFloat {
        switch self {
        case .small: -1
        case .standard: 0
        case .large: 2
        }
    }

    var bodySize: CGFloat { CGFloat(ChatText.defaultSize) + delta }
    func chatSize(_ override: Int?) -> Int {
        guard let override, ChatText.range.contains(override) else { return Int(bodySize) }
        return override
    }
    var toolbarTitle: Font { .system(size: bodySize + 1, weight: .semibold) }
    var sectionTitle: Font { .system(size: bodySize, weight: .semibold) }

    func font(_ style: Font.TextStyle) -> Font {
        guard self != .standard else { return .system(style) }
        let points: CGFloat
        switch style {
        case .caption2: points = 10
        case .caption: points = 10
        case .subheadline: points = 11
        case .callout: points = 12
        case .headline, .body: points = 13
        case .title3: points = 15
        case .title2: points = 17
        default: return .system(style)
        }
        return .system(size: max(10, points + delta), weight: style == .headline ? .bold : .regular)
    }
}

private struct InterfaceFont: ViewModifier {
    @Environment(\.interfaceSize) private var size
    let style: Font.TextStyle
    func body(content: Content) -> some View { content.font(size.font(style)) }
}

extension EnvironmentValues {
    @Entry var interfaceSize = InterfaceSize.standard
    @Entry var richerInk: Color = .primary
    @Entry var compactTranscript = AppAppearance.compactByDefault
}

enum RicherPalette: String, CaseIterable {
    case porcelain, graphite, linen, mist
    static let key = "richer.palette"
    var title: LocalizedStringKey {
        switch self {
        case .porcelain: "Porcelain"
        case .graphite: "Graphite"
        case .linen: "Linen"
        case .mist: "Mist"
        }
    }
    struct Paint {
        let paper, sidebar, ink, accent, editor: NSColor
        init(_ light:[Int], _ dark:[Int]) {
            func adaptive(_ i:Int, fallback:NSColor) -> NSColor {
                func convert(_ v:Int) -> NSColor {
                    NSColor(srgbRed:CGFloat(v >> 16)/255,green:CGFloat(v >> 8 & 255)/255,blue:CGFloat(v & 255)/255,alpha:1)
                }
                let day = convert(light[i]), night = convert(dark[i])
                return NSColor(name:nil) { appearance in
                    if [.accessibilityHighContrastDarkAqua,.accessibilityHighContrastAqua].contains(appearance.name) { return fallback }
                    return appearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua ? night : day
                }
            }
            paper = adaptive(0,fallback:AppAppearance.paper)
            sidebar = adaptive(1,fallback:.windowBackgroundColor)
            ink = adaptive(2,fallback:.labelColor)
            accent = adaptive(3,fallback:.controlAccentColor)
            editor = adaptive(4,fallback:.textBackgroundColor)
        }
    }
    private static let porcelainPaint = Paint([0xFCFCFD,0xF5F5F7,0x222225,0x1264CD,0xFFFFFF],[0x1E2025,0x181A1E,0xECEFF4,0x80B7FF,0x25282F])
    private static let graphitePaint = Paint([0xF7F7FA,0xECECF2,0x22222B,0x5645C0,0xFFFFFF],[0x191A20,0x131419,0xE8E8F1,0xB1A4FF,0x22232B])
    private static let linenPaint = Paint([0xFBF7EF,0xF1EBDF,0x352F29,0x9B4829,0xFFFCF6],[0x25221F,0x1D1A18,0xEDE5D9,0xF3AD85,0x302B27])
    private static let mistPaint = Paint([0xF4F9F8,0xE5EFED,0x1F3132,0x006F67,0xFCFFFE],[0x172423,0x111C1B,0xE0EFEC,0x76D6C5,0x202F2E])
    var paint: Paint {
        switch self {
        case .porcelain: Self.porcelainPaint
        case .graphite: Self.graphitePaint
        case .linen: Self.linenPaint
        case .mist: Self.mistPaint
        }
    }
    var background: NSColor { paint.paper }
    var sidebar: Color { Color(nsColor:paint.sidebar) }
    var editor: Color { Color(nsColor:paint.editor) }
    var heading: Color { Color(nsColor:paint.ink).opacity(0.74) }
    var control: Color { Color(nsColor:paint.ink).opacity(0.048) }
    var rule: Color { Color(nsColor:paint.ink).opacity(0.075) }
}

enum AppAppearance {
    @MainActor private static let surfaces = NSHashTable<NSWindow>.weakObjects()
    @MainActor static func recolor(_ palette:RicherPalette) {
        for window in surfaces.allObjects { window.backgroundColor = palette.background }
    }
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
        surfaces.add(window)
        window.backgroundColor = RicherPalette(rawValue:UserDefaults.standard.string(forKey:RicherPalette.key) ?? "")?.background ?? RicherPalette.porcelain.background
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
    case automatic, system, blue, violet, teal
    var color: Color {
        switch self {
        case .automatic, .system: Color(nsColor:.controlAccentColor)
        case .blue: .blue
        case .violet: .indigo
        case .teal: Color(red:0.02,green:0.48,blue:0.49)
        }
    }
    var title: LocalizedStringKey {
        switch self {
        case .automatic: "Theme default"
        case .system: "Follow System"
        case .blue: "Blue"
        case .violet: "Indigo"
        case .teal: "Teal"
        }
    }
}

private struct WindowTheme: ViewModifier {
    func body(content: Content) -> some View {
        content.richerTheme(palette, accent:accent, interface:interface)
    }
    @AppStorage(InterfaceSize.key) private var interface = InterfaceSize.standard
    @AppStorage("richer.accent") private var accent = AccentChoice.automatic
    @AppStorage(RicherPalette.key) private var palette = RicherPalette.porcelain
}

extension View {
    func interfaceFont(_ style: Font.TextStyle) -> some View {
        modifier(InterfaceFont(style: style))
    }

    func richerTheme(_ palette:RicherPalette, accent:AccentChoice, interface:InterfaceSize) -> some View {
        // Inherit native tint without overriding the environment twice.
        let tint = accent == .automatic ? Color(nsColor:palette.paint.accent) : (accent == .system ? nil : accent.color)
        return self.accentColor(tint)
            .environment(\.interfaceSize, interface)
            .transformEnvironment(\.font) { font in
                if interface != .standard { font = interface.font(.body) }
            }
            .environment(\.richerInk,Color(nsColor:palette.paint.ink))
    }

    func richerTheme() -> some View { modifier(WindowTheme()) }

    func richerSurface() -> some View {
        scrollContentBackground(.hidden).background { RicherSurface().ignoresSafeArea() }.richerTheme()
    }
}

struct RicherSurface: View {
    @AppStorage(RicherPalette.key) private var palette = RicherPalette.porcelain
    var tint: Color? = nil
    var override: Double? = nil
    @Environment(\.accessibilityReduceTransparency) private var reduced
    var body: some View {
        let strength = AppAppearance.transparency(override ?? 0, reduced: reduced)
        let color = tint ?? Color(nsColor:palette.background)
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

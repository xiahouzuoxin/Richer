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
    @Entry var richerPalette = RicherPalette.porcelain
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
    private static let porcelainPaint = Paint([0xFFFFFF,0xEEF2F7,0x182231,0x175AB5,0xFFFFFF],[0x1A1E26,0x11151D,0xF3F6FC,0x91BEFF,0x252B35])
    private static let graphitePaint = Paint([0xF5F6FA,0xE0E2ED,0x202231,0x563BC6,0xFFFFFF],[0x16171E,0x0B0D13,0xF3F2FC,0xB9ACFF,0x242531])
    private static let linenPaint = Paint([0xFFF9ED,0xEFE3CB,0x392F24,0x994118,0xFFFCF6],[0x27211D,0x1C1714,0xF4E8CC,0xFDB58A,0x302B27])
    private static let mistPaint = Paint([0xF4FCFA,0xD2F2EB,0x102F30,0x00685D,0xFFFFFF],[0x112829,0x092422,0xE8FAF5,0x81E7D5,0x203B3B])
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
    var navigation: Color {
        self == .graphite ? Color(nsColor: Self.graphiteNavigation) : sidebar
    }
    private static let graphiteNavigation = NSColor(name:nil) { appearance in
        appearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
            ? NSColor(srgbRed:0.045,green:0.05,blue:0.075,alpha:1)
            : NSColor(srgbRed:0.145,green:0.155,blue:0.21,alpha:1)
    }
    var corner: CGFloat { self == .graphite ? 9 : self == .linen ? 3 : self == .mist ? 21 : 16 }
    var editor: Color { Color(nsColor:paint.editor) }
    var heading: Color { Color(nsColor:paint.ink).opacity(0.74) }
    var control: Color { Color(nsColor:paint.ink).opacity(0.048) }
    var rule: Color { Color(nsColor:paint.ink).opacity(0.075) }
}

enum AppAppearance {
    @MainActor private static let surfaces = NSHashTable<NSWindow>.weakObjects()
    @MainActor static func recolor(_ palette:RicherPalette) {
        for window in surfaces.allObjects { setBacking(window,palette) }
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

    @MainActor private static func setBacking(_ window:NSWindow,_ palette:RicherPalette) {
        let translucent = palette == .mist && (window is InputPanel || window is ChatWindow)
        window.isOpaque = !translucent
        window.backgroundColor = translucent ? .clear : palette.background
    }

    @MainActor static func applySolidBackground(to window: NSWindow) {
        surfaces.add(window)
        setBacking(window, RicherPalette(rawValue:UserDefaults.standard.string(forKey:RicherPalette.key) ?? "") ?? .porcelain)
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
            .environment(\.richerPalette,palette)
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
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduced
    var body: some View {
        let strength = AppAppearance.transparency(override ?? 0, reduced: reduced || contrast == .increased)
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

struct ComposerSurface: View {
    let palette:RicherPalette
    @Environment(\.colorSchemeContrast) private var contrast
    var body: some View {
        if palette == .linen {
            Rectangle().fill(Color.accentColor.opacity(0.4)).frame(height:1)
                .frame(maxHeight:.infinity,alignment:.top)
        } else {
            let shape = RoundedRectangle(cornerRadius:palette.corner,style:.continuous)
            shape.fill(palette.editor)
                .shadow(color:.black.opacity(palette == .graphite ? 0 : 0.08),radius:6,y:2)
                .overlay(shape.strokeBorder(contrast == .increased ? Color.primary : Color.accentColor.opacity(0.28),lineWidth:1))
                .overlay(alignment:.bottom) {
                    if palette == .graphite {
                        Capsule().fill(Color.accentColor).frame(height:2).padding(.horizontal,8)
                    }
                }
        }
    }
}

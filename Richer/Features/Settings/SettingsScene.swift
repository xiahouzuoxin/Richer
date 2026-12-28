import SwiftUI

struct SettingsScene: View {
    @Environment(Coordinator.self) private var coordinator
    @State private var pane: Pane?

    init(initial: Pane = .general) { _pane = State(initialValue: initial) }

    enum Pane: String, CaseIterable, Identifiable {
        case general, appearance, skills, providers, cards, hotkeys, privacy, history
        var id: Self { self }
        var title: LocalizedStringKey {
            switch self {
            case .general: "General"
            case .appearance: "Appearance"
            case .skills: "Skills"
            case .providers: "Providers"
            case .cards: "Cards"
            case .hotkeys: "Hotkeys"
            case .privacy: "Privacy"
            case .history: "History"
            }
        }
        var symbol: String {
            switch self {
            case .general: "gearshape"
            case .appearance: "circle.lefthalf.filled"
            case .skills: "sparkles"
            case .providers: "server.rack"
            case .cards: "rectangle.stack"
            case .hotkeys: "keyboard"
            case .privacy: "hand.raised"
            case .history: "clock.arrow.circlepath"
            }
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            List(Pane.allCases, selection: $pane) { item in
                Label(item.title, systemImage: item.symbol).padding(.vertical, 4).tag(item)
                    .listRowSeparator(.hidden)
            }
            .listStyle(.inset)
            .frame(width: 173)
            .padding(.vertical, 8)
            Divider()
            Group {
                switch pane ?? .general {
                case .general: GeneralSettingsView()
                case .appearance: AppearanceSettingsView()
                case .skills: SkillsView(library: coordinator.skills, store: coordinator.providerStore)
                case .providers: ProvidersSettingsView()
                case .cards: CardsSettingsView()
                case .hotkeys: HotkeysSettingsView()
                case .privacy: PrivacySettingsView()
                case .history: HistoryView()
                }
            }.navigationTitle((pane ?? .general).title)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(minWidth: 830, idealWidth: 960, maxWidth: .infinity, minHeight: 460, idealHeight: 660, maxHeight: .infinity)
        .richerSurface()
        .background(SettingsChrome())
    }
}

/// Extend the shared backdrop under the title bar while keeping controls inside
/// the native content layout guide. Avoid a separate opaque toolbar band.
struct SettingsChrome: NSViewRepresentable {
    @MainActor static func configure(_ window: NSWindow) {
        guard window.styleMask.contains(.titled) else { return }
        if !window.styleMask.contains(.fullSizeContentView) { window.styleMask.insert(.fullSizeContentView) }
        window.isOpaque = false
        window.backgroundColor = .clear
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
    }

    final class Anchor: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { SettingsChrome.configure(window) }
        }
    }

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) {}
}

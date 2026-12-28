import SwiftUI

struct SettingsScene: View {
    @Environment(Coordinator.self) private var coordinator
    @State private var pane: Pane? = .general

    private enum Pane: String, CaseIterable, Identifiable {
        case general, skills, providers, cards, writing, hotkeys, privacy, history
        var id: Self { self }
        var title: LocalizedStringKey {
            switch self {
            case .general: "General"
            case .skills: "Skills"
            case .providers: "Providers"
            case .cards: "Cards"
            case .writing: "Writing"
            case .hotkeys: "Hotkeys"
            case .privacy: "Privacy"
            case .history: "History"
            }
        }
        var symbol: String {
            switch self {
            case .general: "gearshape"
            case .skills: "sparkles"
            case .providers: "server.rack"
            case .cards: "rectangle.stack"
            case .writing: "text.bubble"
            case .hotkeys: "keyboard"
            case .privacy: "hand.raised"
            case .history: "clock.arrow.circlepath"
            }
        }
    }

    var body: some View {
        NavigationSplitView {
            List(Pane.allCases, selection: $pane) { item in
                Label(item.title, systemImage: item.symbol).padding(.vertical, 4).tag(item)
            }
            .navigationSplitViewColumnWidth(min: 148, ideal: 173, max: 210)
        } detail: {
            Group {
                switch pane ?? .general {
                case .general: GeneralSettingsView()
                case .skills: SkillsView(library: coordinator.skills, store: coordinator.providerStore)
                case .providers: ProvidersSettingsView()
                case .cards: CardsSettingsView()
                case .writing: WritingSettingsView()
                case .hotkeys: HotkeysSettingsView()
                case .privacy: PrivacySettingsView()
                case .history: HistoryView()
                }
            }.navigationTitle((pane ?? .general).title).padding(.horizontal, 6).padding(.bottom, 8)
        }.frame(minWidth: 830, idealWidth: 960, minHeight: 570, idealHeight: 660)
    }
}

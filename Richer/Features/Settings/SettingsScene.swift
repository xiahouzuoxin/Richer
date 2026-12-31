import SwiftUI

struct SettingsScene: View {
    @AppStorage(RicherPalette.key) private var palette = RicherPalette.porcelain
    @Environment(Coordinator.self) private var coordinator
    @State private var closed = false
    @State private var pane: Pane?
    @State private var route: SettingsNavigator.Request?
    private let navigator = SettingsNavigator.shared

    init(initial: Pane = .general) { _pane = State(initialValue: initial) }

    enum Pane: String, CaseIterable, Identifiable {
        case general, appearance, agents, providers, plugins, hotkeys, telegram, schedules, usage, privacy, about
        var id: Self { self }
        var title: LocalizedStringKey {
            switch self {
            case .general: "General"
            case .appearance: "Appearance"
            case .agents: "Agents"
            case .providers: "Providers"
            case .plugins: "Plugins"
            case .hotkeys: "Hotkeys"
            case .telegram: "Telegram"
            case .schedules: "Schedules"
            case .usage: "Usage"
            case .privacy: "Privacy"
            case .about: "About App"
            }
        }
        var searchLabel: String {
            switch self {
            case .general: String(localized:"General · History, files, storage, input and output")
            case .appearance: String(localized:"Appearance · Text size, theme and captions")
            case .agents: String(localized:"Agents · Codex, Claude Code and OpenCode")
            case .providers: String(localized:"Providers · Models, accounts and API keys")
            case .plugins: String(localized:"Plugins · Tools, MCP and permissions")
            case .hotkeys: String(localized:"Hotkeys · Keyboard shortcuts")
            case .telegram: String(localized:"Telegram · Bot and remote access")
            case .schedules: "Schedules"
            case .usage: String(localized:"Usage · Activity, tasks and tokens")
            case .privacy: String(localized:"Privacy · Accessibility, microphone and screen recording")
            case .about: String(localized:"About · Version")
            }
        }
        var symbol: String {
            switch self {
            case .general: "gearshape"
            case .appearance: "circle.lefthalf.filled"
            case .agents: "cpu"
            case .providers: "server.rack"
            case .plugins: "puzzlepiece.extension"
            case .hotkeys: "keyboard"
            case .telegram: "paperplane"
            case .schedules: "clock"
            case .usage: "chart.bar"
            case .privacy: "hand.raised"
            case .about: "info.circle"
            }
        }
    }

    private func trySkill(_ skill: Skill) {
        if let vm = coordinator.inputController.viewModel, !vm.session.running {
            vm.select(skill)
            vm.session.codexOptions.skill = nil
            coordinator.openInputWindow(returning:true)
        } else { coordinator.openInputWindow(skill:skill) }
    }

    @ViewBuilder private var detail: some View {
        switch pane ?? .general {
        case .general: GeneralSettingsView()
        case .appearance: AppearanceSettingsView()
        case .agents: AgentsSettingsView(store:coordinator.providerStore,initial:route?.agent).id(route?.id)
        case .providers: ProvidersSettingsView(initial:route?.provider, saved:route?.saved).id(route?.id)
        case .plugins: PluginSettings(addServer:route?.addServer == true, skill:route?.skill, trySkill:trySkill).id(route?.id)
        case .hotkeys: HotkeysSettingsView()
        case .telegram: TelegramSettings(bot:coordinator.telegram)
        case .schedules: ScheduleSettings(owner:coordinator,seed:route?.schedule).id(route?.id)
        case .usage: UsageSettingsView()
        case .privacy: PrivacySettingsView()
        case .about: AboutSettingsView()
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            List(selection: $pane) {
                ForEach(Pane.allCases) { item in
                    Label(item.title, systemImage: item.symbol)
                        .settingsSelection(pane == item).tag(item)
                        .listRowSeparator(.hidden)
                }
            }
            .listStyle(.inset).scrollContentBackground(.hidden)
            .frame(width: 173)
            .padding(.vertical, 8)
            .background(palette.sidebar)
            // SwiftUI keeps the settings window alive after close. Drop the
            // form and its observers, keeping the selected destination.
            Group {
                if closed { Color.clear } else { detail }
            }
            .navigationTitle((pane ?? .general).title)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(minWidth: 830, idealWidth: 960, maxWidth: .infinity, minHeight: 460, idealHeight: 660, maxHeight: .infinity)
        .scrollContentBackground(.hidden).richerTheme()
        .background(SettingsChrome())
        .onChange(of:navigator.pending?.id, initial:true) { _, id in
            guard id != nil, let request = navigator.consume() else { return }
            route = request
            pane = request.pane
        }
        .onChange(of:pane) { _, value in
            if route?.pane != value { route = nil }
        }
        .onReceive(NotificationCenter.default.publisher(for:NSWindow.didBecomeKeyNotification)) { notice in
            if let window = notice.object as? NSWindow, window === navigator.window { closed = false }
        }
        .onReceive(NotificationCenter.default.publisher(for:NSWindow.willCloseNotification)) { notice in
            if let window = notice.object as? NSWindow, window === navigator.window {
                closed = true
                coordinator.inputController.scheduleMemoryRelief()
                navigator.restoreInput()
                route = nil
            }
        }
    }
}

/// Extend the shared backdrop under the title bar while keeping controls inside
/// the native content layout guide. Avoid a separate opaque toolbar band.
struct SettingsChrome: NSViewRepresentable {
    @MainActor static func configure(_ window: NSWindow) {
        guard window.styleMask.contains(.titled) else { return }
        if !window.styleMask.contains(.fullSizeContentView) { window.styleMask.insert(.fullSizeContentView) }
        AppAppearance.applySolidBackground(to: window)
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
    }

    final class Anchor: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { SettingsChrome.configure(window); SettingsNavigator.shared.attach(window) }
        }
    }

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) {}
}

extension View {
    func settingsSelection(_ selected: Bool) -> some View {
        self.frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8).padding(.vertical, 6)
            .foregroundStyle(selected ? Color.white : .primary)
            .tint(selected ? .white : .accentColor)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 7).fill(Color.accentColor)
                        .padding(.horizontal, -8).padding(.vertical, -1)
                }
            }
            .contentShape(Rectangle())
            .listRowInsets(EdgeInsets(top: 1, leading: 2, bottom: 1, trailing: 2))
            .listRowSeparator(.hidden)
    }
}

struct ReorderButtons: View {
    let index: Int?
    let count: Int
    let move: (IndexSet, Int) -> Void
    var body: some View {
        HStack(spacing: 2) {
            Button {
                if let index, index > 0 { move(IndexSet(integer: index), index - 1) }
            } label: { Image(systemName: "chevron.up").frame(width: 22, height: 24) }
            .help("Move up").accessibilityLabel("Move up").disabled((index ?? 0) <= 0)
            Button {
                if let index, index + 1 < count { move(IndexSet(integer: index), index + 2) }
            } label: { Image(systemName: "chevron.down").frame(width: 22, height: 24) }
            .help("Move down").accessibilityLabel("Move down").disabled((index ?? count) >= count - 1)
        }
    }
}

/// macOS mutes the track of an inactive Settings window. Keep the enabled
/// state legible even when the nonactivating input panel has keyboard focus.
struct SettingsSwitch: ToggleStyle {
    @Environment(\.controlSize) private var size
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate

    func makeBody(configuration: Configuration) -> some View {
        let compact = size == .mini
        let width: CGFloat = compact ? 27 : 34
        let height: CGFloat = compact ? 16 : 20
        return Button { configuration.isOn.toggle() } label: {
            HStack(spacing: compact ? 0 : 8) {
                if !compact {
                    configuration.label
                    Spacer(minLength: 2)
                }
                Capsule().fill(configuration.isOn ? Color.accentColor : Color.secondary.opacity(0.32))
                    .frame(width: width, height: height)
                    .overlay(alignment: configuration.isOn ? .leading : .trailing) {
                        if differentiate {
                            Image(systemName: configuration.isOn ? "checkmark" : "minus")
                                .font(.system(size: 8, weight: .bold)).foregroundStyle(.white).padding(4)
                        }
                    }
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Capsule().fill(.white).frame(width: width * 0.55).padding(2)
                            .shadow(color: .black.opacity(0.14), radius: 1, y: 1)
                    }
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.14), value: configuration.isOn)
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain).opacity(enabled ? 1 : 0.5)
        .accessibilityRepresentation { Toggle(configuration).toggleStyle(.switch) }
    }
}

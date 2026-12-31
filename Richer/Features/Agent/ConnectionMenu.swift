import SwiftUI

struct ConnectionMenu: View {
    let store: ProviderStore
    let selected: ProviderConfig?
    var dictionary = false
    let session: TaskSession
    var showsAgents = false
    var select: (ProviderConfig) -> Void

    private func checked(_ config: ProviderConfig, _ model: String) -> Bool {
        return selected?.id == config.id && selected?.defaultModel == model
    }
    @State private var codexDetails = false
    @Environment(\.openSettings) private var openSettings

    private var title: String {
        guard let selected else { return String(localized: "Choose model") }
        return selected.label + (selected.defaultModel.isEmpty ? "" : " · " + selected.defaultModel)
    }

    @State private var choosing = false
    @State private var query = ""
    @State private var modelID = ""
    var body: some View {
        Button {
            query = ""
            customID = nil
            choosing = true
        } label: {
            PickerCaption(title: selected?.label ?? title, limit: 154).accessibilityLabel(title)
        }.buttonStyle(.plain)
            .windowPopover(isPresented: $choosing, arrowEdge: .bottom) {
                pickerContent
            }
            .windowPopover(isPresented: $codexDetails) {
                CodexSettings(session: session)
            }
            .help(title + (selected.map { " · " + $0.destination } ?? ""))

    }

    @State private var customID: UUID?
    private var accounts: [ProviderConfig] {
        store.providers.filter { $0.kind.isDictionaryKind == dictionary }
    }

    var needsSearch: Bool {
        let items = accounts
        return items.count > 5 || (!dictionary && items.contains { $0.modelChoices.count > 12 })
    }

    private func matches(_ config: ProviderConfig) -> Bool {
        query.isEmpty || (!dictionary && "Richer".localizedCaseInsensitiveContains(query)) || config.label.localizedCaseInsensitiveContains(query)
            || config.kind.displayName.localizedCaseInsensitiveContains(query)
    }

    private func row(_ config: ProviderConfig) -> some View {
        let active = selected?.id == config.id
        let current = (active ? selected?.defaultModel ?? config.defaultModel : config.defaultModel)
        let options = config.modelChoices.filter { matches(config) || $0.localizedCaseInsensitiveContains(query) }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button {
                    var choice = config
                    choice.defaultModel = current
                    choose(choice)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: active ? "checkmark" : "circle").foregroundStyle(.tint).frame(width: 18)
                        Text(verbatim: config.label).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            if !dictionary {
                HStack(spacing: 10) {
                    modelMenu(config, options: options, current: current)
                    if active, let selected, !selected.effortOptions.isEmpty {
                        Spacer(minLength: 0)
                        effortMenu(selected, defaults: config)
                    }
                }
            }
        }.padding(8).background(Color.accentColor.opacity(active ? 0.1 : 0), in: .rect(cornerRadius: 8))
    }

    private func effortMenu(_ model: ProviderConfig, defaults: ProviderConfig) -> some View {
        var base = defaults
        base.defaultModel = model.defaultModel
        let choice = session.chat.effortOverride(for: model)
        let title = model.directDeepSeek ? String(localized: "Thinking mode") : String(localized: "Reasoning effort")
        func display(_ level: ReasoningEffort) -> String {
            model.directDeepSeek && level == .automatic ? String(localized: "On (auto)") : level.title
        }
        let inherited = String(localized: "Default settings") + " · " + display(base.effort)
        return WindowMenu {
            Section(title) {
                Button {
                    session.setChatEffort(nil, for: model, store: store)
                } label: {
                    if choice == nil { Label(inherited, systemImage: "checkmark") }
                    else { Text(verbatim: inherited) }
                }
                Divider()
                ForEach(model.effortOptions, id: \.self) { level in
                    Button {
                        session.setChatEffort(level, for: model, store: store)
                    } label: {
                        if choice == level { Label(display(level), systemImage: "checkmark") }
                        else { Text(verbatim: display(level)) }
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: model.effort == .off ? "lightbulb.slash" : "lightbulb")
                Text(display(model.effort)).lineLimit(1)
                Image(systemName: "chevron.down").interfaceFont(.caption2)
            }.interfaceFont(.callout).foregroundStyle(choice == nil ? Color.secondary : Color.accentColor)
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel(title).accessibilityValue(display(model.effort))
            .help("Only affects this chat. Choose Default settings to reset.")
    }

    private func modelMenu(_ config: ProviderConfig, options: [String], current: String) -> some View {
        WindowMenu {
            let pinned = UserDefaults.standard.string(forKey:"richer.favorite." + config.id.uuidString)
            let recent = UserDefaults.standard.stringArray(forKey:"richer.recent." + config.id.uuidString) ?? []
            let top = ([pinned].compactMap { $0 } + recent.filter { $0 != pinned }).filter { options.contains($0) }
            ForEach(top + options.filter { !top.contains($0) }, id: \.self) { model in
                Button {
                    var choice = config
                    choice.defaultModel = model
                    choose(choice)
                } label: {
                    if model == pinned && !checked(config,model) { Label(model,systemImage:"pin") }
                    else if checked(config, model) { Label(model, systemImage: "checkmark") }
                    else { Text(verbatim: model) }
                }
            }
            if !current.isEmpty && options.contains(current) {
                Divider()
                Button(pinned == current ? "Unpin model" : "Pin current model") {
                    UserDefaults.standard.set(pinned == current ? nil : current,forKey:"richer.favorite." + config.id.uuidString)
                }
            }
            if options.isEmpty {
                Button("Providers") {
                    choosing = false
                    SettingsNavigator.shared.show(.init(pane: .providers), using: openSettings)
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(verbatim: current.isEmpty ? String(localized: "Choose model") : current)
                    .lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.down").interfaceFont(.caption2)
            }.interfaceFont(.callout).foregroundStyle(.tint)
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).padding(.leading, 26)
            .help("Available models")
    }

    @State private var installedAgents = [AgentEngine]()

    private func agentRow(_ config:ProviderConfig) -> some View {
        let active = selected?.kind == config.kind
        let current = (active ? selected ?? config : config)
        return VStack(alignment:.leading) {
            Button {
                if !active { choose(config) }
                else if config.kind == .codex { choosing = false; codexDetails = true }
                else {
                    modelID = current.defaultModel
                    customID = customID == config.id ? nil : config.id
                }
            } label: {
                HStack(spacing:8) {
                    if let engine = config.kind.engine { AgentIcon(engine:engine,size:18) }
                    Text(verbatim:config.label).fontWeight(.medium)
                    Spacer()
                    if active {
                        Text(verbatim:current.defaultModel.isEmpty ? String(localized:"CLI default") : current.defaultModel)
                            .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        Image(systemName:"checkmark").foregroundStyle(.tint)
                    }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            if active && customID == config.id {
                HStack {
                    TextField("Model ID",text:$modelID).textFieldStyle(.roundedBorder).onSubmit { useModel(current) }
                    Button("Use") { useModel(current) }
                    Button("CLI default") { var choice = current; choice.defaultModel = ""; choose(choice) }
                }
            }
        }.padding(.horizontal,8).padding(.vertical,6)
            .background(Color.accentColor.opacity(active ? 0.1 : 0),in:.rect(cornerRadius:8))
    }

    var pickerContent: some View {
        let matchingAgents = installedAgents.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) }
        let visible = accounts.filter { config in
            matches(config) || (!dictionary && config.modelChoices.contains { $0.localizedCaseInsensitiveContains(query) })
        }
        return VStack(alignment: .leading, spacing: 10) {
            if needsSearch || !query.isEmpty {
                TextField("Search models or accounts", text: $query).textFieldStyle(.roundedBorder)
            }
            if showsAgents, !dictionary, query.isEmpty || !visible.isEmpty {
                Button {
                    guard selected?.kind.engine != nil else { return }
                    if let provider = store.activeProvider {
                        choose(provider)
                    } else {
                        session.override = nil
                        session.codexOptions = CodexOptions()
                        choosing = false
                    }
                } label: {
                    HStack(spacing:8) {
                        AgentIcon(engine:.richer,size:18)
                        Text(verbatim:"Richer").fontWeight(.medium)
                        Spacer()
                    }.padding(.horizontal,8).padding(.vertical,6).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            if visible.isEmpty {
                if !query.isEmpty && matchingAgents.isEmpty { Text("No matching connections").foregroundStyle(.secondary) }
            } else {
                if visible.count <= 3 {
                    VStack(spacing: 4) { ForEach(visible) { config in row(config) } }
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 4) { ForEach(visible) { config in row(config) } }
                    }.frame(height: 236)
                }
            }
            if showsAgents, !dictionary {
                if !visible.isEmpty && !matchingAgents.isEmpty { Divider() }
                VStack(spacing:2) {
                    ForEach(matchingAgents) { engine in
                        if let configuration = store.configuration(engine) {
                            agentRow(configuration)
                        }
                    }
                }
                    .task {
                        // One inventory per presentation, independent of the query.
                        let found = await Task.detached(priority:.userInitiated) {
                            let paths = LocalAgent.searchPaths()
                            return AgentEngine.allCases.filter { $0.local?.find(in:paths,apps:[]) != nil }
                        }.value
                        if !Task.isCancelled && installedAgents != found { installedAgents = found }
                    }
            }

            if accounts.isEmpty && query.isEmpty {
                if dictionary {
                    Button("Connect Eudic…") { connectDictionary() }
                } else {
                    Button("Providers") {
                        choosing = false
                        SettingsNavigator.shared.show(.init(pane:.providers),using:openSettings)
                    }
                }
            }
        }.buttonStyle(.link).padding(16).frame(width: 338).fixedSize(horizontal: false, vertical: true)
    }

    private func choose(_ config: ProviderConfig) {
        if !config.defaultModel.isEmpty {
            let key = "richer.recent." + config.id.uuidString
            let previous = UserDefaults.standard.stringArray(forKey:key) ?? []
            UserDefaults.standard.set([config.defaultModel] + previous.filter { $0 != config.defaultModel }.prefix(3),forKey:key)
        }
        choosing = false
        select(config)
    }

    private func useModel(_ config: ProviderConfig) {
        let id = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return }
        var choice = config
        choice.defaultModel = id
        choose(choice)
    }

    private func connectDictionary() {
        choosing = false
        let draft = ProviderDraft.new(.eudic)
        let task = session.chat.id
        let callback = select
        SettingsNavigator.shared.show(.init(pane:.providers,provider:draft,saved:{ [weak session] config in
            guard task == session?.chat.id, session?.running != true,
                  config.kind.isDictionaryKind else { return }
            callback(config)
        }),using:openSettings)
    }
}

struct PickerCaption: View {
    let title: String
    let limit: CGFloat
    @State private var hovered = false
    var body: some View {
        HStack(spacing: 5) {
            Text(title).lineLimit(1).truncationMode(.middle)
            Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
        }
        .foregroundStyle(hovered ? Color.primary : .secondary).frame(height: 30)
        .onHover { hovered = $0 }
        .frame(maxWidth: limit, alignment: .leading).fixedSize(horizontal: true, vertical: false)
        .contentShape(.rect)
    }
}

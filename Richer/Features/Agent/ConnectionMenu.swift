import SwiftUI

struct ConnectionMenu: View {
    let store: ProviderStore
    let selected: ProviderConfig?
    var dictionary = false
    var codexSession: TaskSession? = nil
    var canSetCodexDefault = false
    var selection: InputViewModel? = nil
    var select: (ProviderConfig) -> Void

    private var multiple: Bool { selection?.multipleModels == true }
    private func checked(_ config: ProviderConfig, _ model: String) -> Bool {
        if multiple {
            return selection?.selectedModels.contains { $0.id == config.id && $0.defaultModel == model } == true
        }
        return selected?.id == config.id && selected?.defaultModel == model
    }
    @State private var codexDetails = false
    @Environment(\.openSettings) private var openSettings
    @State private var removing: ProviderConfig?

    private var title: String {
        if let selection, !selection.extraModels.isEmpty {
            return String(localized: "\(selection.extraModels.count + 1) Models")
        }
        guard let selected else { return String(localized: "Choose model") }
        return selected.label + (selected.defaultModel.isEmpty ? "" : " · " + selected.defaultModel)
    }

    @State private var choosing = false
    @State private var query = ""
    @State private var modelID = ""
    @State private var refreshing = false
    @State private var refreshMessage = ""
    var body: some View {
        Button {
            query = ""
            refreshMessage = ""
            customID = nil
            choosing = true
        } label: {
            AccentMenuLabel(title: title, limit: 210)
        }.buttonStyle(.plain)
            .windowPopover(isPresented: $choosing, arrowEdge: .bottom) {
                pickerContent
            }
            .windowPopover(isPresented: $codexDetails) {
                if let codexSession { CodexSettings(session: codexSession) }
            }
            .help(selected?.destination ?? String(localized: "Choose model"))
            .confirmationDialog(
                "Remove connection from this Mac?",
                isPresented: Binding(
                    get: { removing != nil }, set: { if !$0 { removing = nil } }
                ), presenting: removing
            ) { config in
                Button("Remove", role: .destructive) { store.remove(config.id) }
            }
    }

    @State private var customID: UUID?
    private var accounts: [ProviderConfig] {
        store.providers.filter { $0.kind.isDictionaryKind == dictionary }
    }

    func models(for config: ProviderConfig) -> [String] {
        var list = config.modelChoices
        if multiple, let selection {
            for item in selection.extraModels where item.id == config.id && !list.contains(item.defaultModel) {
                list.append(item.defaultModel)
            }
        }
        guard let selected, selected.id == config.id, !selected.defaultModel.isEmpty,
              !list.contains(selected.defaultModel) else { return list }
        return [selected.defaultModel] + list
    }

    var needsSearch: Bool {
        let items = accounts
        return items.count > 5 || (!dictionary && items.contains { models(for: $0).count > 12 })
    }

    private func matches(_ config: ProviderConfig) -> Bool {
        query.isEmpty || config.label.localizedCaseInsensitiveContains(query)
            || config.kind.displayName.localizedCaseInsensitiveContains(query)
    }

    private func row(_ config: ProviderConfig) -> some View {
        let picked = selection?.selectedModels.filter { $0.id == config.id } ?? []
        let active = selected?.id == config.id || !picked.isEmpty
        let current = picked.first?.defaultModel ?? (active ? selected?.defaultModel ?? config.defaultModel : config.defaultModel)
        let options = models(for: config).filter { matches(config) || $0.localizedCaseInsensitiveContains(query) }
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
                WindowMenu {
                    if !dictionary {
                        Button("Enter model ID…") {
                            modelID = current
                            customID = config.id
                        }
                        if config.kind == .chatgpt {
                            Button("Refresh models") { refresh(config) }.disabled(refreshing || config.keychainKeyId == nil)
                        }
                        Divider()
                    }
                    Button("Edit connection…") { edit(config) }
                    if store.canRemove(config.id) {
                        Button("Remove connection…", role: .destructive) {
                            choosing = false
                            removing = config
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }.menuStyle(.borderlessButton).fixedSize().menuIndicator(.hidden)
                    .accessibilityLabel("Edit connection…")
            }
            if !dictionary {
                if multiple && !options.isEmpty {
                    ForEach(options, id: \.self) { model in
                        let on = checked(config, model)
                        Button {
                            var choice = config
                            choice.defaultModel = model
                            choose(choice)
                        } label: {
                            HStack {
                                Image(systemName: on ? "checkmark.square.fill" : "square")
                                    .foregroundStyle(on ? Color.accentColor : .secondary)
                                Text(verbatim: model).lineLimit(1).truncationMode(.middle)
                                Spacer()
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).padding(.leading, 24)
                            .accessibilityAddTraits(on ? .isSelected : [])
                    }
                } else {
                    modelMenu(config, options: options, current: current)
                }
                if customID == config.id {
                    HStack {
                        TextField("Model ID", text: $modelID).textFieldStyle(.roundedBorder)
                            .onSubmit { useModel(config) }
                        Button("Use") { useModel(config) }
                            .disabled(modelID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        Button { customID = nil } label: { Image(systemName: "xmark") }.help("Cancel")
                    }
                }
            }
        }.padding(8).background(Color.accentColor.opacity(active ? 0.1 : 0), in: .rect(cornerRadius: 8))
    }

    private func modelMenu(_ config: ProviderConfig, options: [String], current: String) -> some View {
        WindowMenu {
            ForEach(options, id: \.self) { model in
                Button {
                    var choice = config
                    choice.defaultModel = model
                    choose(choice)
                } label: {
                    if checked(config, model) { Label(model, systemImage: "checkmark") }
                    else { Text(verbatim: model) }
                }
            }
            if options.isEmpty {
                Button("Enter model ID…") { modelID = current; customID = config.id }
            }
        } label: {
            HStack(spacing: 5) {
                Text(verbatim: current.isEmpty ? String(localized: "Choose model") : current)
                    .lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.down").font(.caption2)
            }.font(.callout).foregroundStyle(.tint)
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).padding(.leading, 26)
            .help("Available models")
    }

    @State private var installedAgents = [AgentEngine]()

    private func agentRow(_ config:ProviderConfig) -> some View {
        let picked = selection?.selectedModels.first { $0.kind == config.kind }
        let active = selected?.kind == config.kind || picked != nil
        let current = picked ?? (active ? selected ?? config : config)
        return VStack(alignment:.leading) {
            Button {
                if multiple { choose(current) }
                else if !active { choose(config) }
                else if config.kind == .codex { choosing = false; codexDetails = true }
                else {
                    modelID = current.defaultModel
                    customID = customID == config.id ? nil : config.id
                }
            } label: {
                HStack(spacing:8) {
                    if active { Image(systemName:"checkmark").foregroundStyle(.tint).frame(width:18) }
                    else if let engine = config.kind.engine { AgentIcon(engine:engine,size:18) }
                    Text(verbatim:config.label).fontWeight(.medium)
                    Spacer()
                    if active {
                        Text(verbatim:current.defaultModel.isEmpty ? String(localized:"CLI default") : current.defaultModel)
                            .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        if !multiple { Image(systemName:"chevron.right").font(.caption).foregroundStyle(.secondary) }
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
            matches(config) || (!dictionary && models(for: config).contains { $0.localizedCaseInsensitiveContains(query) })
        }
        return VStack(alignment: .leading, spacing: 10) {
            if let selection, !dictionary {
                HStack {
                    Toggle("Select multiple models", isOn: Binding(
                        get: { selection.multipleModels },
                        set: { if $0 { selection.multipleModels = true } else { selection.clearModels() } }
                    )).toggleStyle(.checkbox)
                    Spacer()
                    if multiple { Button("Done") { choosing = false }.buttonStyle(.bordered) }
                }
                Divider()
            }
            if needsSearch || !query.isEmpty {
                TextField("Search models or accounts", text: $query).textFieldStyle(.roundedBorder)
            }
            if codexSession != nil, !dictionary {
                VStack(spacing:2) {
                    ForEach(matchingAgents) { engine in
                        if let configuration = store.configuration(engine) {
                            agentRow(configuration)
                        }
                    }
                }
                Divider()
                    .task {
                        // One inventory per presentation, independent of the query.
                        let found = await Task.detached(priority:.userInitiated) {
                            let paths = LocalAgent.searchPaths()
                            return AgentEngine.allCases.filter { $0.local?.find(in:paths,apps:[]) != nil }
                        }.value
                        if !Task.isCancelled && installedAgents != found { installedAgents = found }
                    }
            }
            if codexSession != nil && !dictionary && query.isEmpty {
                if visible.isEmpty, let codexSession, selected?.kind.engine != nil {
                    Button("Richer") {
                        codexSession.override = nil
                        codexSession.codexOptions = CodexOptions()
                        choosing = false
                    }
                } else {
                    Text(verbatim:"Richer").font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                }
            }
            if visible.isEmpty {
                if !query.isEmpty && matchingAgents.isEmpty { Text("No matching connections").foregroundStyle(.secondary) }
            } else {
                if !multiple && visible.count <= 3 {
                    VStack(spacing: 4) { ForEach(visible) { config in row(config) } }
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 4) { ForEach(visible) { config in row(config) } }
                    }.frame(height: 236)
                }
                Divider()
            }
            if refreshing { ProgressView().controlSize(.small) }
            if !refreshMessage.isEmpty { Text(refreshMessage).font(.caption).foregroundStyle(.secondary) }

            if dictionary {
                Button("Connect Eudic…") { create(.eudic) }
            } else {
                Button {
                    create(.chatgpt)
                } label: {
                    Label("Sign in with ChatGPT…", systemImage: "person.crop.circle")
                }
                Button {
                    create(.openai)
                } label: {
                    Label("Add API token…", systemImage: "key")
                }
                Button {
                    create(.ollama)
                } label: {
                    Label("Connect Ollama…", systemImage: "desktopcomputer")
                }
            }
            if let selected, !multiple, !dictionary, selected.kind.engine == nil || canSetCodexDefault {
                Divider()
                Button("Use as default") {
                    if let engine = selected.kind.engine {
                        store.useAgent(engine,model:selected.defaultModel)
                        choosing = false
                        return
                    }
                    guard var current = store.providers.first(where: { $0.id == selected.id }) else { return }
                    if current.defaultModel != selected.defaultModel, !current.defaultModel.isEmpty,
                        !(current.availableModels ?? []).contains(current.defaultModel)
                    {
                        current.availableModels = (current.availableModels ?? []) + [current.defaultModel]
                    }
                    current.defaultModel = selected.defaultModel
                    store.update(current)
                    store.setActive(current.id)
                    if canSetCodexDefault { store.defaultAgent = .richer }
                    choosing = false
                }
            }
        }.buttonStyle(.link).padding(16).frame(width: 310).fixedSize(horizontal: false, vertical: true)
    }

    private func choose(_ config: ProviderConfig) {
        if !multiple { choosing = false }
        select(config)
    }

    private func create(_ kind: ProviderKind) {
        choosing = false
        var draft = ProviderDraft.new()
        draft.kind = kind
        draft.label = kind.displayName
        draft.baseURL = ProviderConfig.defaultBaseURL(for: kind)
        draft.defaultModel = kind.defaultModels.first ?? ""
        configure(draft)
    }

    private func refresh(_ config: ProviderConfig) {
        guard !refreshing, let account = config.keychainKeyId else { return }
        refreshing = true
        refreshMessage = ""
        Task { @MainActor in
            defer { refreshing = false }
            do {
                let models = try await ChatGPTAuth.shared.models(account: account)
                guard !models.isEmpty else { throw TaskIssue("No models returned. Enter a model ID manually.") }
                store.cacheModels(models.map(\.id), for: config)
                refreshMessage = String(localized: "Model list updated.")
            } catch { refreshMessage = error.localizedDescription }
        }
    }

    private func useModel(_ config: ProviderConfig) {
        let id = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return }
        var choice = config
        choice.defaultModel = id
        choose(choice)
    }

    private func edit(_ config: ProviderConfig) {
        choosing = false
        configure(ProviderDraft(from:config))
    }

    private func configure(_ draft: ProviderDraft) {
        let task = codexSession?.chat.id
        let callback = select
        let isDictionary = dictionary
        SettingsNavigator.shared.show(.init(pane:.providers,provider:draft,saved:{ [weak codexSession] config in
            guard task == codexSession?.chat.id, codexSession?.running != true,
                  isDictionary == config.kind.isDictionaryKind else { return }
            callback(config)
        }),using:openSettings)
    }
}

struct AccentMenuLabel: View {
    let title: String
    let limit: CGFloat
    var body: some View {
        HStack(spacing: 5) {
            Text(title).lineLimit(1).truncationMode(.middle)
            Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
        }
        .foregroundStyle(Color.accentColor).frame(height: 30)
        .frame(maxWidth: limit, alignment: .leading).fixedSize(horizontal: true, vertical: false)
        .contentShape(.rect)
    }
}

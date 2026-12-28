import SwiftUI

struct ConnectionMenu: View {
    let store: ProviderStore
    let selected: ProviderConfig?
    var dictionary = false
    var codexSession: TaskSession? = nil
    var canSetCodexDefault = false
    var select: (ProviderConfig) -> Void
    @State private var codexDetails = false
    @State private var draft = ProviderDraft.new()
    @State private var editing = false
    @State private var showing = false
    @State private var failure = ""
    @State private var removing: ProviderConfig?

    private var title: String {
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
            .popover(isPresented: $choosing, arrowEdge: .bottom) {
                pickerContent
            }
            .popover(isPresented: $codexDetails) {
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
            .sheet(isPresented: $showing) {
                VStack {
                    ProviderForm(
                        draft: $draft, isEditing: editing, onSave: save,
                        onSetActive: { store.setActive(draft.id) }, store: store).id(draft.id)
                    HStack {
                        Text(failure).foregroundStyle(.red)
                        Spacer()
                        Button("Cancel") { showing = false }.keyboardShortcut(.cancelAction)
                    }.padding()
                }.frame(width: 530, height: 490).richerSurface()
            }
    }

    @State private var customID: UUID?
    private var accounts: [ProviderConfig] {
        store.providers.filter { $0.kind.isDictionaryKind == dictionary }
    }

    func models(for config: ProviderConfig) -> [String] {
        let list = config.modelChoices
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
        let active = selected?.id == config.id
        let current = active ? selected?.defaultModel ?? config.defaultModel : config.defaultModel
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
                Menu {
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
                    Button("Remove connection…", role: .destructive) {
                        choosing = false
                        removing = config
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }.menuStyle(.borderlessButton).fixedSize().menuIndicator(.hidden)
                    .accessibilityLabel("Edit connection…")
            }
            if !dictionary {
                Menu {
                    ForEach(options, id: \.self) { model in
                        Button {
                            var choice = config
                            choice.defaultModel = model
                            choose(choice)
                        } label: {
                            if model == current { Label(model, systemImage: "checkmark") }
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

    var pickerContent: some View {
        let visible = accounts.filter { config in
            matches(config) || (!dictionary && models(for: config).contains { $0.localizedCaseInsensitiveContains(query) })
        }
        return VStack(alignment: .leading, spacing: 10) {
            if needsSearch || !query.isEmpty {
                TextField("Search models or accounts", text: $query).textFieldStyle(.roundedBorder)
            }
            if let codexSession, !dictionary, CodexServer.executable != nil,
               query.isEmpty || "Codex".localizedCaseInsensitiveContains(query) {
                let active = selected?.kind == .codex
                HStack {
                    Button {
                        if active { choosing = false; codexDetails = true }
                        else { choose(.codex(store.codexDefaultModel)) }
                    } label: {
                        HStack(spacing:8) {
                            Image(systemName:active ? "checkmark" : "terminal").foregroundStyle(.tint).frame(width:18)
                            Text("Codex").fontWeight(.medium)
                            Spacer()
                            if active, let selected {
                                Text(verbatim: selected.defaultModel.isEmpty ? String(localized:"CLI default") : selected.defaultModel)
                                    .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            } else { Text("Local CLI").foregroundStyle(.secondary) }
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    Button {
                        if !active { select(.codex(store.codexDefaultModel)) }
                        choosing = false
                        codexDetails = true
                    } label: { Image(systemName:"slider.horizontal.3") }
                        .buttonStyle(.plain).help("Codex settings").accessibilityLabel("Codex settings")
                        .disabled(codexSession.running)
                }.padding(8).background(Color.accentColor.opacity(active ? 0.1 : 0), in: .rect(cornerRadius:8))
                Divider()
            }
            if codexSession != nil && !dictionary && query.isEmpty {
                if visible.isEmpty, let codexSession, selected?.kind == .codex {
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
                if !query.isEmpty { Text("No matching connections").foregroundStyle(.secondary) }
            } else {
                if visible.count <= 3 {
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
            if let selected, !dictionary, selected.kind != .codex || canSetCodexDefault {
                Divider()
                Button("Use as default") {
                    if selected.kind == .codex {
                        store.inputCodexModel = selected.defaultModel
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
        choosing = false
        select(config)
    }

    private func create(_ kind: ProviderKind) {
        choosing = false
        draft = .new()
        draft.kind = kind
        draft.label = kind.displayName
        draft.baseURL = ProviderConfig.defaultBaseURL(for: kind)
        draft.defaultModel = kind.defaultModels.first ?? ""
        editing = false
        showing = true
        failure = ""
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
        failure = ""
        draft = ProviderDraft(from: config)
        editing = true
        showing = true
    }

    private func save(_ d: ProviderDraft) {
        do {
            let config = try d.persist(in: store)
            draft = ProviderDraft(from: config)
            if dictionary == d.kind.isDictionaryKind { select(config) }
            showing = false
        } catch { failure = error.localizedDescription }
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

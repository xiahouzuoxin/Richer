import SwiftUI

struct ConnectionMenu: View {
    let store: ProviderStore
    let selected: ProviderConfig?
    var dictionary = false
    var select: (ProviderConfig) -> Void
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
    private var filtered: [ProviderConfig] {
        store.providers.filter {
            $0.kind.isDictionaryKind == dictionary
                && (query.isEmpty
                    || ([$0.label, $0.kind.displayName] + $0.modelChoices)
                        .joined(separator: " ").localizedCaseInsensitiveContains(query))
        }
    }
    var body: some View {
        Button {
            query = ""
            refreshMessage = ""
            modelID = selected?.defaultModel ?? ""
            choosing = true
        } label: {
            AccentMenuLabel(title: title, limit: 210)
        }.buttonStyle(.plain)
            .popover(isPresented: $choosing, arrowEdge: .bottom) {
                pickerContent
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

    var pickerContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Search models or accounts", text: $query).textFieldStyle(.roundedBorder)
            if let selected, !dictionary,
                let config = store.providers.first(where: { $0.id == selected.id })
            {
                HStack {
                    TextField("Model ID", text: $modelID).textFieldStyle(.roundedBorder)
                        .onSubmit { useModel(config) }
                    Button("Use") { useModel(config) }
                        .disabled(modelID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                HStack {
                    Menu("Available models") {
                        ForEach(config.modelChoices, id: \.self) { model in
                            Button(model) {
                                modelID = model
                                useModel(config)
                            }
                        }
                        if config.kind == .chatgpt {
                            Divider()
                            Button("Refresh models") { refresh(config) }.disabled(refreshing)
                        }
                    }.menuStyle(.borderlessButton)
                    if config.kind == .chatgpt {
                        if refreshing { ProgressView().controlSize(.small) }
                        else {
                            Button { refresh(config) } label: { Image(systemName: "arrow.clockwise") }
                                .help("Refresh models").accessibilityLabel("Refresh models")
                        }
                    }
                    Button("Edit connection…") { edit(config) }
                }
                if !refreshMessage.isEmpty { Text(refreshMessage).font(.caption).foregroundStyle(.secondary) }
                Divider()
            }
            if filtered.isEmpty {
                Text("No matching connections").foregroundStyle(.secondary).padding(.vertical, 6)
            } else {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(filtered) { config in
                            HStack {
                                Button {
                                    var choice = config
                                    if let selected, selected.id == config.id {
                                        choice.defaultModel = selected.defaultModel
                                    }
                                    choose(choice)
                                } label: {
                                    HStack {
                                        Image(systemName: selected?.id == config.id ? "checkmark" : "circle")
                                            .foregroundStyle(.tint).frame(width: 18)
                                        VStack(alignment: .leading) {
                                            Text(config.label).fontWeight(.medium)
                                            Text(
                                                (selected?.id == config.id ? selected?.defaultModel : nil)
                                                    ?? config.defaultModel
                                            )
                                            .foregroundStyle(.secondary).font(.callout)
                                        }
                                        Spacer()
                                    }.lineLimit(1).contentShape(Rectangle())
                                }.buttonStyle(.plain)
                                Menu {
                                    if !dictionary {
                                        ForEach(
                                            config.modelChoices,
                                            id: \.self
                                        ) { model in
                                            Button(model) {
                                                var copy = config
                                                copy.defaultModel = model
                                                choose(copy)
                                            }
                                        }
                                        Divider()
                                    }
                                    Button("Edit connection…") {
                                        edit(config)
                                    }
                                    Button("Remove connection…", role: .destructive) {
                                        choosing = false
                                        removing = config
                                    }
                                } label: {
                                    Image(systemName: "ellipsis.circle")
                                }
                                .menuStyle(.borderlessButton).fixedSize().menuIndicator(.hidden)
                            }.padding(8).background(
                                Color.accentColor.opacity(selected?.id == config.id ? 0.1 : 0),
                                in: .rect(cornerRadius: 8))
                        }
                    }
                }.frame(height: min(210, CGFloat(filtered.count * 55)))
            }
            Divider()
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
            if let selected, !dictionary {
                Divider()
                Button("Use as default") {
                    guard var current = store.providers.first(where: { $0.id == selected.id }) else { return }
                    if current.defaultModel != selected.defaultModel, !current.defaultModel.isEmpty,
                        !(current.availableModels ?? []).contains(current.defaultModel)
                    {
                        current.availableModels = (current.availableModels ?? []) + [current.defaultModel]
                    }
                    current.defaultModel = selected.defaultModel
                    store.update(current)
                    store.setActive(current.id)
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
                refreshMessage = String(localized: "Updated. Choose a model from Available models.")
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

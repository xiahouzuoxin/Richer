import SwiftUI

struct ConnectionMenu: View {
    let store: ProviderStore
    let selected: ProviderConfig?
    var dictionary = false
    var compact = false
    var select: (ProviderConfig) -> Void
    @State private var draft = ProviderDraft.new()
    @State private var editing = false
    @State private var showing = false
    @State private var failure = ""
    @State private var removing: ProviderConfig?

    private var title: String {
        if compact { return String(localized: "Model") }
        guard let selected else { return String(localized: "Choose model") }
        return selected.label + (selected.defaultModel.isEmpty ? "" : " · " + selected.defaultModel)
    }

    var body: some View {
        Menu {
            ForEach(store.providers.filter { $0.kind.isDictionaryKind == dictionary }) { config in
                Menu(config.label + " · " + config.kind.displayName) {
                    Button(config.defaultModel.isEmpty ? config.label : config.defaultModel) { select(config) }
                    ForEach(config.kind.defaultModels.filter { $0 != config.defaultModel }, id: \.self) { name in
                        Button(name) {
                            var copy = config
                            copy.defaultModel = name
                            select(copy)
                        }
                    }
                    Button("Edit connection…") {
                        failure = ""
                        draft = ProviderDraft(from: config)
                        editing = true
                        showing = true
                    }
                    Button("Remove connection…", role: .destructive) { removing = config }
                }
            }
            Divider()
            if dictionary {
                Button("Connect Eudic…") { create(.eudic) }
            } else {
                Button("Sign in with ChatGPT…") { create(.chatgpt) }
                Button("Add API token…") { create(.openai) }
                Button("Connect Ollama…") { create(.ollama) }
            }
            if let selected, !dictionary {
                Divider()
                Button("Use as default") {
                    store.update(selected)
                    store.setActive(selected.id)
                }
            }
        } label: {
            AccentMenuLabel(title: title, limit: compact ? 84 : 210)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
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
                    draft: $draft, isEditing: editing, onSave: save, onSetActive: { store.setActive(draft.id) })
                HStack {
                    Text(failure).foregroundStyle(.red)
                    Spacer()
                    Button("Cancel") { showing = false }.keyboardShortcut(.cancelAction)
                }.padding()
            }.frame(width: 530, height: 490)
        }
    }

    private func create(_ kind: ProviderKind) {
        draft = .new()
        draft.kind = kind
        draft.label = kind.displayName
        draft.baseURL = ProviderConfig.defaultBaseURL(for: kind)
        draft.defaultModel = kind.defaultModels.first ?? ""
        editing = false
        showing = true
        failure = ""
    }

    private func save(_ d: ProviderDraft) {
        let config = d.toConfig()
        if d.kind.requiresAPIKey || d.kind == .ollama {
            guard let url = URL(string: config.baseURL), let host = url.host,
                url.scheme == "https" || (url.scheme == "http" && ["127.0.0.1", "localhost", "[::1]"].contains(host))
            else {
                failure = "Use HTTPS or localhost."
                return
            }
        }
        if d.kind.isLLMKind && d.defaultModel.isEmpty {
            failure = "Choose a model."
            return
        }
        if d.kind.requiresAPIKey && (d.apiKey ?? "").isEmpty {
            failure = "Enter a token."
            return
        }
        if let key = d.apiKey, !key.isEmpty, let account = d.keychainKeyId,
            !KeychainStore.shared.save(key, account: account)
        {
            failure = "Cannot save to Keychain."
            return
        }
        if editing { store.update(config) } else { store.add(config) }
        if dictionary == d.kind.isDictionaryKind { select(config) }
        showing = false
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

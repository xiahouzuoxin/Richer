import SwiftUI

extension ProviderKind {
    static let subscriptionChoices:[ProviderKind] = [.chatgpt,.kimiCode,.qwenPlan,.miniMaxPlan]
    static let apiChoices:[ProviderKind] = [.claude,.openai,.openRouter,.openaiCompatible,.zhipu,.qwen,.deepseek]
}

struct ProvidersSettingsView: View {
    @Environment(Coordinator.self) private var coordinator
    @State private var selectedID: UUID?
    @State private var failure = ""
    @State private var draft: ProviderDraft = .new(.chatgpt)
    var initial: ProviderDraft? = nil
    var saved: ((ProviderConfig) -> Void)? = nil

    var body: some View {
        @Bindable var providerStore = coordinator.providerStore

        HStack(spacing: 0) {
            VStack(spacing: 0) {
                List(selection: $selectedID) {
                    ForEach(providerStore.providers) { p in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(p.label).lineLimit(1).truncationMode(.tail).help(p.label)
                                Text(p.kind.displayName)
                                    .interfaceFont(.caption).lineLimit(1).truncationMode(.middle).foregroundStyle(selectedID == p.id ? Color.white.opacity(0.86) : .secondary)
                            }
                        }
                        .settingsSelection(selectedID == p.id)
                        .tag(p.id)
                    }.onMove(perform: providerStore.move)
                    if !providerStore.providers.contains(where:{ $0.kind == .eudic }) {
                        let entry = providerStore.eudicSetup
                        Label(entry.label, systemImage:"book").lineLimit(1)
                            .settingsSelection(selectedID == entry.id).tag(entry.id)
                    }
                }
                .listStyle(.inset).scrollContentBackground(.hidden)

                Divider()
                HStack {
                    Button {
                        let new = ProviderDraft.new(.chatgpt)
                        draft = new
                        selectedID = nil
                    } label: {
                        Image(systemName: "plus")
                    }
                    Button {
                        if let id = selectedID {
                            providerStore.remove(id)
                            selectedID = nil
                            draft = .new(.chatgpt)
                        }
                    } label: {
                        Image(systemName: "minus")
                    }
                    .disabled(selectedID.map(providerStore.canRemove) != true)
                    Spacer()
                    ReorderButtons(index: providerStore.providers.firstIndex { $0.id == selectedID },
                                   count: providerStore.providers.count, move: providerStore.move)
                }
                .buttonStyle(.borderless)
                .padding(.horizontal, 12).frame(height: 52)
            }.frame(width: 175)

            Divider()

            ProviderForm(
                draft: $draft,
                isEditing: selectedID != nil,
                onSave: { savedDraft in
                    saveDraft(savedDraft, providerStore: providerStore)
                },
                store: providerStore
            )
            .id(draft.id).frame(maxWidth: .infinity)
        }
        .onAppear {
            if let initial {
                draft = initial
                selectedID = providerStore.providers.first { $0.id == initial.id }?.id
            } else if selectedID == nil, let active = providerStore.activeProvider {
                selectedID = active.id
                draft = ProviderDraft(from: active)
            }
        }
        .alert(
            failure, isPresented: Binding(get: { !failure.isEmpty }, set: { if !$0 { failure = "" } })
        ) { Button("OK") {} }
        .onChange(of: selectedID) { _, newID in
            if let id = newID, let provider = providerStore.providers.first(where: { $0.id == id }) {
                draft = ProviderDraft(from: provider)
            } else if newID == providerStore.eudicSetup.id {
                draft = ProviderDraft(from:providerStore.eudicSetup)
            }
        }
    }

    private func saveDraft(_ d: ProviderDraft, providerStore: ProviderStore) {
        do {
            let cfg = try d.persist(in: providerStore)
            selectedID = cfg.id
            draft = ProviderDraft(from: cfg)
            if initial?.id == cfg.id { saved?(cfg) }
        } catch { failure = error.localizedDescription }
    }
}

struct ProviderDraft {
    var id: UUID
    var kind: ProviderKind
    var label: String
    var baseURL: String
    var defaultModel: String
    var apiKey: String?
    var keychainKeyId: String?
    var availableModels: [String]?
    // Never included in ProviderConfig or preferences.
    var pendingRegistration: ChatGPTCredentials?
    private var savedURL: String?
    var canReuseKey: Bool { savedURL == baseURL && keychainKeyId != nil }
    var replacement: String { (apiKey ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }

    static func new(_ kind:ProviderKind = .openai) -> ProviderDraft {
        ProviderDraft(
            id: UUID(),
            kind: kind,
            label: kind.displayName,
            baseURL: ProviderConfig.defaultBaseURL(for: kind),
            defaultModel: kind.defaultModels.first ?? "",
            apiKey: nil,
            keychainKeyId: UUID().uuidString
        )
    }

    init(
        id: UUID, kind: ProviderKind, label: String, baseURL: String, defaultModel: String,
        apiKey: String?,
        keychainKeyId: String?
    ) {
        self.id = id
        self.kind = kind
        self.label = label
        self.baseURL = baseURL
        self.defaultModel = defaultModel
        self.apiKey = apiKey
        self.keychainKeyId = keychainKeyId
    }

    init(from cfg: ProviderConfig) {
        self.id = cfg.id
        self.kind = cfg.kind
        self.label = cfg.label
        self.baseURL = cfg.baseURL
        self.defaultModel = cfg.defaultModel
        self.keychainKeyId = cfg.keychainKeyId
        savedURL = cfg.baseURL
        availableModels = cfg.availableModels
        apiKey = nil
    }

    func toConfig() -> ProviderConfig {
        ProviderConfig(
            id: id,
            kind: kind,
            label: label,
            baseURL: baseURL,
            defaultModel: defaultModel.trimmingCharacters(in: .whitespacesAndNewlines),
            keychainKeyId: keychainKeyId, availableModels: availableModels
        )
    }

    @MainActor
    func persist(
        in store: ProviderStore,
        write: (String, String) -> Bool = {
            KeychainStore.shared.save($0, account: $1)
        }
    ) throws -> ProviderConfig {
        var config = toConfig()
        if kind == .openRouter && baseURL != ProviderConfig.defaultBaseURL(for:.openRouter) {
            throw LLMError.invalidEndpoint
        }
        if kind.requiresAPIKey || kind == .ollama { _ = try endpoint() }
        if kind.requiresAPIKey && replacement.isEmpty && !canReuseKey {
            throw TaskIssue(String(localized: "Enter a token for this endpoint."))
        }
        if kind == .chatgpt, let registration = pendingRegistration {
            if savedURL != nil {
                guard let current = store.providers.first(where: { $0.id == id }),
                    current.kind == .chatgpt, current.keychainKeyId == keychainKeyId else {
                    throw TaskIssue("Connection changed. Reopen this provider before signing in.")
                }
            }
            let account = UUID().uuidString
            let data = try JSONEncoder().encode(registration)
            guard let value = String(data: data, encoding: .utf8), write(value, "chatgpt." + account) else {
                throw TaskIssue(String(localized: "Cannot save to Keychain."))
            }
            config.keychainKeyId = account
        }
        if (kind.requiresAPIKey || kind == .eudic) && !replacement.isEmpty {
            let account = keychainKeyId ?? UUID().uuidString
            guard write(replacement, account) else {
                throw TaskIssue(String(localized: "Cannot save to Keychain."))
            }
            config.keychainKeyId = account
        }
        if let old = store.providers.first(where: { $0.id == id }) {
            if old.baseURL == baseURL && old.kind == kind {
                config.modelEfforts = old.modelEfforts
                config.thinkingDisabled = old.thinkingDisabled
            }
            config.normalizeCatalog()
            store.update(config)
        } else {
            store.add(config)
        }
        return config
    }

    func endpoint() throws -> URL {
        guard let url = URL(string: baseURL), let host = url.host, url.user == nil, url.password == nil,
            url.scheme == "https"
                || (url.scheme == "http" && ["localhost", "127.0.0.1", "[::1]"].contains(host))
        else { throw TaskIssue("Use HTTPS or localhost.") }
        return url
    }

    func tokenForTest() -> String {
        if !replacement.isEmpty { return replacement }
        guard canReuseKey, let account = keychainKeyId else { return "" }
        return KeychainStore.shared.read(account: account) ?? ""
    }
}

struct ProviderForm: View {
    @Binding var draft: ProviderDraft
    let isEditing: Bool
    let onSave: (ProviderDraft) -> Void
    @Environment(\.openSettings) private var openSettings
    var store: ProviderStore?

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Provider") {
                    LabeledContent("Provider type") {
                        Menu {
                            Section("Subscriptions") {
                                ForEach(ProviderKind.subscriptionChoices) { kind in providerItem(kind) }
                            }
                            Section("API") {
                                ForEach(ProviderKind.apiChoices) { kind in providerItem(kind) }
                            }
                            Section("Local") { providerItem(.ollama) }
                            Section("Dictionary") { providerItem(.eudic) }
                        } label: {
                            Text(verbatim:draft.kind.displayName).lineLimit(1)
                        }.fixedSize().disabled(authBusy || checking || isEditing)
                    }
                    TextField("Display name", text: $draft.label)
                    if draft.kind != .chatgpt && draft.kind != .openRouter {
                        TextField("Base URL", text: endpoint).lineLimit(1)
                    }
                    if draft.kind.isLLMKind {
                        if draft.kind == .kimiCode || draft.kind == .qwenPlan || draft.kind == .miniMaxPlan {
                            Text("Use your plan API key for interactive tasks. A regular API key uses separate billing.")
                                .interfaceFont(.caption).foregroundStyle(.secondary)
                        }
                        if draft.kind == .chatgpt, isEditing || chatGPTConnected {
                            HStack {
                                Button("Refresh models") { runChatGPTAction(signIn: false) }.disabled(authBusy)
                                if authBusy { ProgressView().controlSize(.small) }
                                else if let models = draft.availableModels {
                                    Text("\(models.count) models").interfaceFont(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        if !chatGPTStatus.isEmpty, draft.kind == .chatgpt {
                            Text(chatGPTStatus).interfaceFont(.caption).textSelection(.enabled)
                        }
                    }
                    if isEditing && draft.kind.isLLMKind && draft.replacement.isEmpty && draft.pendingRegistration == nil,
                       store?.providers.first(where:{ $0.id == draft.id }) == draft.toConfig() {
                        Button("Choose default model in Agents → Richer…") {
                            SettingsNavigator.shared.show(.init(pane:.agents,agent:.richer),using:openSettings)
                        }.buttonStyle(.link).interfaceFont(.caption)
                    }
                    if draft.kind.isLLMKind && !isEditing {
                        Text("After saving, choose your default model in Agents → Richer.")
                            .interfaceFont(.caption).foregroundStyle(.secondary)
                    }
                    if let note = draft.kind.freeTierNote {
                        Label(note, systemImage: "gift")
                            .interfaceFont(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if draft.kind == .chatgpt {
                    chatGPTAuthSection
                } else if draft.kind == .eudic {
                    eudicAuthSection
                } else if draft.kind.requiresAPIKey {
                    Section("Authentication") {
                        if draft.kind == .openRouter {
                            if authBusy {
                                HStack {
                                    ProgressView().controlSize(.small)
                                    Button("Cancel") { authTask?.cancel() }
                                }
                            } else {
                                Button("Connect OpenRouter…") { connectOpenRouter() }.disabled(checking)
                            }
                            Text("Use your OpenRouter credits. Connect in your browser or enter an API key.")
                                .interfaceFont(.caption).foregroundStyle(.secondary)
                        }
                        SecureField("API key", text: apiKey).disabled(authBusy)
                        if isEditing && draft.canReuseKey {
                            Text("Leave blank to keep the saved key.").interfaceFont(.caption).foregroundStyle(.secondary)
                        } else {
                            Text("Stored in macOS Keychain.").interfaceFont(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }.formStyle(.grouped).frame(maxWidth: .infinity, maxHeight: .infinity)
            if !checkStatus.isEmpty {
                Text(checkStatus).interfaceFont(.caption).lineLimit(2).help(checkStatus)
                    .padding(.horizontal, 16).padding(.bottom, 6)
            }
            Divider()
            HStack {
                if draft.kind.requiresAPIKey || draft.kind == .ollama {
                    Button("Test connection") { verify() }.disabled(checking || authBusy)
                }
                Spacer(minLength: 4)
                Button("Save") { onSave(draft) }
                    .keyboardShortcut("s", modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(
                        checking || authBusy
                            || (draft.kind == .chatgpt && !chatGPTConnected && !isEditing)
                    )
            }.padding(.horizontal, 12).frame(height: 52)
        }
        .onDisappear { authTask?.cancel() }
    }

    private func providerItem(_ kind:ProviderKind) -> some View {
        Button { newKind.wrappedValue = kind } label: {
            if draft.kind == kind { Label(kind.displayName,systemImage:"checkmark") }
            else { Text(verbatim:kind.displayName) }
        }
    }

    // Only explicit edits from controls may change credentials or invalidate the model list.
    // Loading another provider replaces the entire draft, including its kind and endpoint.
    private var newKind: Binding<ProviderKind> {
        Binding(get: { draft.kind }, set: { kind in
            guard !isEditing, draft.kind != kind else { return }
            let label = draft.label
            var next = ProviderDraft.new(kind)
            next.label = label.isEmpty || ProviderKind.allCases.map(\.displayName).contains(label) ? kind.displayName : label
            checkStatus = ""
            chatGPTStatus = ""
            chatGPTConnected = false
            chatGPTEmail = ""
            draft = next
        })
    }

    private var endpoint: Binding<String> {
        Binding(get: { draft.baseURL }, set: { value in
            guard value != draft.baseURL else { return }
            draft.baseURL = value
            draft.availableModels = nil
            checkStatus = ""
        })
    }

    private var apiKey: Binding<String> {
        Binding(get: { draft.apiKey ?? "" }, set: { value in
            draft.apiKey = value
            if !value.isEmpty { draft.availableModels = nil }
            checkStatus = ""
        })
    }

    @State private var checking = false
    @State private var checkStatus = ""

    private func verify() {
        let kind = draft.kind
        guard let base = try? draft.endpoint(), let host = base.host else {
            checkStatus = "Use HTTPS or localhost."
            return
        }
        let typed = draft.apiKey
        let token = kind.requiresAPIKey ? draft.tokenForTest() : ""
        guard !kind.requiresAPIKey || !token.isEmpty else {
            checkStatus = "Enter a token."
            return
        }
        var request = URLRequest(
            url: base.appendingPathComponent(kind == .ollama ? "api/tags" : "models"))
        request.timeoutInterval = 12
        if kind == .claude {
            request.setValue(token, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        } else if kind.requiresAPIKey {
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        }
        checking = true
        checkStatus = host
        let id = draft.id
        Task {
            defer { checking = false }
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                guard id == draft.id, kind == draft.kind, base.absoluteString == draft.baseURL,
                    typed == draft.apiKey
                else {
                    checkStatus = ""
                    return
                }
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                    let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                    let rows = json[kind == .ollama ? "models" : "data"] as? [[String: Any]]
                else {
                    throw TaskIssue("Cannot list models. Check credentials or enter the model ID manually.")
                }
                let models = Array(Set(rows.compactMap { $0[kind == .ollama ? "name" : "id"] as? String }))
                    .sorted()
                guard !models.isEmpty else { throw TaskIssue("No models returned.") }
                draft.availableModels = models
                if isEditing && draft.replacement.isEmpty { store?.cacheModels(models, for: draft.toConfig()) }
                if let first = models.first, draft.defaultModel.isEmpty || (!isEditing && !models.contains(draft.defaultModel)) {
                    draft.defaultModel = first
                }
                checkStatus = "Connected · " + host
            } catch { checkStatus = error.localizedDescription }
        }
    }

    @State private var authTask: Task<Void, Never>?
    @State private var authBusy = false
    @State private var chatGPTStatus = ""
    @State private var chatGPTConnected = false
    @State private var authOperationID = UUID()
    @State private var chatGPTEmail = ""

    private var chatGPTAuthSection: some View {
        Section("ChatGPT account") {
            Text(
                "Use your eligible ChatGPT plan. No API key required. Usage is subject to your plan and app limits."
            )
            .interfaceFont(.caption).foregroundStyle(.secondary)
            if !chatGPTEmail.isEmpty { Label(chatGPTEmail, systemImage: "person.crop.circle") }
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    runChatGPTAction(signIn: true)
                } label: {
                    if isEditing { Text("Reconnect ChatGPT…") }
                    else { Text("Continue with ChatGPT") }
                }.disabled(authBusy)
                if isEditing {
                    Text("Sign in through your browser. Save to use the new login without opening the old Keychain entry.")
                        .interfaceFont(.caption).foregroundStyle(.secondary)
                }
                if authBusy {
                    ProgressView().controlSize(.small)
                    Button("Cancel") { authTask?.cancel() }
                } else if isEditing && draft.pendingRegistration == nil {
                    Button("Sign out") { signOutChatGPT() }
                }
            }
            Link(
                "Manage ChatGPT usage and access",
                destination: URL(string: "https://chatgpt.com/#settings")!)
        }
    }

    private func connectOpenRouter() {
        guard !authBusy, draft.kind == .openRouter,
              draft.baseURL == ProviderConfig.defaultBaseURL(for:.openRouter) else { return }
        let id = draft.id
        let operation = UUID()
        authOperationID = operation
        authBusy = true
        checkStatus = ""
        authTask = Task { @MainActor in
            defer { if authOperationID == operation { authBusy = false } }
            do {
                let key = try await OpenRouterAuth.login()
                guard !Task.isCancelled, authOperationID == operation, draft.id == id,
                      draft.kind == .openRouter, draft.baseURL == ProviderConfig.defaultBaseURL(for:.openRouter) else { return }
                apiKey.wrappedValue = key
                checkStatus = String(localized:"Connected. Save to use this account.")
            } catch {
                if !Task.isCancelled && authOperationID == operation {
                    checkStatus = String(localized:"Could not connect OpenRouter. Try again or enter an API key.")
                }
            }
        }
    }

    private func runChatGPTAction(signIn: Bool) {
        let account = draft.keychainKeyId
        let providerID = draft.id
        let operationID = UUID()
        authOperationID = operationID
        authBusy = true
        chatGPTStatus = ""
        authTask = Task { @MainActor in
            defer { if authOperationID == operationID { authBusy = false } }
            do {
                let registration: ChatGPTCredentials?
                if signIn { registration = try await ChatGPTAuth.shared.register() }
                else { registration = draft.pendingRegistration }
                try Task.checkCancellation()
                guard draft.id == providerID, draft.kind == .chatgpt, authOperationID == operationID else { return }
                let models: [ChatGPTModel]
                if let registration, let token = registration.accessToken {
                    draft.pendingRegistration = registration
                    chatGPTEmail = registration.email
                    chatGPTConnected = true
                    if signIn { draft.availableModels = nil }
                    models = try await ChatGPTAuth.shared.models(token: token)
                } else if !signIn, let account {
                    models = try await ChatGPTAuth.shared.models(account: account)
                } else { throw TaskIssue("Reconnect ChatGPT to load models.") }
                try Task.checkCancellation()
                guard draft.id == providerID, draft.kind == .chatgpt, authOperationID == operationID else { return }
                guard !models.isEmpty else {
                    throw TaskIssue("No models returned. Enter a model ID manually.")
                }
                draft.availableModels = models.map(\.id)
                if isEditing && registration == nil { store?.cacheModels(models.map(\.id), for: draft.toConfig()) }
                if draft.defaultModel.isEmpty || (signIn && !models.contains(where: { $0.id == draft.defaultModel })) {
                    draft.defaultModel = models.first?.id ?? ""
                }
                chatGPTStatus = registration == nil ? "" : String(localized: "Connected. Save to use this account.")
            } catch is CancellationError {
                if authOperationID == operationID {
                    chatGPTStatus = String(localized: "Sign-in cancelled.")
                }
            } catch {
                if authOperationID == operationID { chatGPTStatus = error.localizedDescription }
            }
        }
    }

    private func signOutChatGPT() {
        guard let account = draft.keychainKeyId else { return }
        let operationID = UUID()
        authOperationID = operationID
        authBusy = true
        authTask = Task { @MainActor in
            defer {
                if authOperationID == operationID {
                    authBusy = false
                    chatGPTEmail = ""
                    chatGPTConnected = false
                    draft.availableModels = nil
                }
            }
            do {
                try await ChatGPTAuth.shared.signOut(account: account)
                if authOperationID == operationID { chatGPTStatus = String(localized: "Signed out.") }
            } catch {
                if authOperationID == operationID { chatGPTStatus = error.localizedDescription }
            }
        }
    }

    @State private var eudicTestState: EudicTestState = .idle

    private enum EudicTestState: Equatable {
        case idle
        case testing
        case ok([String])
        case failed(String)
    }

    @ViewBuilder
    private var eudicAuthSection: some View {
        Section("Account (optional)") {
            SecureField(
                "API token",
                text: Binding(
                    get: { draft.apiKey ?? "" },
                    set: {
                        draft.apiKey = $0
                        eudicTestState = .idle
                    }
                ))
            VStack(alignment: .leading, spacing: 4) {
                Text(
                    "Lookup works without a token. Sign in to enable wordbook sync with your Eudic account."
                )
                .interfaceFont(.caption).foregroundStyle(.secondary)
                Link(
                    "How to find your token (my.eudic.net/OpenAPI)",
                    destination: URL(string: "https://my.eudic.net/OpenAPI/")!
                )
                .interfaceFont(.caption)
            }
            if isEditing {
                Text("Leave blank to keep the saved key.").interfaceFont(.caption).foregroundStyle(.secondary)
            }
            if draft.canReuseKey || !draft.replacement.isEmpty {
                HStack(spacing: 8) {
                    Button("Test connection") { testEudicConnection(token: draft.tokenForTest()) }
                        .controlSize(.small)
                        .disabled(eudicTestState == .testing)
                    switch eudicTestState {
                    case .idle:
                        EmptyView()
                    case .testing:
                        ProgressView().controlSize(.mini)
                    case .ok(let names):
                        Label("OK · \(names.count) categories", systemImage: "checkmark.circle.fill")
                            .interfaceFont(.caption)
                            .foregroundStyle(.green)
                    case .failed(let message):
                        Label(message, systemImage: "exclamationmark.triangle.fill")
                            .interfaceFont(.caption)
                            .foregroundStyle(.orange)
                            .lineLimit(2)
                    }
                }
            }
        }
    }

    private func testEudicConnection(token: String) {
        eudicTestState = .testing
        Task {
            let client = EudicDictionary(token: token)
            do {
                let names = try await client.testConnection()
                await MainActor.run { eudicTestState = .ok(names) }
            } catch {
                await MainActor.run { eudicTestState = .failed(error.localizedDescription) }
            }
        }
    }
}

import SwiftUI

struct ProvidersSettingsView: View {
    @Environment(Coordinator.self) private var coordinator
    @State private var selectedID: UUID?
    @State private var saveFailed = false
    @State private var draft: ProviderDraft = .new()

    var body: some View {
        @Bindable var providerStore = coordinator.providerStore

        HStack(alignment: .top, spacing: 0) {
            VStack {
                List(selection: $selectedID) {
                    ForEach(providerStore.providers) { p in
                        HStack {
                            Image(
                                systemName: providerStore.activeProviderID == p.id ? "checkmark.circle.fill" : "circle"
                            )
                            .foregroundStyle(providerStore.activeProviderID == p.id ? .green : .secondary)
                            VStack(alignment: .leading) {
                                Text(p.label)
                                Text(p.kind.displayName)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .tag(p.id as UUID?)
                    }
                }
                .listStyle(.sidebar).frame(width: 192).overlay {
                    if providerStore.providers.isEmpty { Text("No connections").foregroundStyle(.secondary) }
                }

                HStack {
                    Button {
                        let new = ProviderDraft.new()
                        draft = new
                        selectedID = nil
                    } label: {
                        Image(systemName: "plus")
                    }
                    Button {
                        if let id = selectedID {
                            providerStore.remove(id)
                            selectedID = nil
                        }
                    } label: {
                        Image(systemName: "minus")
                    }
                    .disabled(selectedID == nil)
                    Spacer()
                }
                .padding(10)
            }

            Divider()

            ProviderForm(
                draft: $draft,
                isEditing: selectedID != nil,
                onSave: { savedDraft in
                    saveDraft(savedDraft, providerStore: providerStore)
                },
                onSetActive: {
                    if let id = selectedID { providerStore.setActive(id) }
                }
            )
            .frame(maxWidth: .infinity)
        }
        .onAppear {
            if selectedID == nil, let active = providerStore.activeProvider {
                selectedID = active.id
                draft = ProviderDraft(from: active)
            }
        }
        .alert("Cannot save to Keychain.", isPresented: $saveFailed) { Button("OK") {} }
        .onChange(of: selectedID) { _, newID in
            if let id = newID, let provider = providerStore.providers.first(where: { $0.id == id }) {
                draft = ProviderDraft(from: provider)
            }
        }
    }

    private func saveDraft(_ d: ProviderDraft, providerStore: ProviderStore) {
        let cfg = d.toConfig()
        if let key = d.apiKey, !key.isEmpty, let keyId = cfg.keychainKeyId {
            guard KeychainStore.shared.save(key, account: keyId) else {
                saveFailed = true
                return
            }
        }
        if providerStore.providers.contains(where: { $0.id == cfg.id }) {
            providerStore.update(cfg)
        } else {
            providerStore.add(cfg)
            selectedID = cfg.id
        }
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

    static func new() -> ProviderDraft {
        ProviderDraft(
            id: UUID(),
            kind: .openai,
            label: "OpenAI",
            baseURL: ProviderConfig.defaultBaseURL(for: .openai),
            defaultModel: ProviderKind.openai.defaultModels.first ?? "gpt-4o",
            apiKey: nil,
            keychainKeyId: UUID().uuidString
        )
    }

    init(
        id: UUID, kind: ProviderKind, label: String, baseURL: String, defaultModel: String, apiKey: String?,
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
        if cfg.kind != .chatgpt, let keyId = cfg.keychainKeyId {
            self.apiKey = KeychainStore.shared.read(account: keyId)
        }
    }

    func toConfig() -> ProviderConfig {
        ProviderConfig(
            id: id,
            kind: kind,
            label: label,
            baseURL: baseURL,
            defaultModel: defaultModel,
            keychainKeyId: keychainKeyId
        )
    }
}

struct ProviderForm: View {
    @Binding var draft: ProviderDraft
    let isEditing: Bool
    let onSave: (ProviderDraft) -> Void
    let onSetActive: () -> Void

    var body: some View {
        Form {
            Section("Provider") {
                Picker("Kind", selection: $draft.kind) {
                    ForEach(ProviderKind.allCases) { kind in
                        Text(kind.displayName).tag(kind)
                    }
                }
                .disabled(chatGPTBusy || isEditing)
                .onChange(of: draft.kind) { _, newKind in
                    models = []
                    checkStatus = ""
                    draft.apiKey = nil
                    let isDefault = ProviderKind.allCases.contains {
                        draft.baseURL == ProviderConfig.defaultBaseURL(for: $0)
                    }
                    if draft.baseURL.isEmpty || isDefault {
                        draft.baseURL = ProviderConfig.defaultBaseURL(for: newKind)
                    }
                    let allKindDefaults = Set(ProviderKind.allCases.flatMap { $0.defaultModels })
                    if draft.defaultModel.isEmpty || allKindDefaults.contains(draft.defaultModel) {
                        draft.defaultModel = newKind.defaultModels.first ?? ""
                    }
                    if draft.label.isEmpty || ProviderKind.allCases.map(\.displayName).contains(draft.label) {
                        draft.label = newKind.displayName
                    }
                }
                TextField("Label", text: $draft.label)
                if draft.kind != .chatgpt {
                    TextField("Base URL", text: $draft.baseURL)
                }
                if draft.kind.isLLMKind {
                    TextField("Default model", text: $draft.defaultModel)
                    if !draft.kind.defaultModels.isEmpty {
                        HStack {
                            Text("Suggested:")
                                .font(.caption).foregroundStyle(.secondary)
                            ForEach(draft.kind.defaultModels, id: \.self) { m in
                                Button(m) { draft.defaultModel = m }
                                    .buttonStyle(.link)
                            }
                        }
                    }
                }
                if let note = draft.kind.freeTierNote {
                    Label(note, systemImage: "gift")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if draft.kind == .chatgpt {
                chatGPTAuthSection
            } else if draft.kind == .eudic {
                eudicAuthSection
            } else if draft.kind.requiresAPIKey {
                Section("Authentication") {
                    SecureField(
                        "API key",
                        text: Binding(
                            get: { draft.apiKey ?? "" },
                            set: { draft.apiKey = $0 }
                        ))
                    Text("Stored in macOS Keychain.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if draft.kind.requiresAPIKey || draft.kind == .ollama {
                Section {
                    HStack {
                        Button("Test connection") { verify() }.disabled(checking)
                        if checking { ProgressView().controlSize(.small) }
                        Text(checkStatus).font(.caption)
                    }
                    if !models.isEmpty {
                        Picker("Available models", selection: $draft.defaultModel) {
                            ForEach(models, id: \.self) { Text($0) }
                        }
                    }
                }
            }
            HStack {
                if isEditing {
                    Button("Set Active") { onSetActive() }
                }
                Spacer()
                Button("Save") { onSave(draft) }
                    .buttonStyle(.borderedProminent)
                    .disabled(
                        chatGPTBusy
                            || (draft.kind == .chatgpt
                                && (draft.defaultModel.isEmpty
                                    || (chatGPTEmail.isEmpty && chatGPTModels.isEmpty && !isEditing)))
                    )
            }
        }
        .formStyle(.grouped)
        .onChange(of: draft.id) {
            models = []
            checkStatus = ""
        }
    }

    @State private var checking = false
    @State private var checkStatus = ""
    @State private var models: [String] = []

    private func verify() {
        let kind = draft.kind
        guard let base = URL(string: draft.baseURL), let host = base.host,
            base.scheme == "https" || (base.scheme == "http" && ["localhost", "127.0.0.1", "[::1]"].contains(host))
        else {
            checkStatus = "Use HTTPS or localhost."
            return
        }
        let token = draft.apiKey ?? ""
        guard !kind.requiresAPIKey || !token.isEmpty else {
            checkStatus = "Enter a token."
            return
        }
        var request = URLRequest(url: base.appendingPathComponent(kind == .ollama ? "api/tags" : "models"))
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
                    token == (draft.apiKey ?? "")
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
                models = Array(Set(rows.compactMap { $0[kind == .ollama ? "name" : "id"] as? String })).sorted()
                if let first = models.first, !models.contains(draft.defaultModel) { draft.defaultModel = first }
                checkStatus = "Connected · " + host
            } catch { checkStatus = error.localizedDescription }
        }
    }

    @State private var chatGPTTask: Task<Void, Never>?
    @State private var chatGPTBusy = false
    @State private var chatGPTStatus = ""
    @State private var chatGPTModels: [ChatGPTModel] = []
    @State private var chatGPTOperationID = UUID()
    @State private var chatGPTEmail = ""

    private var chatGPTAuthSection: some View {
        Section("ChatGPT account") {
            Text("Use your eligible ChatGPT plan. No API key required. Usage is subject to your plan and app limits.")
                .font(.caption).foregroundStyle(.secondary)
            if !chatGPTEmail.isEmpty { Label(chatGPTEmail, systemImage: "person.crop.circle") }
            HStack {
                Button("Continue with ChatGPT") { runChatGPTAction(signIn: true) }
                    .disabled(chatGPTBusy)
                if chatGPTBusy {
                    ProgressView().controlSize(.small)
                    Button("Cancel") { chatGPTTask?.cancel() }
                } else if !chatGPTEmail.isEmpty {
                    Button("Refresh models") { runChatGPTAction(signIn: false) }
                    Button("Sign out") { signOutChatGPT() }
                }
            }
            if !chatGPTModels.isEmpty {
                Picker("Available models", selection: $draft.defaultModel) {
                    ForEach(chatGPTModels) { Text($0.displayName).tag($0.id) }
                }
            }
            if !chatGPTStatus.isEmpty { Text(chatGPTStatus).font(.caption).textSelection(.enabled) }
            Link("Manage ChatGPT usage and access", destination: URL(string: "https://chatgpt.com/#settings")!)
        }
        .task(id: draft.id) {
            chatGPTTask?.cancel()
            chatGPTOperationID = UUID()
            chatGPTBusy = false
            chatGPTStatus = ""
            chatGPTModels = []
            chatGPTEmail =
                draft.keychainKeyId.flatMap { ChatGPTAuth.shared.credentials($0) }
                .flatMap { $0.accessToken == nil ? nil : $0.email } ?? ""
        }
        .onDisappear { chatGPTTask?.cancel() }
    }

    private func runChatGPTAction(signIn: Bool) {
        let account = draft.keychainKeyId ?? UUID().uuidString
        draft.keychainKeyId = account
        let providerID = draft.id
        let operationID = UUID()
        chatGPTOperationID = operationID
        chatGPTBusy = true
        chatGPTStatus = ""
        chatGPTTask = Task { @MainActor in
            defer { if chatGPTOperationID == operationID { chatGPTBusy = false } }
            do {
                if signIn { try await ChatGPTAuth.shared.signIn(account: account) }
                try Task.checkCancellation()
                guard draft.id == providerID, draft.kind == .chatgpt else { return }
                chatGPTEmail = ChatGPTAuth.shared.credentials(account)?.email ?? ""
                let models = try await ChatGPTAuth.shared.models(account: account)
                try Task.checkCancellation()
                guard draft.id == providerID, draft.kind == .chatgpt else { return }
                chatGPTModels = models
                if !models.contains(where: { $0.id == draft.defaultModel }) {
                    draft.defaultModel = models.first?.id ?? ""
                }
                chatGPTStatus = String(localized: "Connected. Select a model and save.")
            } catch is CancellationError {
                if chatGPTOperationID == operationID { chatGPTStatus = String(localized: "Sign-in cancelled.") }
            } catch {
                if chatGPTOperationID == operationID { chatGPTStatus = error.localizedDescription }
            }
        }
    }

    private func signOutChatGPT() {
        guard let account = draft.keychainKeyId else { return }
        let operationID = UUID()
        chatGPTOperationID = operationID
        chatGPTBusy = true
        chatGPTTask = Task { @MainActor in
            defer {
                if chatGPTOperationID == operationID {
                    chatGPTBusy = false
                    chatGPTEmail = ""
                    chatGPTModels = []
                }
            }
            do {
                try await ChatGPTAuth.shared.signOut(account: account)
                if chatGPTOperationID == operationID { chatGPTStatus = String(localized: "Signed out.") }
            } catch {
                if chatGPTOperationID == operationID { chatGPTStatus = error.localizedDescription }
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
                Text("Lookup works without a token. Sign in to enable wordbook sync with your Eudic account.")
                    .font(.caption).foregroundStyle(.secondary)
                Link(
                    "How to find your token (my.eudic.net/OpenAPI)",
                    destination: URL(string: "https://my.eudic.net/OpenAPI/")!
                )
                .font(.caption)
            }
            if let token = draft.apiKey, !token.trimmingCharacters(in: .whitespaces).isEmpty {
                HStack(spacing: 8) {
                    Button("Test connection") { testEudicConnection(token: token) }
                        .controlSize(.small)
                        .disabled(eudicTestState == .testing)
                    switch eudicTestState {
                    case .idle:
                        EmptyView()
                    case .testing:
                        ProgressView().controlSize(.mini)
                    case .ok(let names):
                        Label("OK · \(names.count) categories", systemImage: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                    case .failed(let message):
                        Label(message, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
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

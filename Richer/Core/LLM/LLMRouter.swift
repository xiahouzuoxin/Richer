import Foundation
import Observation

enum ProviderKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case codex, claudeCode, openCode
    case claude
    case openai
    case chatgpt
    case deepseek
    case qwen
    case zhipu
    case openaiCompatible
    case ollama
    case eudic

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .codex: "Codex"
        case .claudeCode: "Claude Code"
        case .openCode: "OpenCode"
        case .claude: "Claude (Anthropic)"
        case .openai: "OpenAI"
        case .chatgpt: String(localized: "ChatGPT (subscription)")
        case .deepseek: "DeepSeek"
        case .qwen: "Qwen (DashScope)"
        case .zhipu: "Zhipu GLM"
        case .openaiCompatible: "OpenAI-compatible"
        case .ollama: "Ollama (local)"
        case .eudic: "Eudic"
        }
    }

    var requiresAPIKey: Bool {
        switch self {
        case .ollama, .eudic, .chatgpt, .codex, .claudeCode, .openCode: false
        default: true
        }
    }

    var isLLMKind: Bool {
        switch self {
        case .eudic: false
        default: true
        }
    }

    var isDictionaryKind: Bool { !isLLMKind }

    /// First entry is treated as the recommended free-tier default.
    var defaultModels: [String] {
        switch self {
        case .claude: ["claude-opus-4-7", "claude-sonnet-4-6", "claude-haiku-4-5-20251001"]
        case .openai: ["gpt-4o-mini", "gpt-4o"]
        case .chatgpt, .codex, .claudeCode, .openCode: []
        case .deepseek: ["deepseek-chat", "deepseek-reasoner"]
        case .qwen: ["qwen-turbo", "qwen-plus", "qwen-max"]
        case .zhipu: ["glm-4-flash", "glm-4-plus", "glm-4-air"]   // glm-4-flash is free
        case .openaiCompatible: []
        case .ollama: ["llama3.2", "qwen2.5"]
        case .eudic: []
        }
    }

    var freeTierNote: String? {
        switch self {
        case .qwen: String(localized: "qwen-turbo includes a generous free quota.")
        case .zhipu: String(localized: "glm-4-flash is free of charge.")
        case .ollama: String(localized: "Runs locally — no API cost.")
        case .eudic: String(localized: "Lookup is free; sign in to sync wordbook with your Eudic account.")
        default: nil
        }
    }
}

struct ProviderConfig: Codable, Identifiable, Equatable, Sendable {
    var id: UUID
    var kind: ProviderKind
    var label: String
    var baseURL: String
    var defaultModel: String
    var keychainKeyId: String?
    // Only model identifiers. Never copy credentials or account details to defaults.
    var availableModels: [String]? = nil

    var modelChoices: [String] {
        var seen = Set<String>()
        return ([defaultModel] + (availableModels ?? []) + kind.defaultModels)
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    static func defaultBaseURL(for kind: ProviderKind) -> String {
        switch kind {
        case .claude: "https://api.anthropic.com/v1"
        case .openai, .chatgpt: "https://api.openai.com/v1"
        case .deepseek: "https://api.deepseek.com/v1"
        case .qwen: "https://dashscope.aliyuncs.com/compatible-mode/v1"
        case .zhipu: "https://open.bigmodel.cn/api/paas/v4"
        case .openaiCompatible, .codex, .claudeCode, .openCode: ""
        case .ollama: "http://127.0.0.1:11434"
        case .eudic: "https://api.frdic.com/api/open/v1"
        }
    }
}

@Observable
@MainActor
final class ProviderStore {
    private(set) var providers: [ProviderConfig] = []
    var activeProviderID: UUID?

    private let storageKey = "richer.providers.v1"
    private let dictionaryKey = "richer.defaultEudicID"
    private(set) var defaultEudicID: UUID?
    private let activeKey = "richer.activeProviderID.v1"

    private let defaults: UserDefaults

    var defaultAgent: AgentEngine {
        didSet { defaults.set(defaultAgent.rawValue, forKey: "richer.defaultAgent") }
    }
    var codexDefaultModel: String {
        didSet { defaults.set(codexDefaultModel, forKey:"richer.codexModel") }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.defaultAgent = defaults.string(forKey:"richer.defaultAgent").flatMap(AgentEngine.init(rawValue:))
            ?? (defaults.bool(forKey:"richer.useCodex") ? .codex : .richer)
        self.codexDefaultModel = defaults.string(forKey:"richer.codexModel") ?? ""
        load()
    }

    func configuration(_ engine:AgentEngine) -> ProviderConfig? {
        if engine == .codex { return .codex(codexDefaultModel) }
        return engine.configuration(model:defaults.string(forKey:"richer.model." + engine.rawValue) ?? "")
    }

    func useAgent(_ engine:AgentEngine, model:String) {
        if engine == .codex { codexDefaultModel = model }
        else { defaults.set(model,forKey:"richer.model." + engine.rawValue) }
        defaultAgent = engine
    }

    var inputCodexModel: String? {
        get { defaultAgent == .codex ? codexDefaultModel : nil }
        set {
            if let newValue { codexDefaultModel = newValue }
            defaultAgent = newValue == nil ? .richer : .codex
        }
    }

    var activeProvider: ProviderConfig? {
        guard let id = activeProviderID else { return providers.first }
        return providers.first { $0.id == id } ?? providers.first
    }

    func add(_ provider: ProviderConfig) {
        providers.append(provider)
        if provider.kind == .eudic && defaultEudicID == nil { defaultEudicID = provider.id }
        if activeProviderID == nil { activeProviderID = provider.id }
        save()
    }

    func move(fromOffsets offsets: IndexSet, toOffset destination: Int) {
        let active = activeProvider?.id
        providers.move(fromOffsets: offsets, toOffset: destination)
        activeProviderID = active
        save()
    }

    func update(_ provider: ProviderConfig) {
        guard let idx = providers.firstIndex(where: { $0.id == provider.id }) else { return }
        providers[idx] = provider
        save()
    }

    func cacheModels(_ models: [String], for config: ProviderConfig) {
        guard !models.isEmpty, var saved = providers.first(where: { $0.id == config.id }),
              saved.kind == config.kind, saved.baseURL == config.baseURL,
              saved.keychainKeyId == config.keychainKeyId else { return }
        saved.availableModels = models
        update(saved)
    }

    // Keep a dictionary entry point even for older installs that removed it.
    // Showing this placeholder never changes the active model or reads Keychain.
    let eudicSetup = ProviderConfig(id:UUID(),kind:.eudic,label:String(localized:"Eudic (欧路词典)"),
                                    baseURL:ProviderConfig.defaultBaseURL(for:.eudic),defaultModel:"",keychainKeyId:nil)
    func canRemove(_ id: UUID) -> Bool {
        guard let config = providers.first(where:{ $0.id == id }) else { return false }
        return config.kind != .eudic || (config.id != defaultEudicID && providers.contains { $0.kind == .eudic && $0.id != id })
    }

    func remove(_ id: UUID) {
        guard canRemove(id) else { return }
        let account = providers.first { $0.id == id }?.keychainKeyId
        providers.removeAll { $0.id == id }
        if let account, !providers.contains(where: { $0.keychainKeyId == account }) {
            KeychainStore.shared.delete(account: account)
        }
        if activeProviderID == id { activeProviderID = providers.first?.id }
        save()
    }

    func setActive(_ id: UUID) {
        activeProviderID = id
        save()
    }

    func makeClient(for provider: ProviderConfig) throws -> LLMClient {
        switch provider.kind {
        case .codex, .claudeCode, .openCode: throw LLMError.noActiveProvider
        case .chatgpt:
            guard let account = provider.keychainKeyId else { throw ChatGPTAuthError.message("Sign in with ChatGPT in Settings → Providers first.") }
            return ChatGPTProvider(account: account)
        case .claude:
            let key = try requireKey(for: provider)
            let url = URL(string: provider.baseURL) ?? URL(string: "https://api.anthropic.com/v1")!
            return ClaudeProvider(apiKey: key, baseURL: url)
        case .openai, .deepseek, .qwen, .zhipu, .openaiCompatible:
            let key = try requireKey(for: provider)
            guard let url = URL(string: provider.baseURL.isEmpty
                                ? ProviderConfig.defaultBaseURL(for: provider.kind)
                                : provider.baseURL)
            else { throw LLMError.invalidEndpoint }
            return OpenAICompatibleProvider(baseURL: url, apiKey: key)
        case .ollama:
            let url = URL(string: provider.baseURL) ?? URL(string: "http://127.0.0.1:11434")!
            return OllamaProvider(baseURL: url)
        case .eudic:
            throw LLMError.noActiveProvider
        }
    }

    func makeDictionaryClient(for provider: ProviderConfig) throws -> DictionaryClient {
        switch provider.kind {
        case .eudic:
            let token: String?
            if let keyId = provider.keychainKeyId {
                token = KeychainStore.shared.read(account: keyId)
            } else {
                token = nil
            }
            return EudicDictionary(token: token, displayName: provider.label)
        default:
            throw LLMError.noActiveProvider
        }
    }

    private func requireKey(for provider: ProviderConfig) throws -> String {
        guard let keyId = provider.keychainKeyId,
              let key = KeychainStore.shared.read(account: keyId), !key.isEmpty
        else { throw LLMError.missingAPIKey }
        return key
    }

    private func load() {
        if let data = defaults.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode([ProviderConfig].self, from: data) {
            providers = decoded
            let id = defaults.string(forKey:dictionaryKey).flatMap(UUID.init(uuidString:))
            defaultEudicID = (decoded.first { $0.kind == .eudic && $0.id == id } ??
                              decoded.first { $0.kind == .eudic })?.id
        }
        if let activeRaw = defaults.string(forKey: activeKey), let uuid = UUID(uuidString: activeRaw) {
            activeProviderID = uuid
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(providers) {
            defaults.set(data, forKey: storageKey)
        }
        if let defaultEudicID { defaults.set(defaultEudicID.uuidString,forKey:dictionaryKey) }
        if let id = activeProviderID {
            defaults.set(id.uuidString, forKey: activeKey)
        } else {
            defaults.removeObject(forKey: activeKey)
        }
    }
}

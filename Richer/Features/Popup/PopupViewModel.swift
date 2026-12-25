import Foundation
import Observation
import SwiftData

@Observable
@MainActor
final class PopupViewModel {
    let originalText: String
    var intent: WriteIntent
    var refineOptions: RefineOptions = .polish
    var replyContext = ""
    var result: ActionResult = .empty
    var isStreaming: Bool = false
    var errorMessage: String?
    var providerLabelInUse: String = ""
    var resolvedTargetLanguage: String?
    var targetOverride: String?    // nil = auto
    var sourceOverride: String?    // nil = auto-detect

    private let providerStore: ProviderStore
    private let runner: ActionRunner
    private var streamTask: Task<Void, Never>?

    init(
        originalText: String,
        intent: WriteIntent,
        providerStore: ProviderStore,
        refinePromptStore: RefinePromptStore,
        translateSettings: TranslateSettings,
        replySettings: ReplySettings
    ) {
        self.originalText = originalText
        self.intent = intent
        self.providerStore = providerStore
        runner = ActionRunner(providers: providerStore, prompts: refinePromptStore,
                              translation: translateSettings, replies: replySettings)
    }

    var resultText: String { result.asText }

    /// True when the active provider for the dictionary intent has wordbook write capability.
    var providerCanWriteWordbook: Bool {
        guard intent == .dictionary,
              let provider = activeDictionaryProvider,
              let client = try? providerStore.makeDictionaryClient(for: provider)
        else { return false }
        return client.canWriteWordbook
    }

    private var activeDictionaryProvider: ProviderConfig? {
        providerStore.providers.first { $0.kind.isDictionaryKind }
    }

    func runIfNeeded(modelContext: ModelContext) {
        guard !originalText.isEmpty, !isStreaming, result.isEmpty else { return }
        run(modelContext: modelContext)
    }

    func run(modelContext: ModelContext) {
        cancel()
        result = .empty
        errorMessage = nil
        isStreaming = true

        let intent = self.intent
        let options = refineOptions
        let context = replyContext
        resolvedTargetLanguage = nil
        streamTask = Task { @MainActor [self] in
            guard !Task.isCancelled else { return }
            do {
                let selected = intent == .dictionary ? activeDictionaryProvider : providerStore.activeProvider
                guard let provider = selected, provider.kind.isDictionaryKind == (intent == .dictionary) else {
                    throw LLMError.noActiveProvider
                }
                providerLabelInUse = provider.label
                try await runner.run(intent, text: originalText, provider: provider,
                                     options: options, context: context, source: sourceOverride,
                                     target: targetOverride, history: modelContext) { value, language in
                    self.result = value
                    self.resolvedTargetLanguage = language
                }
            } catch {
                if !Task.isCancelled {
                    self.errorMessage = error.localizedDescription
                }
            }
            guard !Task.isCancelled else { return }
            self.isStreaming = false
        }
    }

    func cancel() {
        streamTask?.cancel()
        streamTask = nil
        isStreaming = false
    }

    func selectOptions(_ options: RefineOptions, modelContext: ModelContext) {
        refineOptions = options
        run(modelContext: modelContext)
    }

    func switchTo(_ intent: WriteIntent, modelContext: ModelContext) {
        self.intent = intent
        run(modelContext: modelContext)
    }

    func selectTarget(_ code: String?, modelContext: ModelContext) {
        targetOverride = code
        if intent == .translate { run(modelContext: modelContext) }
    }

    func selectSource(_ code: String?, modelContext: ModelContext) {
        sourceOverride = code
        if intent == .translate { run(modelContext: modelContext) }
    }

    func addToWordbook() async throws {
        guard case .dictionary(let entry) = result else { return }
        guard let provider = activeDictionaryProvider else { throw LLMError.noActiveProvider }
        let service = DictionaryService(providerStore: providerStore)
        try await service.addToWordbook(word: entry.word, provider: provider)
    }
}

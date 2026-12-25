import Foundation
import Observation
import SwiftData

@Observable
@MainActor
final class CardViewModel: ConversationResult {
    let card: ActionCard
    var refineOptions: RefineOptions = .polish
    var replyContext = ""
    var isExpanded = true
    var result: ActionResult = .empty
    var isStreaming: Bool = false
    var errorMessage: String?
    var providerLabel: String = ""
    var resolvedTargetLanguage: String?
    private(set) var source: String?
    private(set) var target: String?

    func context(for provider: UUID) -> String? {
        guard provider == card.providerID, !isStreaming, errorMessage == nil, !result.isEmpty else { return nil }
        return "\(refineLabel): \(resultText)"
    }

    var resultText: String { result.asText }

    private let providerStore: ProviderStore
    private let runner: ActionRunner
    private var streamTask: Task<Void, Never>?

    init(
        card: ActionCard,
        providerStore: ProviderStore,
        refinePromptStore: RefinePromptStore,
        translateSettings: TranslateSettings,
        replySettings: ReplySettings
    ) {
        self.card = card
        if case .refine(let options) = card.action { self.refineOptions = options }
        self.providerStore = providerStore
        runner = ActionRunner(providers: providerStore, prompts: refinePromptStore,
                              translation: translateSettings, replies: replySettings)
    }

    var headerLabel: String {
        let providerLabelResolved = providerStore.providers.first { $0.id == card.providerID }?.label ?? String(localized: "Unknown")
        return "\(refineLabel) · \(providerLabelResolved)"
    }

    var actionSymbol: String {
        if case .refine = card.action { return refineOptions.symbol }
        return card.action.symbol
    }

    private var refineLabel: String {
        if case .refine = card.action { return refineOptions.label }
        return card.action.label
    }

    var isProviderMissing: Bool {
        providerStore.providers.first { $0.id == card.providerID } == nil
    }

    /// True only when the card's action is .dictionary AND the provider has credentials
    /// that allow writing to the user's wordbook (Eudic with a saved token).
    var providerCanWriteWordbook: Bool {
        guard case .dictionary = card.action,
              let provider = providerStore.providers.first(where: { $0.id == card.providerID }),
              let client = try? providerStore.makeDictionaryClient(for: provider)
        else { return false }
        return client.canWriteWordbook
    }

    func run(input: String, targetOverride: String?, sourceOverride: String? = nil, modelContext: ModelContext) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = String(localized: "Type something to refine, translate, or reply to.")
            return
        }
        cancel()
        result = .empty
        errorMessage = nil
        isStreaming = true
        source = sourceOverride
        target = targetOverride

        let intent = card.action.historyKind
        let options = refineOptions
        let context = replyContext
        resolvedTargetLanguage = nil
        streamTask = Task { @MainActor [self] in
            guard !Task.isCancelled else { return }
            do {
                guard let provider = providerStore.providers.first(where: { $0.id == card.providerID }) else {
                    throw LLMError.noActiveProvider
                }
                providerLabel = provider.label
                try await runner.run(intent, text: trimmed, provider: provider,
                                     options: options, context: context, source: sourceOverride,
                                     target: targetOverride, history: modelContext) { value, language in
                    self.result = value
                    self.resolvedTargetLanguage = language
                }
            } catch {
                if !Task.isCancelled {
                    errorMessage = error.localizedDescription
                }
            }
            guard !Task.isCancelled else { return }
            isStreaming = false
        }
    }

    /// Add the current dictionary result's word to the provider's wordbook (Eudic only).
    /// Throws DictionaryError.missingAuth if no token is configured.
    func addToWordbook() async throws {
        guard case .dictionary(let entry) = result else { return }
        guard let provider = providerStore.providers.first(where: { $0.id == card.providerID }) else {
            throw LLMError.noActiveProvider
        }
        let service = DictionaryService(providerStore: providerStore)
        try await service.addToWordbook(word: entry.word, provider: provider)
    }

    func cancel() {
        if isStreaming { errorMessage = String(localized: "Action cancelled") }
        streamTask?.cancel()
        streamTask = nil
        isStreaming = false
    }
}

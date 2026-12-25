import Foundation
import Observation
import SwiftData

@Observable
@MainActor
final class CardViewModel {
    let card: ActionCard
    var refineOptions: RefineOptions = .polish
    var replyContext = ""
    var isExpanded: Bool = false
    var result: ActionResult = .empty
    var isStreaming: Bool = false
    var errorMessage: String?
    var providerLabel: String = ""
    var resolvedTargetLanguage: String?
    /// Hash of the input that produced the current `result`. Used to detect staleness.
    var lastRunInputHash: Int?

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

    /// Click handler. Only changes the visual expansion state; never cancels in-flight work.
    /// When expanding, runs the action only if the result is empty/stale and not already streaming.
    func toggle(input: String, targetOverride: String?, sourceOverride: String? = nil, modelContext: ModelContext) {
        if isExpanded {
            isExpanded = false
            return
        }
        isExpanded = true
        let trimmedHash = input.trimmingCharacters(in: .whitespacesAndNewlines).hashValue
        let needsRun = !isStreaming && (result.isEmpty || lastRunInputHash != trimmedHash)
        if needsRun {
            run(input: input, targetOverride: targetOverride, sourceOverride: sourceOverride, modelContext: modelContext)
        }
    }

    /// Visual collapse without affecting in-flight work or stored results.
    func collapse() {
        isExpanded = false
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
        lastRunInputHash = trimmed.hashValue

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
        streamTask?.cancel()
        streamTask = nil
        isStreaming = false
    }

    func reset() {
        cancel()
        result = .empty
        errorMessage = nil
        resolvedTargetLanguage = nil
        lastRunInputHash = nil
    }
}

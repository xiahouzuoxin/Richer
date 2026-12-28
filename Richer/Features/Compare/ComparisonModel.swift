import Foundation
import Observation

@Observable @MainActor
final class ComparisonModel {
    let card: ComparisonItem
    let session: TaskSession
    let store: ProviderStore
    var isExpanded = false
    var resolvedTargetLanguage: String?
    var refineOptions: RefineOptions {
        get { session.options }
        set { session.options = newValue }
    }
    var replyContext: String {
        get { session.notes }
        set { session.notes = newValue }
    }
    var result: ActionResult {
        if let entry = session.entry { return .dictionary(entry) }
        return .streamingText(session.output)
    }
    var isStreaming: Bool { session.running }
    var errorMessage: String? { session.error }
    var provider: ProviderConfig? { session.provider(store) }
    var isProviderMissing: Bool { provider == nil }
    var actionSymbol: String {
        if case .refine = card.action { return refineOptions.symbol }
        return session.skill.symbol
    }
    var headerLabel: String {
        if !card.name.isEmpty { return card.name }
        if case .refine = card.action { return refineOptions.label }
        return session.skill.displayName
    }

    init(card: ComparisonItem, store: ProviderStore, materials: Materials, skill: Skill) {
        self.card = card
        self.store = store
        session = TaskSession(materials: materials)
        session.retainsConversation = false
        session.modelID = card.model
        session.routing = TaskRouting(automatic: card.automatic, skillIDs: card.skillIDs)
        session.skill = skill
        session.skill.providerID = card.providerID
        if case .refine(let options) = card.action { refineOptions = options }
    }

    var providerCanWriteWordbook: Bool {
        guard let provider, let client = try? store.makeDictionaryClient(for: provider) else { return false }
        return client.canWriteWordbook
    }

    func addToWordbook() async throws {
        guard let entry = session.entry, let provider else { return }
        try await DictionaryService(providerStore: store).addToWordbook(word: entry.word, provider: provider)
    }

    func cancel() { session.stop() }
    func reset() { session.invalidate() }
    func collapse() { isExpanded = false }
}

struct ComparisonBatch: Identifiable {
    let id = UUID()
    let entries: [(ComparisonModel, TaskPlan)]
}

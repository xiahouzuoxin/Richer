import Foundation
import Observation

@Observable
@MainActor
final class ActionCardStore {
    private(set) var cards: [ActionCard] = []
    private let storageKey = "richer.cards.v1"

    init() {
        load()
    }

    func add(_ card: ActionCard) {
        cards.append(card)
        save()
    }

    func update(_ card: ActionCard) {
        guard let idx = cards.firstIndex(where: { $0.id == card.id }) else { return }
        cards[idx] = card
        save()
    }

    func remove(_ id: UUID) {
        cards.removeAll { $0.id == id }
        save()
    }

    func move(fromOffsets: IndexSet, toOffset: Int) {
        cards.move(fromOffsets: fromOffsets, toOffset: toOffset)
        save()
    }

    func seedDefaultsIfEmpty(using providerID: UUID) {
        guard cards.isEmpty else { return }
        cards = [
            ActionCard(providerID: providerID, action: .refine(.polish)),
            ActionCard(providerID: providerID, action: .translate),
            ActionCard(providerID: providerID, action: .reply)
        ]
        save()
    }

    /// Pick the best provider per action and add suggested cards. LLM-backed actions
    /// (Refine, Translate) use the first LLM provider; Dictionary uses the first
    /// Dictionary provider. Skipped if no compatible provider is configured.
    func addSuggestedDefaults(from providers: [ProviderConfig]) {
        let existing = Set(cards.map { CardSignature(providerID: $0.providerID, action: $0.action) })
        let llmProvider = providers.first { $0.kind.isLLMKind }
        let dictProvider = providers.first { $0.kind.isDictionaryKind }

        var candidates: [(UUID, ActionKind)] = []
        if let llmID = llmProvider?.id {
            candidates.append((llmID, .refine(.polish)))
            candidates.append((llmID, .translate))
            candidates.append((llmID, .reply))
        }
        if let dictID = dictProvider?.id {
            candidates.append((dictID, .dictionary))
        }

        for (providerID, action) in candidates {
            let sig = CardSignature(providerID: providerID, action: action)
            if !existing.contains(sig) {
                cards.append(ActionCard(providerID: providerID, action: action))
            }
        }
        save()
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([ActionCard].self, from: data)
        else { return }
        if UserDefaults.standard.data(forKey: "richer.cards.preAgent") == nil {
            UserDefaults.standard.set(data, forKey: "richer.cards.preAgent")
        }
        cards = decoded
    }

    private func save() {
        if let data = try? JSONEncoder().encode(cards) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }
}

private struct CardSignature: Hashable {
    let providerID: UUID
    let action: ActionKind

    func hash(into hasher: inout Hasher) {
        hasher.combine(providerID)
        switch action {
        case .refine(let mode): hasher.combine("refine"); hasher.combine(mode)
        case .translate: hasher.combine("translate")
        case .reply: hasher.combine("reply")
        case .skill(let id): hasher.combine(id)
        case .dictionary: hasher.combine("dictionary")
        }
    }
}

import Foundation
import KeyboardShortcuts
import Observation

@Observable
@MainActor
final class ComparisonStore {
    private(set) var items: [ComparisonItem] = []
    private let storageKey = "richer.comparisons.v1"

    private let defaults: UserDefaults
    var onChange: (() -> Void)?
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let current = defaults.data(forKey: storageKey)
        guard let data = current ?? defaults.data(forKey: "richer.agents.v1") ?? defaults.data(forKey: "richer.cards.v1"),
              let decoded = try? JSONDecoder().decode([ComparisonItem].self, from: data) else { return }
        items = decoded
        if current == nil { save() } // Retain the previous key as a rollback copy.
    }

    func available(_ skills: [Skill]) -> [ComparisonItem] {
        items.filter { $0.resolve(skills) != nil }
    }

    func add(_ card: ComparisonItem) {
        items.append(card)
        save()
    }

    func update(_ card: ComparisonItem) {
        guard let idx = items.firstIndex(where: { $0.id == card.id }) else { return }
        items[idx] = card
        save()
    }

    func remove(_ id: UUID) {
        KeyboardShortcuts.setShortcut(nil, for: .init("skill.agent." + id.uuidString))
        items.removeAll { $0.id == id }
        save()
    }

    func move(fromOffsets: IndexSet, toOffset: Int) {
        items.move(fromOffsets: fromOffsets, toOffset: toOffset)
        save()
    }

    /// Pick the best provider per action and add suggested comparisons. LLM-backed actions
    /// (Refine, Translate) use the first LLM provider; Dictionary uses the first
    /// Dictionary provider. Skipped if no compatible provider is configured.
    func addSuggestedDefaults(from providers: [ProviderConfig]) {
        let existing = Set(items.map { ComparisonSignature(providerID: $0.providerID, action: $0.action) })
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
            let sig = ComparisonSignature(providerID: providerID, action: action)
            if !existing.contains(sig) {
                items.append(ComparisonItem(providerID: providerID, action: action))
            }
        }
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(items) {
            defaults.set(data, forKey: storageKey)
            onChange?()
        }
    }
}

private struct ComparisonSignature: Hashable {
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

extension ComparisonItem {
    func resolve(_ skills: [Skill]) -> Skill? {
        guard enabled else { return nil }
        var skill = automatic ? Skill.free : skills.first { $0.enabled && $0.id == action.skillID }
        skill?.providerID = providerID
        return skill
    }

    func title(_ skills: [Skill]) -> String {
        if !name.isEmpty { return name }
        if automatic { return String(localized: "Auto-select skill") }
        return skills.first { $0.id == action.skillID }?.displayName ?? action.label
    }

    func choice(_ skills: [Skill]) -> Skill {
        Skill(id: shortcutID, name: title(skills), symbol: "rectangle.split.2x1")
    }
}

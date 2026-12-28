import Foundation
import KeyboardShortcuts
import Observation

@Observable
@MainActor
final class AgentStore {
    private(set) var agents: [AgentProfile] = []
    private let storageKey = "richer.agents.v1"

    private let defaults: UserDefaults
    var servers: [MCPServer] {
        guard let data = defaults.data(forKey: MCPServer.key) else { return [] }
        return (try? JSONDecoder().decode([MCPServer].self, from: data)) ?? []
    }
    var onChange: (() -> Void)?
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let current = defaults.data(forKey: storageKey)
        guard let data = current ?? defaults.data(forKey: "richer.cards.v1"),
              let decoded = try? JSONDecoder().decode([AgentProfile].self, from: data) else { return }
        agents = decoded
        if current == nil { save() } // Retain the previous key as a rollback copy.
    }

    func available(_ skills: [Skill]) -> [AgentProfile] {
        agents.filter { $0.resolve(skills) != nil }
    }

    func add(_ card: AgentProfile) {
        agents.append(card)
        save()
    }

    func update(_ card: AgentProfile) {
        guard let idx = agents.firstIndex(where: { $0.id == card.id }) else { return }
        agents[idx] = card
        save()
    }

    func remove(_ id: UUID) {
        KeyboardShortcuts.setShortcut(nil, for: .init("skill.agent." + id.uuidString))
        agents.removeAll { $0.id == id }
        save()
    }

    func move(fromOffsets: IndexSet, toOffset: Int) {
        agents.move(fromOffsets: fromOffsets, toOffset: toOffset)
        save()
    }

    /// Pick the best provider per action and add suggested agents. LLM-backed actions
    /// (Refine, Translate) use the first LLM provider; Dictionary uses the first
    /// Dictionary provider. Skipped if no compatible provider is configured.
    func addSuggestedDefaults(from providers: [ProviderConfig]) {
        let existing = Set(agents.map { AgentSignature(providerID: $0.providerID, action: $0.action) })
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
            let sig = AgentSignature(providerID: providerID, action: action)
            if !existing.contains(sig) {
                agents.append(AgentProfile(providerID: providerID, action: action))
            }
        }
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(agents) {
            defaults.set(data, forKey: storageKey)
            onChange?()
        }
    }
}

private struct AgentSignature: Hashable {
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

extension AgentProfile {
    func resolve(_ skills: [Skill]) -> Skill? {
        guard enabled else { return nil }
        var skill = automatic ? Skill.free : skills.first { $0.enabled && $0.id == action.skillID }
        skill?.providerID = providerID
        return skill
    }

    func title(_ skills: [Skill]) -> String {
        if !name.isEmpty { return name }
        if automatic { return String(localized: "Automatic agent") }
        return skills.first { $0.id == action.skillID }?.displayName ?? action.label
    }

    func choice(_ skills: [Skill]) -> Skill {
        Skill(id: shortcutID, name: title(skills), symbol: "person.crop.square")
    }
}

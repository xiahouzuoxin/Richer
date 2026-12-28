import Foundation

enum ActionKind: Codable, Equatable, Sendable {
    case refine(RefineOptions)
    case translate
    case reply
    case dictionary
    case skill(String)

    var skillID: String {
        if case .skill(let id) = self { return id }
        return historyKind.rawValue
    }

    var label: String {
        switch self {
        case .refine(let mode): mode.label
        case .translate: String(localized: "Translate")
        case .reply: String(localized: "Reply")
        case .skill: String(localized: "Skill")
        case .dictionary: String(localized: "Dictionary")
        }
    }

    var symbol: String {
        switch self {
        case .refine(let mode): mode.symbol
        case .translate: "globe"
        case .reply: "arrowshape.turn.up.left"
        case .skill: "sparkles"
        case .dictionary: "book"
        }
    }

    var historyKind: HistoryKind {
        switch self {
        case .refine: .refine
        case .translate: .translate
        case .reply: .reply
        case .skill: .agent
        case .dictionary: .dictionary
        }
    }

    var compatibleProviderKinds: (ProviderKind) -> Bool {
        switch self {
        case .refine, .translate, .reply, .skill: { $0.isLLMKind }
        case .dictionary: { $0.isDictionaryKind }
        }
    }
}

struct AgentProfile: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var providerID: UUID
    var action: ActionKind
    var enabled: Bool
    var name = ""
    var model = ""
    var included = true
    var skillIDs: Set<String>?
    var servers: Set<UUID> = []
    var autoRead: Set<UUID> = []
    var automatic: Bool { action.skillID == "free" }
    var shortcutID: String { "agent." + id.uuidString }

    init(id: UUID = UUID(), providerID: UUID, action: ActionKind, enabled: Bool = true) {
        self.id = id
        self.providerID = providerID
        self.action = action
        self.enabled = enabled
    }

    private enum CodingKeys: String, CodingKey {
        case id, providerID, action, enabled, name, model, included, skillIDs, servers, autoRead
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.providerID = try c.decode(UUID.self, forKey: .providerID)
        self.action = try c.decode(ActionKind.self, forKey: .action)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? ""
        included = try c.decodeIfPresent(Bool.self, forKey: .included) ?? true
        skillIDs = try c.decodeIfPresent(Set<String>.self, forKey: .skillIDs)
        servers = try c.decodeIfPresent(Set<UUID>.self, forKey: .servers) ?? []
        autoRead = try c.decodeIfPresent(Set<UUID>.self, forKey: .autoRead) ?? []
        self.enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    }
}

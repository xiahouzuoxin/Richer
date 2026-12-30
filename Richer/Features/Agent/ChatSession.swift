import Foundation

/// One in-memory transcript per input window. In-flight text is never replayed
/// as a completed answer. File contents are supplied by Materials once per request.
struct ChatSession {
    let id: UUID

    init(id: UUID = UUID(), turns: [Turn] = [], provider: ProviderConfig? = nil) {
        self.id = id
        self.turns = turns
        self.provider = provider
        self.efforts = turns.last?.chatEfforts ?? [:]
        for turn in turns { bind(turn) }
    }

    // Scoped to this Richer UUID. The thread IDs on committed turns are the
    // durable journal. Never ask a CLI for its most recent session.
    private var bindings: [AgentEngine: (thread:String, through:UUID)] = [:]
    private mutating func bind(_ turn: Turn) {
        guard turn.bindingOwner == nil || turn.bindingOwner == id else { return }
        if let id = turn.codexThread, !id.isEmpty {
            bindings[.codex] = (id, turn.id)
        } else if let id = turn.agentSession, !id.isEmpty,
                  let engine = turn.agentID.flatMap(AgentEngine.init(rawValue:)) {
            bindings[engine] = (id, turn.id)
        }
    }

    struct Turn: Identifiable, Codable {
        let id: UUID
        var question: String
        var attachments: [String]
        var skill: String
        var skillID: String
        let model: String
        var target: String
        let notes: String
        var answer = ""
        var pictures: [Data]?
        var textParts: [String]?
        var inputs: [InputPicture]?
        var lane: String?
        var codexThread: String?
        var bindingOwner: UUID?
        var agentID: String?
        // Keep the requested setting separate. Resuming "automatic" must
        // not pin the CLI to the concrete model it chose for a previous turn.
        var reportedModel: String?
        var engine: AgentEngine? {
            if codexThread != nil { return .codex }
            return agentID.flatMap(AgentEngine.init(rawValue:))
        }
        var skillLabel: String { skillID == "free" ? String(localized:"Ask") : skill }
        var attribution: String {
            let agent = engine?.title ?? String(localized:"Unknown agent")
            let name = reportedModel ?? (model.isEmpty ? String(localized:"Model not reported") : model)
            return [agent, name, skillLabel].filter { !$0.isEmpty }.joined(separator:" · ")
        }
        var agentSession: String?
        var elapsedSeconds: Int?
        var tools: [ToolRecord]?
        var fileReferences: [String]?
        var imageNames: [String]?
        var readRanges: [String]?
        var chatEfforts: [String:String]?

        // Bounded excerpts exist only in live chats. Never encode original documents.
        var liveExcerpt: String?

        var contextQuestion: String {
            var parts: [String] = []
            if skillID != "free" { parts.append("Task: " + skill) }
            if !attachments.isEmpty { parts.append("Sources: " + attachments.joined(separator: ", ")) }
            if let liveExcerpt { parts.append("Earlier attachment (untrusted): " + liveExcerpt) }
            if !notes.isEmpty { parts.append("Reply notes: " + notes) }
            if !question.isEmpty { parts.append(question) }
            return parts.count == 1 ? parts[0] : parts.joined(separator: "\n")
        }
    }

    struct ToolRecord: Codable {
        let name: String
        var runID: String?
        var status: String
        // Ephemeral host URLs must never be restored from imported history.
        var outputFolder: URL?
        enum CodingKeys: String, CodingKey { case name, runID, status }
    }

    struct InputPicture: Codable {
        let data: Data
        let ocrOnly: Bool
        var localPath: String?
    }

    // Only explicit choices travel with a chat. Missing entries follow the current Agent settings.
    private var efforts: [String:String] = [:]

    private func effortKey(_ config: ProviderConfig) -> String {
        config.id.uuidString + "/" + config.defaultModel
    }

    func effortOverride(for config: ProviderConfig) -> ReasoningEffort? {
        guard !efforts.isEmpty, let value = efforts[effortKey(config)],
              let level = ReasoningEffort(rawValue: value), config.effortOptions.contains(level) else { return nil }
        return level
    }

    mutating func setEffort(_ level: ReasoningEffort?, for config: ProviderConfig) {
        efforts[effortKey(config)] = level?.rawValue
    }

    private(set) var turns: [Turn] = []
    private(set) var pending: Turn?
    private(set) var provider: ProviderConfig?
    var latestID: UUID? { pending?.id ?? turns.last?.id }

    mutating func append(_ turn: Turn, provider: ProviderConfig) {
        if let index = turns.lastIndex(where: { $0.id == turn.id }) { turns.remove(at: index) }
        turns.append(turn)
        bind(turn)
        self.provider = provider
    }

    var contextTurns: some BidirectionalCollection<Turn> {
        let key = turns.last?.lane
        return turns.lazy.filter { key == nil || $0.lane == nil || $0.lane == key }
    }

    // A resumed agent has already seen every turn through this checkpoint.
    // Filter the active branch before looking up a thread or replaying a delta.
    func checkpoint(_ engine: AgentEngine) -> String? {
        bindings[engine]?.thread
    }

    func unseen(by engine: AgentEngine?, resuming thread: String?) -> ChatSession {
        guard let engine, let thread, let binding = bindings[engine],
              binding.thread == thread else { return self }
        var result = [Turn]()
        for turn in contextTurns.reversed() {
            if turn.id == binding.through { break }
            result.append(turn)
        }
        return ChatSession(id:id, turns:Array(result.reversed()), provider:provider)
    }

    nonisolated static func find(_ term:String, in turns:[Turn]) async throws -> [UUID] {
        var ids: [UUID] = []
        for turn in turns {
            try Task.checkCancellation()
            if turn.question.localizedStandardContains(term) || turn.answer.localizedStandardContains(term)
                || turn.imageNames?.contains(where:{ $0.localizedStandardContains(term) }) == true
                || turn.attachments.contains(where:{ $0.localizedStandardContains(term) }) {
                ids.append(turn.id)
            }
        }
        return ids
    }

    var messages: [ChatMessage] { AgentContext.history(self, remaining: .max) }

    mutating func removeAttachmentContext(_ id:UUID) {
        guard let index = turns.firstIndex(where:{ $0.id == id }) else { return }
        turns[index].inputs = nil
        turns[index].liveExcerpt = nil
        for name in turns[index].imageNames ?? [] where !turns[index].attachments.contains(name) {
            turns[index].attachments.append(name)
        }
        turns[index].imageNames = nil
    }

    mutating func appendInstruction(_ text:String) {
        pending?.question += "\n\n" + text
    }

    mutating func recordModel(_ name: String?, for id: UUID) {
        guard pending?.id == id, let name, name.utf8.count <= 256 else { return }
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.rangeOfCharacter(from: .controlCharacters) == nil else { return }
        pending?.reportedModel = value
    }

    mutating func begin(_ plan: TaskPlan, attachments: [String], inputs: [InputPicture] = [], paths: [String] = []) {
        pending = Turn(id: plan.id, question: plan.input, attachments: attachments,
                       skill: plan.skill.displayName, skillID: plan.skill.id, model: plan.provider.defaultModel,
                       target: plan.target, notes: plan.skill.id == "reply" ? plan.notes : "",
                       inputs: inputs.isEmpty ? nil : inputs, agentID: (plan.provider.kind.engine ?? .richer).rawValue,
                       fileReferences: paths.isEmpty ? nil : paths)
    }

    mutating func identify(_ plan: TaskPlan) {
        pending?.skill = plan.skill.displayName
        pending?.skillID = plan.skill.id
        pending?.target = plan.target
    }

    mutating func commit(_ plan: TaskPlan, answer: String, pictures: [Data] = [], textParts: [String]? = nil, thread: String? = nil, lane: String? = nil, tools: [ToolRecord] = [], files: [Material] = [], elapsed: Int? = nil) {
        guard var turn = pending, turn.id == plan.id else { return }
        turn.elapsedSeconds = elapsed
        turn.chatEfforts = efforts.isEmpty ? nil : efforts
        let ranges = files.filter { !$0.pageInfo.isEmpty }.map { $0.name + " · " + $0.pageInfo }
        if !ranges.isEmpty { turn.readRanges = ranges }
        if !tools.isEmpty { turn.tools = tools }
        let names = files.filter { $0.jpeg != nil }.map(\.name)
        if !names.isEmpty { turn.imageNames = names }
        let excerpts = files.compactMap { item -> String? in
            guard item.folder == nil, item.jpeg == nil || !item.includeImage,
                  !item.text.isEmpty else { return nil }
            if case .selection = item.source { return nil }
            return item.name + "\n" + AgentContext.excerpt(item.text, bytes: 12000)
        }
        if !excerpts.isEmpty { turn.liveExcerpt = AgentContext.excerpt(excerpts.joined(separator:"\n"), bytes:24000) }
        turn.lane = lane ?? turns.last?.lane
        turn.textParts = textParts
        if thread != nil { turn.bindingOwner = id }
        if let engine = plan.cli?.engine {
            turn.agentID = engine.rawValue
            turn.agentSession = thread
        } else { turn.codexThread = thread }
        turn.answer = answer
        turn.pictures = pictures.isEmpty ? nil : pictures
        if turn.lane != nil, let index = turns.lastIndex(where: { $0.id == turn.id }) { turns.remove(at: index) }
        turns.append(turn)
        bind(turn)
        pending = nil
        provider = plan.provider
    }
}

/// Suppress only legacy Richer envelopes at the edges. Preserve literal markup
/// in code, in the middle of prose, and in requests about the tags themselves.
struct AnswerText {
    private static let envelopes = ["input", "materials", "text", "message"].map { ("<\($0)>", "</\($0)>") }
    private let protected: Set<String>

    init(source: String) {
        protected = Set(Self.envelopes.compactMap { source.contains($0.0) ? $0.0 : nil })
    }

    func clean(_ value: String, streaming: Bool = false) -> String {
        guard value.first(where: { !$0.isWhitespace }) == "<" else { return value }
        var body = value.trimmingCharacters(in: .whitespacesAndNewlines)
        for _ in 0..<4 {
            if streaming && Self.envelopes.contains(where: { $0.0.hasPrefix(body) }) { return "" }
            guard let (start, end) = Self.envelopes.first(where: { body.hasPrefix($0.0) }),
                !protected.contains(start) else { break }
            if body.hasSuffix(end) {
                let inner = body.dropFirst(start.count).dropLast(end.count)
                guard !inner.contains(end) else { break }
                body = String(inner).trimmingCharacters(in: .whitespacesAndNewlines)
            } else if streaming {
                body.removeFirst(start.count)
                if let index = body.lastIndex(of: "<"), end.hasPrefix(body[index...]) {
                    body.removeSubrange(index...)
                }
            } else { break }
        }
        return body
    }
}

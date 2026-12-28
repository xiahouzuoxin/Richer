import Foundation

/// One in-memory transcript per input window. In-flight text is never replayed
/// as a completed answer. File contents are supplied by Materials once per request.
struct ChatSession {
    let id: UUID

    init(id: UUID = UUID(), turns: [Turn] = [], provider: ProviderConfig? = nil) {
        self.id = id
        self.turns = turns
        self.provider = provider
    }

    struct Turn: Identifiable, Codable {
        let id: UUID
        var question: String
        var attachments: [String]
        let skill: String
        let skillID: String
        let model: String
        let target: String
        let notes: String
        var answer = ""
        var pictures: [Data]?
        var textParts: [String]?
        var inputs: [InputPicture]?
        var lane: String?
        var codexThread: String?
        var agentID: String?
        var agentSession: String?
        var tools: [ToolRecord]?
        var fileReferences: [String]?
        var imageNames: [String]?
    }

    struct ToolRecord: Codable {
        let name: String
        var runID: String?
        var status: String
    }

    struct InputPicture: Codable {
        let data: Data
        let ocrOnly: Bool
    }

    private(set) var turns: [Turn] = []
    private(set) var pending: Turn?
    private(set) var provider: ProviderConfig?
    var latestID: UUID? { pending?.id ?? turns.last?.id }

    mutating func append(_ turn: Turn, provider: ProviderConfig) {
        if let index = turns.lastIndex(where: { $0.id == turn.id }) { turns.remove(at: index) }
        turns.append(turn)
        self.provider = provider
    }

    func fork(_ key: String, provider destination: ProviderConfig) -> ChatSession {
        let history = turns.filter { $0.lane == nil || $0.lane == key }
        return ChatSession(id: id, turns: history, provider: history.last?.lane == key ? destination : (history.last?.id == turns.last?.id ? provider : nil))
    }

    var contextTurns: [Turn] {
        guard let key = turns.last?.lane else { return turns }
        return turns.filter { $0.lane == nil || $0.lane == key }
    }

    var messages: [ChatMessage] {
        contextTurns.flatMap { turn -> [ChatMessage] in
            var parts: [String] = []
            if turn.skillID != "free" { parts.append("Task: " + turn.skill) }
            if !turn.attachments.isEmpty { parts.append("Sources: " + turn.attachments.joined(separator: ", ")) }
            if !turn.notes.isEmpty { parts.append("Reply notes: " + turn.notes) }
            if !turn.question.isEmpty { parts.append(turn.question) }
            return [.init(role: .user, content: parts.joined(separator: "\n")),
                    .init(role: .assistant, content: turn.answer)]
        }
    }

    mutating func appendInstruction(_ text:String) {
        pending?.question += "\n\n" + text
    }

    mutating func begin(_ plan: TaskPlan, attachments: [String], inputs: [InputPicture] = []) {
        pending = Turn(id: plan.id, question: plan.input, attachments: attachments,
                       skill: plan.skill.displayName, skillID: plan.skill.id, model: plan.provider.defaultModel,
                       target: plan.target, notes: plan.skill.id == "reply" ? plan.notes : "",
                       inputs: inputs.isEmpty ? nil : inputs)
    }

    mutating func commit(_ plan: TaskPlan, answer: String, pictures: [Data] = [], textParts: [String]? = nil, thread: String? = nil, lane: String? = nil, tools: [ToolRecord] = [], files: [Material] = []) {
        guard var turn = pending, turn.id == plan.id else { return }
        if !tools.isEmpty { turn.tools = tools }
        let names = files.filter { $0.jpeg != nil }.map(\.name)
        if !names.isEmpty { turn.imageNames = names }
        if UserDefaults.standard.bool(forKey: HistoryWriter.referencesKey) {
            let paths = files.compactMap { item -> String? in
                guard case .file(let url) = item.source else { return nil }
                return url.path
            }
            if !paths.isEmpty { turn.fileReferences = paths }
        }
        turn.lane = lane ?? turns.last?.lane
        turn.textParts = textParts
        if let engine = plan.cli?.engine {
            turn.agentID = engine.rawValue
            turn.agentSession = thread
        } else { turn.codexThread = thread }
        turn.answer = answer
        turn.pictures = pictures.isEmpty ? nil : pictures
        if turn.lane != nil, let index = turns.lastIndex(where: { $0.id == turn.id }) { turns.remove(at: index) }
        turns.append(turn)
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

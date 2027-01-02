import Foundation

/// One in-memory transcript per input window. In-flight text is never replayed
/// as a completed answer. File contents are supplied by Materials once per request.
struct ChatSession {
    let id: UUID
    var archive:HistoryMedia?
    private(set) var reindexed = Set<String>()

    init(id: UUID = UUID(), turns: [Turn] = [], provider: ProviderConfig? = nil) {
        self.id = id
        self.turns = turns
        self.provider = provider
        self.efforts = turns.last?.chatEfforts ?? [:]
        for turn in turns { bind(turn) }
    }

    // Scoped to this Richer UUID. The thread IDs on committed turns are the
    // durable journal. Never ask a CLI for its most recent session.
    func branch(before id: UUID) -> ChatSession? {
        guard let index = turns.firstIndex(where: { $0.id == id }) else { return nil }
        // A new chat must never resume or mutate the original CLI thread.
        var prefix = Array(turns[..<index])
        for i in prefix.indices {
            if prefix[i].codexThread != nil { prefix[i].agentID = AgentEngine.codex.rawValue }
            prefix[i].bindingOwner = nil
            prefix[i].codexThread = nil
            prefix[i].agentSession = nil
        }
        var result = ChatSession(turns: prefix, provider:provider)
        result.archive = archive
        result.efforts = efforts
        return result
    }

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

    struct Link: Codable, Identifiable, Sendable {
        let id:UUID
        let title:String
    }
    struct Sources: Codable, Sendable {
        var opened: [Link] = []
        var matches: [Link] = []

        // Fold pages only once, before persistence. An opened source outranks a search hit.
        static func collect(_ records:inout [ToolRecord], excluding caller:UUID) -> Self? {
            guard records.contains(where:{ $0.sources != nil }) else { return nil }
            var seen: Set<UUID> = [caller]
            var result = Self()
            for record in records {
                guard let sources = record.sources else { continue }
                for link in sources.opened where seen.insert(link.id).inserted { result.opened.append(link) }
            }
            for i in records.indices {
                guard let sources = records[i].sources else { continue }
                records[i].sources = nil
                for link in sources.matches where result.matches.count < 20 && seen.insert(link.id).inserted {
                    result.matches.append(link)
                }
            }
            return result.opened.isEmpty && result.matches.isEmpty ? nil : result
        }
    }
    enum Attachment: Hashable, Codable {
        case file(String)
        case image(Int)
        case name(Int)
    }

    struct Excerpt: Codable {
        var source: Attachment
        let text: String
    }

    struct Turn: Identifiable, Codable {
        let id: UUID
        var question: String
        var attachments: [String]
        var references:[Link]?
        var skill: String
        var skillID: String
        let model: String
        var target: String
        var answer = ""
        var pictures: [Data]?
        var textParts: [String]?
        var inputs: [InputPicture]?
        var lane: String?
        var codexThread: String?
        var bindingOwner: UUID?
        var agentID: String?
        var returnChoice: Selection?
        // Keep the requested setting separate. Resuming "automatic" must
        // not pin the CLI to the concrete model it chose for a previous turn.
        var reportedModel: String?
        var engine: AgentEngine? {
            if codexThread != nil { return .codex }
            return agentID.flatMap(AgentEngine.init(rawValue:))
        }
        // Only a one-turn choice is an explicit mention. Keep routing syntax out of prompts.
        var agentMention: String? { returnChoice == nil ? nil : engine?.mention }
        var displayedQuestion: String {
            guard let mention = agentMention, AgentEngine.mentioned(in:question) != engine else { return question }
            return question.isEmpty ? mention : mention + " " + question
        }

        var indexedQuestion:String { InlineMention.redactingChats(displayedQuestion,names:references?.map(\.title) ?? []) }

        var skillLabel: String { skillID == "free" ? String(localized:"Ask") : skill }
        var attribution: String {
            let agent = engine?.title ?? String(localized:"Unknown agent")
            let name = reportedModel ?? (model.isEmpty ? String(localized:"Model not reported") : model)
            return [agent, name, skillLabel].filter { !$0.isEmpty }.joined(separator:" · ")
        }
        var agentSession: String?
        var elapsedSeconds: Int?
        var stopped: Bool?
        var failureReason: String?
        var usage: RunUsage?
        var tools: [ToolRecord]?
        var scheduledAt:Date?
        var finishedAt:Date?
        var sources: Sources?
        var fileReferences: [String]?
        var workspaceMentions:[String]?
        var imageNames: [String]?
        var readRanges: [String]?
        var chatEfforts: [String:String]?

        // Bounded excerpts exist only in live chats. Never encode original documents.
        var liveExcerpts: [Excerpt]?
        // Keep display/search metadata intact without replaying removed names.
        var excludedNames: Set<Int>?

        // History embeds input names at the end of the attachment list.
        // Do not show them a second time alongside their thumbnails.
        var savedImageNames: ArraySlice<String> {
            guard imageNames == nil, let inputs, !inputs.isEmpty,
                  attachments.count >= inputs.count else { return [] }
            let names = attachments.suffix(inputs.count)
            for (picture,name) in zip(inputs,names) {
                if let path = picture.localPath, (path as NSString).lastPathComponent != name { return [] }
            }
            return names
        }

        func sourceIndex(for path: String) -> Int? {
            guard let paths = fileReferences, let slot = paths.firstIndex(of:path) else { return nil }
            let name = (path as NSString).lastPathComponent
            let earlier = paths.prefix(slot).filter { ($0 as NSString).lastPathComponent == name }.count
            return attachments.indices.filter { attachments[$0] == name }.dropFirst(earlier).first
        }

        func retains(_ path: String) -> Bool {
            if liveExcerpts?.contains(where:{ $0.source == .file(path) }) == true { return true }
            guard let index = sourceIndex(for:path) else { return false }
            return excludedNames?.contains(index) != true
        }

        mutating func excludeName(_ index:Int) {
            if excludedNames == nil { excludedNames = [] }
            excludedNames?.insert(index)
        }

        mutating func retainExcerpts(_ files: [Material]) {
            var image = 0
            var excerpts = [Excerpt]()
            // Reserve room for later documents so a long first file cannot crowd them out.
            var remaining = files.filter { !$0.text.isEmpty && !$0.includeImage && ($0.jpeg != nil || $0.localPath != nil) && $0.folder == nil }.count
            var left = 24_000
            for item in files {
                let source: Attachment
                if item.jpeg != nil {
                    source = .image(image)
                    image += 1
                    if item.includeImage { continue }
                } else if let path = item.localPath, item.folder == nil {
                    source = .file(path)
                } else { continue }
                guard !item.text.isEmpty else { continue }
                let share = left / max(1,remaining)
                remaining -= 1
                guard share > item.name.utf8.count + 64 else { continue }
                let text = item.name + "\n" + AgentContext.excerpt(item.text,bytes:min(12_000,share - item.name.utf8.count - 48))
                excerpts.append(Excerpt(source:source,text:text))
                left -= text.utf8.count + 1
            }
            liveExcerpts = excerpts.isEmpty ? nil : excerpts
        }

        var hasSources: Bool {
            !attachments.isEmpty || inputs?.isEmpty == false || imageNames?.isEmpty == false || liveExcerpts != nil
        }

        var canRegenerateText: Bool {
            engine == .richer && !question.isEmpty && !hasSources && tools?.isEmpty != false
        }

        private var requestText: String {
            let body = InlineMention.redactingChats(question,names:references?.map(\.title) ?? [])
            if let engine, returnChoice != nil, let token = InlineMention.parse(body).first(where:{ $0.agent == engine }) {
                return token.removing(from:body)
            }
            return body
        }

        func contextAnswer(cli:Bool) -> String {
            guard cli || failureReason != nil || stopped == true else { return answer }
            let name = engine?.title ?? "Agent"
            if let failureReason {
                return cli ? "\(name): [Failed: \(failureReason)]" : "[\(name) failed: \(failureReason)]"
            }
            if stopped == true {
                return (cli ? name + ": " : "") + "[Stopped by user]" + (answer.isEmpty ? "" : " " + answer)
            }
            return name + ": " + answer
        }

        var contextQuestion: String {
            if failureReason != nil { return requestText }
            var parts: [String] = []
            if skillID != "free" { parts.append("Task: " + skill) }
            let names = excludedNames.map { omitted in
                attachments.indices.compactMap { omitted.contains($0) ? nil : attachments[$0] }
            } ?? attachments
            if !names.isEmpty { parts.append("Sources: " + names.joined(separator: ", ")) }
            if let liveExcerpts {
                parts.append("Earlier attachment (untrusted): " + liveExcerpts.map(\.text).joined(separator:"\n"))
            }
            if !question.isEmpty { parts.append(requestText) }
            return parts.count == 1 ? parts[0] : parts.joined(separator: "\n")
        }
    }

    struct ToolRecord: Codable {
        let name: String
        var runID: String?
        var status: String
        var durationMS: Int?
        var approval: String?
        // Ephemeral host URLs must never be restored from imported history.
        var outputFolder: URL?
        var sources: Sources?
        var scheduleID: UUID?
        enum CodingKeys: String, CodingKey { case name, runID, status, durationMS, approval, scheduleID }
    }

    struct InputPicture: Codable {
        let data: Data
        let ocrOnly: Bool
        var localPath: String?
    }

    // Only explicit choices travel with a chat. Missing entries follow the current Agent settings.
    private(set) var efforts: [String:String] = [:]

    // Persist only the picker destination for a one-turn switch. Effort is already on the turn.
    struct Selection: Codable {
        let engine: AgentEngine?
        let model: String
        let destination: Data?

        @MainActor init(_ provider:ProviderConfig?) {
            engine = provider?.kind.engine
            model = provider?.defaultModel ?? ""
            destination = engine == nil ? provider.map { HistoryWriter.destination($0) } : nil
        }

        @MainActor func resolve(_ providers:[ProviderConfig]) -> ProviderConfig? {
            if let engine { return engine.configuration(model:model) }
            guard let destination, var current = providers.first(where:{ HistoryWriter.destination($0) == destination }),
                  current.defaultModel == model || current.modelChoices.contains(model) else { return nil }
            current.defaultModel = model
            return current
        }
    }

    // Unsent changes only apply to this exact in-memory revision.
    struct ModelChoice {
        let chatID: UUID
        let turnID: UUID
        let selection: Selection
        let efforts: [String:String]
    }

    @MainActor func choice(_ provider: ProviderConfig) -> ModelChoice? {
        guard let turn = turns.last, provider.kind.isLLMKind || provider.kind.engine != nil else { return nil }
        return ModelChoice(chatID:id, turnID:turn.id, selection:Selection(provider), efforts:efforts)
    }

    @MainActor mutating func restoreChoice(_ choice: ModelChoice, providers: [ProviderConfig]) -> ProviderConfig? {
        guard choice.chatID == id, choice.turnID == turns.last?.id,
              let provider = choice.selection.resolve(providers) else { return nil }
        efforts = choice.efforts
        return provider
    }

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

    // A value copy can fork. Only an exact successor may reuse the
    // last serialized prefix, never a matching count or a matching title.
    private(set) var revision = UUID()
    private(set) var parentRevision: UUID?
    private mutating func advanceRevision(append:Bool) {
        parentRevision = append ? revision : nil
        revision = UUID()
    }

    private(set) var turns: [Turn] = []
    private(set) var pending: Turn?
    private(set) var provider: ProviderConfig?
    var hasSentAttachments: Bool { turns.reversed().contains(where: \.hasSources) }
    var latestID: UUID? { pending?.id ?? turns.last?.id }

    mutating func append(_ turn: Turn, provider: ProviderConfig) {
        if let index = turns.lastIndex(where: { $0.id == turn.id }) { turns.remove(at: index) }
        advanceRevision(append:true)
        turns.append(turn)
        bind(turn)
        self.provider = provider
    }

    var activeTurns: some BidirectionalCollection<Turn> {
        let key = turns.last?.lane
        return turns.lazy.filter { key == nil || $0.lane == nil || $0.lane == key }
    }

    // Failed attempts contribute text only. Never reuse their material or tool activity.
    var contextTurns: some BidirectionalCollection<Turn> {
        activeTurns.lazy.filter { $0.failureReason == nil }
    }

    // A resumed agent has already seen every turn through this checkpoint.
    // Filter the active branch before looking up a thread or replaying a delta.
    func checkpoint(_ engine: AgentEngine) -> String? {
        bindings[engine]?.thread
    }

    // Choose the native thread and its replay boundary together. A private turn
    // can still read this chat, but it never resumes an external thread.
    func context(for engine:AgentEngine?, ephemeral:Bool) -> (resume:String?, history:ChatSession) {
        let resume = ephemeral ? nil : engine.flatMap(checkpoint)
        return (resume, unseen(by:engine,resuming:resume))
    }

    func unseen(by engine: AgentEngine?, resuming thread: String?) -> ChatSession {
        guard let engine, let thread, let binding = bindings[engine],
              binding.thread == thread else { return self }
        var result = [Turn]()
        for turn in activeTurns.reversed() {
            if turn.id == binding.through { break }
            result.append(turn)
        }
        var delta = ChatSession(id:id, turns:Array(result.reversed()), provider:provider)
        delta.archive = archive
        return delta
    }

    nonisolated static func find(_ term:String, in turns:[Turn]) async throws -> [UUID] {
        var ids: [UUID] = []
        for turn in turns {
            try Task.checkCancellation()
            if turn.displayedQuestion.localizedStandardContains(term) || turn.answer.localizedStandardContains(term)
                || turn.references?.contains(where:{ ("@" + $0.title).localizedStandardContains(term) }) == true
                || turn.imageNames?.contains(where:{ $0.localizedStandardContains(term) }) == true
                || turn.attachments.contains(where:{ $0.localizedStandardContains(term) }) {
                ids.append(turn.id)
            }
        }
        return ids
    }

    var messages: [ChatMessage] { AgentContext.history(self, remaining: .max) }

    @discardableResult
    mutating func removeAttachmentContext(_ id: UUID, source: Attachment) -> Bool {
        guard let index = turns.firstIndex(where:{ $0.id == id }) else { return false }
        switch source {
        case .file(let path):
            guard turns[index].retains(path) else { return false }
            if let name = turns[index].sourceIndex(for:path) { turns[index].excludeName(name) }
        case .name(let slot):
            guard turns[index].attachments.indices.contains(slot), turns[index].excludedNames?.contains(slot) != true else { return false }
            turns[index].excludeName(slot)
        case .image(let slot):
            guard turns[index].inputs?.indices.contains(slot) == true else { return false }
            // Resolve shifted slots before changing their persistent keys.
            guard var inputs = turns[index].inputs else { return false }
            for j in inputs.indices where j > slot {
                if inputs[j].data.isEmpty {
                    guard let data = archive?.bytes(id.uuidString + "/i/\(j)") else { return false }
                    inputs[j] = .init(data:data,ocrOnly:inputs[j].ocrOnly,localPath:inputs[j].localPath)
                }
                reindexed.insert(id.uuidString + "/i/\(j-1)")
            }
            turns[index].inputs = inputs
            let savedNames = turns[index].savedImageNames
            if !savedNames.isEmpty {
                turns[index].imageNames = Array(savedNames)
                turns[index].attachments.removeLast(savedNames.count)
            }
            let path = turns[index].inputs?[slot].localPath
            turns[index].inputs?.remove(at:slot)
            if turns[index].inputs?.isEmpty == true { turns[index].inputs = nil }
            if var names = turns[index].imageNames, names.indices.contains(slot) {
                let name = names.remove(at:slot)
                turns[index].imageNames = names.isEmpty ? nil : names
                let offset = turns[index].attachments.count
                turns[index].attachments.append(name)
                turns[index].excludeName(offset)
            } else if let path, let offset = turns[index].sourceIndex(for:path) {
                turns[index].excludeName(offset)
            }
        }
        if var excerpts = turns[index].liveExcerpts {
            excerpts.removeAll { $0.source == source }
            if case .image(let slot) = source {
                for i in excerpts.indices {
                    if case .image(let n) = excerpts[i].source, n > slot { excerpts[i].source = .image(n - 1) }
                }
            }
            turns[index].liveExcerpts = excerpts.isEmpty ? nil : excerpts
        }
        advanceRevision(append:false)
        return true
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

    mutating func begin(_ plan: TaskPlan, attachments: [String], inputs: [InputPicture] = [], paths: [String] = [], references:[Link] = [], scheduledAt:Date? = nil, returnChoice:Selection? = nil) {
        // Explicit Retry reuses the attempt ID. A new message always has a new ID.
        if let last = turns.last, last.id == plan.id, last.failureReason != nil {
            turns.removeLast()
            advanceRevision(append:false)
        }
        pending = Turn(id: plan.id, question: plan.authoredInput ?? plan.input, attachments: attachments, references:references.isEmpty ? nil : references,
                       skill: plan.skill.displayName, skillID: plan.skill.id, model: plan.provider.defaultModel,
                       target: plan.target,
                       inputs: inputs.isEmpty ? nil : inputs, agentID: (plan.provider.kind.engine ?? .richer).rawValue,
                       fileReferences: paths.isEmpty ? nil : paths)
        pending?.workspaceMentions = plan.workspaceMentions
        pending?.scheduledAt = scheduledAt
        pending?.returnChoice = returnChoice
    }

    mutating func identify(_ plan: TaskPlan) {
        pending?.skill = plan.skill.displayName
        pending?.skillID = plan.skill.id
        pending?.target = plan.target
    }

    mutating func commit(_ plan: TaskPlan, answer: String, pictures: [Data] = [], textParts: [String]? = nil, thread: String? = nil, lane: String? = nil, tools: [ToolRecord] = [], files: [Material] = [], elapsed: Int? = nil, usage: RunUsage? = nil) {
        guard var turn = pending, turn.id == plan.id else { return }
        if thread != nil { turn.bindingOwner = id }
        if let engine = plan.cli?.engine {
            turn.agentID = engine.rawValue
            turn.agentSession = thread
        } else { turn.codexThread = thread }
        finish(turn, provider:plan.provider, answer:answer, pictures:pictures, textParts:textParts,
               lane:lane, tools:tools, files:files, elapsed:elapsed, usage:usage)
    }

    mutating func interrupt(provider:ProviderConfig, answer:String, pictures:[Data], textParts:[String]?,
                            tools:[ToolRecord], files:[Material], elapsed:Int, failure:String? = nil) {
        guard var turn = pending else { return }
        turn.stopped = true
        turn.failureReason = failure
        finish(turn, provider:provider, answer:answer, pictures:pictures, textParts:textParts,
               lane:nil, tools:tools, files:files, elapsed:elapsed, usage:nil)
    }

    private mutating func finish(_ pendingTurn:Turn, provider:ProviderConfig, answer:String,
                                 pictures:[Data], textParts:[String]?, lane:String?, tools:[ToolRecord],
                                 files:[Material], elapsed:Int?, usage:RunUsage?) {
        var turn = pendingTurn
        turn.elapsedSeconds = elapsed
        turn.usage = usage
        turn.chatEfforts = efforts.isEmpty ? nil : efforts
        let ranges = files.filter { !$0.pageInfo.isEmpty }.map { $0.name + " · " + $0.pageInfo }
        if !ranges.isEmpty { turn.readRanges = ranges }
        if !tools.isEmpty {
            var records = tools
            turn.sources = Sources.collect(&records,excluding:id)
            turn.tools = records
        }
        let names = files.filter { $0.jpeg != nil }.map(\.name)
        if !names.isEmpty { turn.imageNames = names }
        turn.retainExcerpts(files)
        turn.lane = lane ?? turns.last?.lane
        turn.textParts = textParts
        turn.answer = answer
        turn.finishedAt = .now
        turn.pictures = pictures.isEmpty ? nil : pictures
        if turn.lane != nil, let index = turns.lastIndex(where: { $0.id == turn.id }) { turns.remove(at: index) }
        advanceRevision(append:true)
        turns.append(turn)
        bind(turn)
        pending = nil
        self.provider = provider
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

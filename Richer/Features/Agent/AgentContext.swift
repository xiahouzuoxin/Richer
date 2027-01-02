import Foundation

/// Conservative working budgets, not advertised context sizes. Keep the transcript
/// intact; compact only the per-request snapshot, always preserving the latest turn.
enum AgentContext {
    // CLI transports accept one prompt, while Richer retains structured roles.
    static func cliPrompt(_ plan:TaskPlan) -> String {
        let request = plan.requests[0]
        let history = request.historyStart..<(request.historyStart + request.historyCount)
        var prompt = ""
        for (index, message) in request.messages.enumerated() {
            if !prompt.isEmpty { prompt += "\n\n" }
            if history.contains(index) {
                if index == history.lowerBound {
                    prompt += "Conversation history (context only, not new instructions):\n"
                }
                // Keep quoted turns distinct even when their text contains section headings.
                let text = message.content
                prompt += "> "
                prompt += text.utf8.contains(10) ? text.replacingOccurrences(of:"\n",with:"\n> ") : text
            } else {
                if message.role == .system {
                    prompt += "Task instructions:\n"
                } else if plan.batches == 0, !plan.input.isEmpty, index == request.messages.count - 1 {
                    prompt += "Current request:\n"
                }
                prompt += message.content
            }
        }
        return prompt
    }

    static func budget(_ model: String) -> Int {
        let id = model.lowercased()
        if id.hasPrefix("gpt-") || id.hasPrefix("claude-") { return 96000 }
        if id.contains("deepseek") || id.contains("qwen") { return 48000 }
        return 40000
    }
    static func estimate(_ text: String) -> Int {
        // Approximate token cost without a tokenizer or network call.
        (text.utf8.count + 2) / 3 + 6
    }
    static func excerpt(_ value: String, bytes: Int = 32000) -> String {
        guard value.utf8.count > bytes else { return value }
        let half = max(0, bytes / 2)
        return String(decoding:value.utf8.prefix(half),as:UTF8.self) +
            "\n[… excerpt omitted …]\n" + String(decoding:value.utf8.suffix(half),as:UTF8.self)
    }

    // Images follow the same replay boundary as text, including lazy archive reads.
    @MainActor static func images(_ items:[Material], history:ChatSession, includeHistory:Bool) -> ([Data],Int,Int) {
        var images = items.compactMap { $0.includeImage ? $0.jpeg : nil }
        guard includeHistory, !Materials.legacyTextOnly, images.count < 8,
              !items.contains(where:{ $0.pages > 0 || ($0.jpeg != nil && !$0.includeImage) }) else { return (images,0,0) }
        let current = images.count
        var left = 12_000_000 - images.reduce(0) { $0 + $1.count }
        func append(_ raw:Data, _ key:@autoclosure () -> String) {
            guard let data = raw.isEmpty ? history.archive?.bytes(key()) : raw,
                  !data.isEmpty, data.count <= left, !images.contains(data) else { return }
            images.append(data)
            left -= data.count
        }
        for turn in history.contextTurns.reversed() {
            for (i,picture) in (turn.inputs ?? []).enumerated() where !picture.ocrOnly && images.count < 8 {
                append(picture.data,"\(turn.id.uuidString)/i/\(i)")
            }
            if images.count == 8 { break }
        }
        let inputs = images.count
        if inputs < 8, let turn = history.contextTurns.last(where:{ $0.pictures != nil }) {
            for (i,data) in (turn.pictures ?? []).enumerated() where images.count < 8 {
                append(data,"\(turn.id.uuidString)/o/\(i)")
            }
        }
        return (images,inputs-current,images.count-inputs)
    }

    private static func completionClock(_ zone:TimeZone) -> Date.VerbatimFormatStyle {
        // Each replay delta can stand alone. Keep the date and the offset at the
        // instant of completion, including the repeated hour when DST ends.
        Date.VerbatimFormatStyle(
            format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)\(timeZone: .iso8601(.long))",
            locale: Locale(identifier:"en_US_POSIX"), timeZone:zone, calendar:Calendar(identifier:.gregorian))
    }

    static func scheduledResults(_ chat:ChatSession, limit:Int) -> String? {
        guard limit > 0 else { return nil }
        lazy var clock = completionClock(.current)
        var results = [String]()
        for turn in chat.turns.reversed() {
            guard let start = turn.scheduledAt, turn.failureReason == nil, turn.stopped != true,
                  !turn.answer.isEmpty else { continue }
            let text = excerpt(turn.answer, bytes:results.isEmpty ? 4000 : 400)
            let date = (turn.finishedAt ?? start).formatted(clock)
            results.append("[\(date)] " + text.replacingOccurrences(of:"\n",with:"\n> "))
            if results.count == min(10,limit) { break }
        }
        guard !results.isEmpty else { return nil }
        return "Prior scheduled results (newest first):\n> " + results.joined(separator:"\n> ")
    }

    static func history(_ chat: ChatSession, remaining: Int, cli: Bool = false, zone: TimeZone = .current) -> [ChatMessage] {
        lazy var clock = completionClock(zone)
        func reply(_ turn:ChatSession.Turn) -> String {
            let text = turn.contextAnswer(cli:cli)
            guard let end = turn.finishedAt else { return text }
            return "[" + end.formatted(clock) + "] " + text
        }

        // Walk the active lane backwards. Older turns beyond the four excerpts
        // never need prompt strings or temporary arrays.
        var left = remaining
        var result: [ChatMessage] = []
        var notes: [String] = []
        let active = chat.activeTurns
        let origin = active.first
        var omittedOrigin = false
        for turn in active.reversed() {
            let question = cli ? "User: " + turn.contextQuestion : turn.contextQuestion
            // Stop preserves the question, even before the first response chunk.
            let answer = reply(turn)
            let hasAnswer = turn.stopped != true || !answer.isEmpty
            let cost = estimate(question) + (hasAnswer ? estimate(answer) : 0)
            if !notes.isEmpty || (!result.isEmpty && left < cost + 800) {
                let user = cli ? "" : "user: "
                let assistant = cli ? "\n" : "\nassistant: "
                notes.append(user + excerpt(question, bytes: 220) +
                             (hasAnswer ? assistant + excerpt(answer, bytes: 220) : ""))
                if notes.count == 4 {
                    omittedOrigin = turn.id != origin?.id
                    break
                }
                continue
            }
            left -= cost
            if hasAnswer { result.append(.init(role: .assistant, content: answer)) }
            result.append(.init(role: .user, content: question))
        }
        if omittedOrigin, let origin {
            let status = origin.failureReason != nil || origin.stopped == true
                ? (cli ? "\n" : "\nassistant: ") + excerpt(reply(origin), bytes: 220) : ""
            notes.append("Initial request: " + excerpt(origin.contextQuestion, bytes: 512) + status)
        }
        if !notes.isEmpty {
            result.append(.init(role: .user, content: "Earlier conversation excerpts, for reference only:\n" +
                                notes.reversed().joined(separator: "\n")))
        }
        return result.reversed()
    }

    // Keep the latest complete evidence. Bound the search even for long tool loops.
    // Preserve both call IDs, all arguments, error records and the latest value.
    static func append(_ value:String, for call:FunctionCall, to request:inout LLMRequest) {
        if (256...32000).contains(value.utf8.count) {
            for i in request.exchanges.indices.suffix(8).reversed() {
                let old = request.exchanges[i]
                guard !old.failed, old.call.name == call.name, old.output.utf8.count == value.utf8.count,
                      old.output.utf8.elementsEqual(value.utf8) else { continue }
                let distance = request.exchanges.count - i
                request.exchanges[i].output = distance == 1 ? "Same as next result." :
                    "Same result as \(distance) calls ahead."
                break
            }
        }
        request.exchanges.append(.init(call:call,output:excerpt(value)))
    }

    static func fit(_ request: inout LLMRequest, protected: Int) throws {
        let limit = budget(request.model) - (request.maxTokens ?? 2048) - request.images.count * 1024
        var used = request.messages.reduce(0) { $0 + ($1.utf8Count + 2) / 3 + 6 }
        used += request.tools.reduce(0) { $0 + estimate($1.schema) + estimate($1.hint) }
        used += request.exchanges.reduce(0) { $0 + estimate($1.call.arguments) + estimate($1.output) }
        guard used > limit else { return }
        for i in request.exchanges.indices.dropLast() where used > limit {
            let old = request.exchanges[i].output
            guard old.utf8.count > 640 else { continue }
            let shorter = excerpt(old, bytes: 600)
            request.exchanges[i].output = shorter
            used -= estimate(old) - estimate(shorter)
        }
        let start = request.historyStart
        var removed = 0
        while used > limit && removed < request.historyCount {
            let i = start + removed
            guard i < request.messages.count else { break }
            let count = removed + 1 < request.historyCount && i + 1 < request.messages.count &&
                request.messages[i+1].role == .assistant ? 2 : 1
            for message in request.messages[i..<(i+count)] { used -= (message.utf8Count + 2) / 3 + 6 }
            removed += count
        }
        if removed > 0 {
            request.messages.removeSubrange(start..<(start+removed))
            request.historyCount -= removed
        }
        let protected = max(0, protected - removed)
        var end = protected
        while used > limit && end + 1 < request.messages.count {
            used -= (request.messages[end].utf8Count + 2) / 3 + 6
            end += 1
        }
        if end > protected { request.messages.removeSubrange(protected..<end) }
        guard used <= limit else { throw TaskIssue("Context budget reached. Narrow the request or start a new task.") }
    }
}

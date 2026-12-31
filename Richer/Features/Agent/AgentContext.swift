import Foundation

/// Conservative working budgets, not advertised context sizes. Keep the transcript
/// intact; compact only the per-request snapshot, always preserving the latest turn.
enum AgentContext {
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

    static func history(_ chat: ChatSession, remaining: Int) -> [ChatMessage] {
        // Walk the active lane backwards. Older turns beyond the four excerpts
        // never need prompt strings or temporary arrays.
        var left = remaining
        var result: [ChatMessage] = []
        var notes: [String] = []
        let active = chat.contextTurns
        let origin = active.first
        var omittedOrigin = false
        for turn in active.reversed() {
            let question = turn.contextQuestion
            // Stop preserves the question, even before the first response chunk.
            let hasAnswer = turn.stopped != true || !turn.answer.isEmpty
            let cost = estimate(question) + (hasAnswer ? estimate(turn.answer) : 0)
            if !notes.isEmpty || (!result.isEmpty && left < cost + 800) {
                notes.append("user: " + excerpt(question, bytes: 220) +
                             (hasAnswer ? "\nassistant: " + excerpt(turn.answer, bytes: 220) : ""))
                if notes.count == 4 {
                    omittedOrigin = turn.id != origin?.id
                    break
                }
                continue
            }
            left -= cost
            if hasAnswer { result.append(.init(role: .assistant, content: turn.answer)) }
            result.append(.init(role: .user, content: question))
        }
        if omittedOrigin, let origin {
            notes.append("Initial request: " + excerpt(origin.contextQuestion, bytes: 512))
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

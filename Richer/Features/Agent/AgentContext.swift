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

    static func history(_ rows: [ChatMessage], remaining: Int) -> [ChatMessage] {
        guard rows.count > 2 else { return rows }
        var start = rows.count
        var left = remaining
        while start >= 2 {
            let cost = estimate(rows[start-2].content) + estimate(rows[start-1].content)
            if start != rows.count && left < cost + 800 { break }
            left -= cost
            start -= 2
        }
        guard start > 0 else { return rows }
        let notes = rows[max(0,start-8)..<start].map {
            $0.role.rawValue + ": " + excerpt($0.content, bytes: 220)
        }.joined(separator:"\n")
        return [.init(role:.user, content:"Earlier conversation excerpts, for reference only:\n" + notes)] + rows[start...]
    }

    static func fit(_ request: inout LLMRequest, protected: Int) throws {
        let limit = budget(request.model) - (request.maxTokens ?? 2048) - request.images.count * 1024
        var used = request.messages.reduce(0) { $0 + estimate($1.content) }
        used += request.tools.reduce(0) { $0 + estimate($1.schema) + estimate($1.hint) }
        used += request.exchanges.reduce(0) { $0 + estimate($1.call.arguments) + estimate($1.output) }
        guard used > limit else { return }
        for i in request.exchanges.indices.dropLast() where used > limit {
            let old = request.exchanges[i].output
            let shorter = excerpt(old, bytes: 600)
            request.exchanges[i].output = shorter
            used -= estimate(old) - estimate(shorter)
        }
        while used > limit && request.messages.count > protected + 1 {
            used -= estimate(request.messages.remove(at:protected).content)
        }
        guard used <= limit else { throw TaskIssue("Context budget reached. Narrow the request or start a new task.") }
    }
}

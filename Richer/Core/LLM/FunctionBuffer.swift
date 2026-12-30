import Foundation

/// Each provider stream owns its fragments. Never dispatch on a partial JSON delta.
struct FunctionBuffer {
    typealias Object = [String: Any]
    private struct Fragment {
        var id = ""
        var name = ""
        var arguments = ""
    }
    private var parts: [Int: Fragment] = [:]

    /// Parse each event once for both text and tool fragments. Only streams
    /// that advertised tools may accumulate calls. Malformed tool data fails closed.
    @discardableResult
    mutating func read(_ data: Data, format: LLMRequest.WireFormat, tools: Bool = true) throws -> Object {
        if !tools { return (try? JSONSerialization.jsonObject(with:data) as? Object) ?? [:] }
        guard let event = try JSONSerialization.jsonObject(with: data) as? Object else { return [:] }
        if event["error"] != nil { throw LLMError.decoding("Tool stream failed.") }
        if format == .claude {
            let index = event["index"] as? Int ?? 0
            if let block = event["content_block"] as? Object, block["type"] as? String == "tool_use" {
                parts[index] = Fragment(id: block["id"] as? String ?? "", name: block["name"] as? String ?? "")
                if let input = block["input"] as? Object, !input.isEmpty {
                    parts[index]?.arguments = try Self.encoded(input)
                }
            } else if let delta = event["delta"] as? Object, let json = delta["partial_json"] as? String {
                parts[index]?.arguments += json
            }
        } else {
            let choice = (event["choices"] as? [Object])?.first
            let delta = (choice?["delta"] ?? event["message"]) as? Object
            for (i, tool) in (delta?["tool_calls"] as? [Object] ?? []).enumerated() {
                let index = tool["index"] as? Int ?? i
                var part = parts.removeValue(forKey:index) ?? Fragment()
                if let id = tool["id"] as? String { part.id = id }
                if format == .ollama && part.id.isEmpty { part.id = UUID().uuidString }
                if let fn = tool["function"] as? Object {
                    part.name += fn["name"] as? String ?? ""
                    if let object = fn["arguments"] as? Object { part.arguments = try Self.encoded(object) }
                    else { part.arguments += fn["arguments"] as? String ?? "" }
                }
                parts[index] = part
            }
        }
        guard parts.count <= 16, parts.values.allSatisfy({ $0.arguments.utf8.count < 64000 && $0.name.utf8.count <= 256 }) else {
            throw LLMError.decoding("Oversized tool call.")
        }
        return event
    }

    private static func encoded(_ input: Object) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: input), as: UTF8.self)
    }

    func finish(complete: Bool) throws -> [TextDelta] {
        try parts.sorted(by: { $0.key < $1.key }).map { _, part in
            guard complete, !part.id.isEmpty, !part.name.isEmpty else { throw LLMError.decoding("Incomplete tool call.") }
            return .init(text: "", call: .init(id: part.id, name: part.name,
                                              arguments: part.arguments.isEmpty ? "{}" : part.arguments))
        }
    }
}

// A wire sentinel at the start of a response is ambiguous until complete.
// Do not interpret arguments from prose, quotes, or Markdown code examples.
enum ToolEnvelope {
    private static let starts = ["<|", "<｜", "<tool_call>", "<function_calls>"]
    static func pending(_ text:String) -> Bool {
        guard let byte = text.utf8.first, byte == 60 || byte <= 32 else { return false }
        let prefix = text.utf8.prefix(96).drop(while: { $0 <= 32 })
        guard let first = prefix.first else { return text.utf8.count < 96 }
        guard first == 60 else { return false }
        let head = String(decoding:prefix.prefix(24),as:UTF8.self)
        return starts.contains { head.hasPrefix($0) || $0.hasPrefix(head) }
    }
    static func leaked(_ text:String) -> Bool {
        guard pending(text) else { return false }
        let body = text.trimmingCharacters(in:.whitespacesAndNewlines)
        if body.hasPrefix("<tool_call>") { return body.hasSuffix("</tool_call>") }
        if body.hasPrefix("<function_calls>") { return body.hasSuffix("</function_calls>") }
        guard let end = body.prefix(64).firstIndex(of:">") else { return false }
        let tag = body[body.index(after:body.startIndex)..<end]
        return tag.hasSuffix("calls") && body.hasSuffix("</" + tag + ">")
    }
}

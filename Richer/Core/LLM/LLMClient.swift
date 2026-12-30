import Foundation

struct ChatMessage: Sendable, Equatable {
    enum Role: String, Sendable { case system, user, assistant }
    let role: Role
    private let text: String
    // A batch holds a slice of the immutable source until preview or dispatch.
    // Ordinary messages keep just the text and a nil reference.
    private final class Excerpt: Sendable {
        let bytes: Substring.UTF8View
        init(_ bytes: Substring.UTF8View) { self.bytes = bytes }
    }
    private let excerpt: Excerpt?

    init(role: Role, content: String) {
        self.role = role
        text = content
        excerpt = nil
    }

    init(documentHeader: String, bytes: Substring.UTF8View) {
        role = .user
        text = documentHeader
        excerpt = Excerpt(bytes)
    }

    // Budget document slices without first allocating their complete prompt.
    var utf8Count: Int { text.utf8.count + (excerpt?.bytes.count ?? 0) }

    var content: String {
        guard let excerpt else { return text }
        return text + String(decoding: excerpt.bytes, as: UTF8.self)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.role == rhs.role && lhs.content == rhs.content
    }
}

struct LLMRequest: Sendable {
    // Local-only span. System, current user and reference messages never enter it.
    var historyStart = 1
    var historyCount = 0
    let model: String
    var messages: [ChatMessage]
    let temperature: Double
    var images: [Data] = []
    var tools: [FunctionSpec] = []
    var exchanges: [ToolExchange] = []
    let maxTokens: Int?
    var reportUsage: (@Sendable (Int,Int,Int) -> Void)?

    init(model: String, messages: [ChatMessage], temperature: Double = 0.3, maxTokens: Int? = 2048) {
        self.model = model
        self.messages = messages
        self.temperature = temperature
        self.maxTokens = maxTokens
    }
}

struct TextDelta: Sendable, Equatable {
    let text: String
    var image: Data?
    var call: FunctionCall?
    var model: String?
}

struct FunctionSpec: Sendable {
    let name: String
    let hint: String
    let schema: String
    // JSONSerialization returns immutable JSON containers by default. Only
    // internally decoded objects are shared across turns of this request.
    private final class Parsed: @unchecked Sendable {
        let value: Any
        init(_ json:String) throws { value = try JSONSerialization.jsonObject(with:Data(json.utf8)) }
    }
    private let parsed: Parsed?

    init(name:String,hint:String,schema:String) {
        self.name = name
        self.hint = hint
        self.schema = schema
        parsed = nil
    }

    init(discovered name:String,hint:String,json:String) throws {
        self.name = name
        self.hint = hint
        let decoded = try Parsed(json)
        let data = try JSONSerialization.data(withJSONObject:decoded.value,options:.withoutEscapingSlashes)
        schema = String(decoding:data,as:UTF8.self)
        parsed = data.count <= 4096 ? decoded : nil
    }

    func parameters() throws -> Any {
        if let parsed { return parsed.value }
        return try JSONSerialization.jsonObject(with:Data(schema.utf8))
    }
}
struct FunctionCall: Sendable, Equatable {
    let id: String
    let name: String
    let arguments: String
}
struct ToolExchange: Sendable {
    let call: FunctionCall
    var output: String
    var failed = false
    var sameResponse = false
}

protocol LLMClient: Sendable {
    var supportsTools: Bool { get }
    func stream(_ request: LLMRequest) -> AsyncThrowingStream<TextDelta, Error>
}

extension LLMClient { var supportsTools: Bool { false } }

enum LLMError: LocalizedError {
    case missingAPIKey
    case invalidEndpoint
    case http(status: Int, body: String)
    case decoding(String)
    case noActiveProvider

    var errorDescription: String? {
        switch self {
        case .missingAPIKey: "API key is missing for this provider."
        case .invalidEndpoint: "Provider endpoint URL is invalid."
        case .http(let status, let body): "HTTP \(status): \(body)"
        case .decoding(let msg): "Decoding error: \(msg)"
        case .noActiveProvider: "No active LLM provider is configured. Open Settings → Providers."
        }
    }
}

extension Data {
    var chatImageType: String { starts(with:[137,80,78,71,13,10,26,10]) ? "image/png" : "image/jpeg" }
}

extension LLMRequest {
    enum WireFormat { case responses, chat, claude, ollama }

    // Serialize the envelope once. Base64 uses only JSON-safe ASCII. Encode in
    // multiples of three to avoid padding between chunks or a second full body.
    func encodedBody(_ fields:[String:Any], format:WireFormat) throws -> Data {
        var body = fields
        let key = format == .responses ? "input" : "messages"
        guard !images.isEmpty, messages.contains(where:{ $0.role == .user }) else {
            body[key] = wireMessages(format)
            return try JSONSerialization.data(withJSONObject:body,options:.withoutEscapingSlashes)
        }
        let marker = UUID().uuidString
        body[key] = wireMessages(format,imageMarker:marker)
        let template = try JSONSerialization.data(withJSONObject:body,options:.withoutEscapingSlashes)
        let needle = Data(marker.utf8)
        var output = Data(capacity:template.count + images.reduce(0) { $0 + (($1.count + 2) / 3) * 4 })
        var cursor = template.startIndex
        for image in images {
            guard let match = template.range(of:needle,in:cursor..<template.endIndex) else { throw LLMError.decoding("Image count mismatch") }
            output.append(template[cursor..<match.lowerBound])
            cursor = match.upperBound
            for start in stride(from:image.startIndex,to:image.endIndex,by:49152) {
                try Task.checkCancellation()
                output.append(image[start..<min(start+49152,image.endIndex)].base64EncodedData())
            }
        }
        guard template.range(of:needle,in:cursor..<template.endIndex) == nil else { throw LLMError.decoding("Image marker collision") }
        output.append(template[cursor...])
        return output
    }

    func wireMessages(_ format: WireFormat, imageMarker:String? = nil) -> [[String: Any]] {
        let last = messages.lastIndex { $0.role == .user }
        let rows: [[String: Any]] = messages.enumerated().compactMap { i, message in
            if message.role == .system && (format == .claude || format == .responses) { return nil }
            var row: [String: Any] = ["role": message.role.rawValue, "content": message.content]
            guard i == last, !images.isEmpty else { return row }
            if format == .ollama {
                row["images"] = images.map { imageMarker ?? $0.base64EncodedString() }
                return row
            }
            var parts: [[String: Any]] = [["type": format == .responses ? "input_text" : "text", "text": message.content]]
            for image in images {
                let mime = image.chatImageType
                if format == .claude {
                    parts.append(["type":"image","source":["type":"base64","media_type":mime,"data":imageMarker ?? image.base64EncodedString()]])
                } else {
                    let url = "data:\(mime);base64," + (imageMarker ?? image.base64EncodedString())
                    if format == .responses { parts.append(["type":"input_image","image_url":url]) }
                    else { parts.append(["type":"image_url","image_url":["url":url]]) }
                }
            }
            row["content"] = parts
            return row
        }
        return exchanges.isEmpty ? rows : rows + toolMessages(format)
    }

    func wireTools(_ format: WireFormat) throws -> [[String: Any]] {
        try tools.map { spec in
            let schema = try spec.parameters()
            var fn: [String: Any] = ["name": spec.name, "description": spec.hint]
            fn[format == .claude ? "input_schema" : "parameters"] = schema
            switch format {
            case .claude: return fn
            case .responses:
                fn["type"] = "function"
                fn["strict"] = false
                return fn
            case .chat, .ollama: return ["type": "function", "function": fn]
            }
        }
    }

    private func toolMessages(_ format: WireFormat) -> [[String: Any]] {
        var rows = [[String: Any]]()
        rows.reserveCapacity(exchanges.count * 2)
        var first = 0
        while first < exchanges.count {
            var end = first + 1
            while end < exchanges.count && exchanges[end].sameResponse { end += 1 }
            let group = exchanges[first..<end]
            first = end
            func arguments(_ call: FunctionCall) -> Any {
                (try? JSONSerialization.jsonObject(with:Data(call.arguments.utf8))) ?? [:]
            }
            switch format {
            case .responses:
                for item in group {
                    rows.append(["type":"function_call","call_id":item.call.id,"name":item.call.name,"arguments":item.call.arguments])
                }
                for item in group {
                    rows.append(["type":"function_call_output","call_id":item.call.id,"output":item.output])
                }
            case .claude:
                let calls: [[String:Any]] = group.map {
                    ["type":"tool_use","id":$0.call.id,"name":$0.call.name,"input":arguments($0.call)]
                }
                let results: [[String:Any]] = group.map {
                    ["type":"tool_result","tool_use_id":$0.call.id,"content":$0.output,"is_error":$0.failed]
                }
                rows.append(["role":"assistant","content":calls])
                rows.append(["role":"user","content":results])
            case .chat, .ollama:
                let calls: [[String:Any]] = group.map {
                    let args: Any = format == .ollama ? arguments($0.call) : $0.call.arguments
                    let function: [String:Any] = ["name":$0.call.name,"arguments":args]
                    return ["id":$0.call.id,"type":"function","function":function]
                }
                rows.append(["role":"assistant","content":"","tool_calls":calls])
                for item in group {
                    var result: [String:Any] = ["role":"tool","content":item.output]
                    result[format == .ollama ? "tool_name" : "tool_call_id"] = format == .ollama ? item.call.name : item.call.id
                    rows.append(result)
                }
            }
        }
        return rows
    }
}

enum ReasoningEffort: String, CaseIterable, Sendable {
    case automatic, off, low, medium, high, xhigh, max
    var title: String {
        switch self {
        case .automatic: String(localized:"Model default")
        case .off: String(localized:"Off")
        case .low: String(localized:"Low")
        case .medium: String(localized:"Medium")
        case .high: String(localized:"High")
        case .xhigh: String(localized:"Extra high")
        case .max: String(localized:"Maximum")
        }
    }

    enum Wire { case deepseek, chatgpt }

    func apply(to body: inout [String:Any], kind:Wire) {
        switch kind {
        case .deepseek:
            body["thinking"] = ["type": self == .off ? "disabled" : "enabled"]
            if self != .off && self != .automatic { body["reasoning_effort"] = rawValue }
        case .chatgpt:
            if self != .automatic && self != .off { body["reasoning"] = ["effort":rawValue] }
        }
    }
}

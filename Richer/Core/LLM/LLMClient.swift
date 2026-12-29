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

    var content: String {
        guard let excerpt else { return text }
        return text + String(decoding: excerpt.bytes, as: UTF8.self)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.role == rhs.role && lhs.content == rhs.content
    }
}

struct LLMRequest: Sendable {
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

    func wireMessages(_ format: WireFormat) -> [[String: Any]] {
        let last = messages.lastIndex { $0.role == .user }
        let rows: [[String: Any]] = messages.enumerated().compactMap { i, message in
            if message.role == .system && (format == .claude || format == .responses) { return nil }
            var row: [String: Any] = ["role": message.role.rawValue, "content": message.content]
            guard i == last, !images.isEmpty else { return row }
            let encoded = images.map { $0.base64EncodedString() }
            if format == .ollama {
                row["images"] = encoded
                return row
            }
            var parts: [[String: Any]] = [["type": format == .responses ? "input_text" : "text", "text": message.content]]
            for data in encoded {
                let mime = data.hasPrefix("iVBORw0KGgo") ? "image/png" : "image/jpeg"
                let url = "data:\(mime);base64," + data
                switch format {
                case .responses: parts.append(["type": "input_image", "image_url": url])
                case .chat: parts.append(["type": "image_url", "image_url": ["url": url]])
                case .claude: parts.append(["type": "image", "source": ["type":"base64", "media_type":mime, "data": data]])
                case .ollama: break
                }
            }
            row["content"] = parts
            return row
        }
        return exchanges.isEmpty ? rows : rows + toolMessages(format)
    }

    func wireTools(_ format: WireFormat) throws -> [[String: Any]] {
        try tools.map { spec in
            let schema = try JSONSerialization.jsonObject(with: Data(spec.schema.utf8))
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
        for exchange in exchanges {
            let call = exchange.call
            let args = (try? JSONSerialization.jsonObject(with: Data(call.arguments.utf8))) ?? [:]
            switch format {
            case .responses:
                rows.append(["type":"function_call","call_id":call.id,"name":call.name,"arguments":call.arguments])
                rows.append(["type":"function_call_output","call_id":call.id,"output":exchange.output])
            case .claude:
                rows.append(["role":"assistant","content":[["type":"tool_use","id":call.id,"name":call.name,"input":args]]])
                rows.append(["role":"user","content":[["type":"tool_result","tool_use_id":call.id,"content":exchange.output,"is_error":exchange.failed]]])
            case .chat, .ollama:
                let arguments: Any = format == .ollama ? args : call.arguments
                let function: [String:Any] = ["name":call.name, "arguments":arguments]
                rows.append(["role":"assistant","content":"","tool_calls":[["id":call.id,"type":"function","function":function]]])
                var result: [String:Any] = ["role":"tool","content":exchange.output]
                result[format == .ollama ? "tool_name" : "tool_call_id"] = format == .ollama ? call.name : call.id
                rows.append(result)
            }
        }
        return rows
    }
}

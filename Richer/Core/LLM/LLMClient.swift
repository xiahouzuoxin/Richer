import Foundation

struct ChatMessage: Sendable, Equatable {
    enum Role: String, Sendable { case system, user, assistant }
    let role: Role
    let content: String
}

struct LLMRequest: Sendable {
    let model: String
    var messages: [ChatMessage]
    let temperature: Double
    var images: [Data] = []
    let maxTokens: Int?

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
}

protocol LLMClient: Sendable {
    func stream(_ request: LLMRequest) -> AsyncThrowingStream<TextDelta, Error>
}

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

extension LLMRequest {
    enum WireFormat { case responses, chat, claude, ollama }

    func wireMessages(_ format: WireFormat) -> [[String: Any]] {
        let last = messages.lastIndex { $0.role == .user }
        return messages.enumerated().compactMap { i, message in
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
    }
}

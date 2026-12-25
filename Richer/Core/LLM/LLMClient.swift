import Foundation

struct ChatMessage: Sendable, Equatable {
    enum Role: String, Sendable { case system, user, assistant }
    let role: Role
    let content: String
}

struct LLMRequest: Sendable {
    let model: String
    let messages: [ChatMessage]
    let temperature: Double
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
        case .missingAPIKey: NSLocalizedString("API key unavailable. In Settings → Providers, authorize Keychain access or select Use for this session only and enter your key.", comment: "")
        case .invalidEndpoint: "Provider endpoint URL is invalid."
        case .http(let status, let body): "HTTP \(status): \(body)"
        case .decoding(let msg): "Decoding error: \(msg)"
        case .noActiveProvider: "No active LLM provider is configured. Open Settings → Providers."
        }
    }
}

/// Accumulate off the main actor. Publish the first token immediately, then
/// coalesce bursts without a timer or an extra task per token.
func collectText(
    _ stream: AsyncThrowingStream<TextDelta, Error>,
    update: @MainActor (String) -> Void
) async throws -> String {
    var text = ""
    var next = ContinuousClock.now
    var pending = false
    for try await delta in stream {
        try Task.checkCancellation()
        text.append(delta.text)
        pending = true
        let now = ContinuousClock.now
        if now >= next {
            await update(text)
            next = now + .milliseconds(40)
            pending = false
        }
    }
    try Task.checkCancellation()
    if pending { await update(text) }
    try Task.checkCancellation()
    return text
}

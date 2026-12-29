import Foundation

struct ClaudeProvider: LLMClient {
    var supportsTools: Bool { true }
    let apiKey: String
    var baseURL: URL = URL(string: "https://api.anthropic.com/v1")!
    var apiVersion: String = "2023-06-01"
    private let streaming = StreamingClient()

    func stream(_ request: LLMRequest) -> AsyncThrowingStream<TextDelta, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let urlReq = try buildRequest(from: request)
                    let lines = streaming.bytes(for: urlReq, format: .sse)
                    var currentEvent: String = ""
                    var calls = FunctionBuffer()
                    var complete = false
                    for try await line in lines {
                        if Task.isCancelled { break }
                        switch line {
                        case .event(let name):
                            currentEvent = name
                        case .data(let payload):
                            if !request.tools.isEmpty { try calls.read(Data(payload.utf8), format: .claude) }
                            if currentEvent == "message_start",
                               let root = try? JSONSerialization.jsonObject(with:Data(payload.utf8)) as? [String:Any],
                               let message = root["message"] as? [String:Any], let model = message["model"] as? String {
                                continuation.yield(TextDelta(text:"",model:model))
                            } else if currentEvent == "content_block_delta" {
                                if let data = payload.data(using: .utf8),
                                   let evt = try? JSONDecoder().decode(ContentBlockDelta.self, from: data),
                                   let text = evt.delta.text, !text.isEmpty {
                                    continuation.yield(TextDelta(text: text))
                                }
                            } else if currentEvent == "message_stop" {
                                complete = true
                                break
                            }
                        case .raw:
                            continue
                        }
                        if complete { break }
                    }
                    for call in try calls.finish(complete: complete) { continuation.yield(call) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func buildRequest(from req: LLMRequest) throws -> URLRequest {
        let endpoint = baseURL.appendingPathComponent("messages")
        var urlReq = URLRequest(url: endpoint)
        urlReq.httpMethod = "POST"
        urlReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlReq.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        urlReq.setValue(apiVersion, forHTTPHeaderField: "anthropic-version")
        urlReq.setValue("text/event-stream", forHTTPHeaderField: "Accept")

        let systemMessages = req.messages.filter { $0.role == .system }.map(\.content).joined(separator: "\n\n")
        let userAssistantMessages = req.wireMessages(.claude)
        var body: [String: Any] = [
            "model": req.model,
            "messages": userAssistantMessages,
            "max_tokens": req.maxTokens ?? 2048,
            "stream": true
        ]
        // Newer Claude models (opus-4-7+) reject the `temperature` parameter outright.
        if !Self.modelRejectsTemperature(req.model) {
            body["temperature"] = req.temperature
        }
        if !systemMessages.isEmpty { body["system"] = systemMessages }

        if !req.tools.isEmpty { body["tools"] = try req.wireTools(.claude) }
        urlReq.httpBody = try JSONSerialization.data(withJSONObject: body, options: [])
        return urlReq
    }

    private static func modelRejectsTemperature(_ model: String) -> Bool {
        let lower = model.lowercased()
        return lower.contains("opus-4-7")
    }
}

private struct ContentBlockDelta: Decodable {
    let type: String
    let delta: Delta
    struct Delta: Decodable { let type: String?; let text: String? }
}

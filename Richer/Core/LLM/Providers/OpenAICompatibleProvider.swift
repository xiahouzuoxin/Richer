import Foundation

struct OpenAICompatibleProvider: LLMClient {
    var supportsTools: Bool { true }
    let baseURL: URL
    let apiKey: String
    let streaming = StreamingClient()

    func stream(_ request: LLMRequest) -> AsyncThrowingStream<TextDelta, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let urlReq = try buildRequest(from: request)
                    let lines = streaming.bytes(for: urlReq, format: .sse)
                    var calls = FunctionBuffer()
                    var complete = false
                    for try await line in lines {
                        if Task.isCancelled { break }
                        guard case .data(let payload) = line else { continue }
                        if payload == "[DONE]" { complete = true; break }
                        guard let data = payload.data(using: .utf8) else { continue }
                        if !request.tools.isEmpty { try calls.read(data, format: .chat) }
                        for part in Self.parts(data) { continuation.yield(part) }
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
        let endpoint = baseURL.appendingPathComponent("chat/completions")
        var urlReq = URLRequest(url: endpoint)
        urlReq.httpMethod = "POST"
        urlReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlReq.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        urlReq.setValue("text/event-stream", forHTTPHeaderField: "Accept")

        var body: [String: Any] = [
            "model": req.model,
            "messages": req.wireMessages(.chat),
            "temperature": req.temperature,
            "stream": true,
            "max_tokens": req.maxTokens as Any
        ].compactMapValues { $0 is NSNull ? nil : $0 }

        if !req.tools.isEmpty { body["tools"] = try req.wireTools(.chat) }
        urlReq.httpBody = try JSONSerialization.data(withJSONObject: body, options: [])
        return urlReq
    }

    static func parts(_ data: Data) -> [TextDelta] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = root["choices"] as? [[String: Any]],
              let delta = (choices.first?["delta"] ?? choices.first?["message"]) as? [String: Any] else { return [] }
        var parts: [TextDelta] = []
        if let text = delta["content"] as? String, !text.isEmpty { parts.append(.init(text: text)) }
        let content = delta["content"] as? [[String: Any]] ?? []
        let images = delta["images"] as? [[String: Any]] ?? []
        for item in content + images {
            if let text = item["text"] as? String { parts.append(.init(text: text)) }
            let link = (item["image_url"] as? [String: Any])?["url"] as? String ?? item["image_url"] as? String
            if let uri = link, let image = OutputPicture.inline(uri) {
                parts.append(.init(text: "", image: image))
            } else if let uri = link, uri.hasPrefix("https://") {
                parts.append(.init(text: "\n![](\(uri))\n"))
            } else if let raw = item["b64_json"] as? String, let image = OutputPicture.decode(raw) {
                parts.append(.init(text: "", image: image))
            }
        }
        if !parts.isEmpty { parts[0].model = root["model"] as? String }
        return parts
    }
}

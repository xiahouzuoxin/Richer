import Foundation

struct OpenAICompatibleProvider: LLMClient {
    var supportsTools: Bool { true }
    let baseURL: URL
    let apiKey: String
    var deepSeekEffort: ReasoningEffort? = nil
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
                        let event = try calls.read(data,format:.chat,tools:!request.tools.isEmpty)
                        if let report = request.reportUsage, let usage = event["usage"] as? [String:Any],
                           let input = usage["prompt_tokens"] as? Int, let output = usage["completion_tokens"] as? Int {
                            let details = usage["prompt_tokens_details"] as? [String:Any]
                            report(input,output,details?["cached_tokens"] as? Int ?? 0)
                        }
                        for part in Self.parts(event) { continuation.yield(part) }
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
            "temperature": req.temperature,
            "stream": true,
            "max_tokens": req.maxTokens as Any
        ].compactMapValues { $0 is NSNull ? nil : $0 }

        deepSeekEffort?.apply(to:&body,kind:.deepseek)
        if !req.tools.isEmpty { body["tools"] = try req.wireTools(.chat) }
        urlReq.httpBody = try req.encodedBody(body,format:.chat)
        return urlReq
    }

    static func parts(_ root:[String:Any]) -> [TextDelta] {
        guard let choices = root["choices"] as? [[String: Any]],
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

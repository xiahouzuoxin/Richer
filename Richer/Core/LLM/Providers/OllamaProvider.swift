import Foundation

struct OllamaProvider: LLMClient {
    var supportsTools: Bool { true }
    var baseURL: URL = URL(string: "http://127.0.0.1:11434")!
    private let streaming = StreamingClient()

    func stream(_ request: LLMRequest) -> AsyncThrowingStream<TextDelta, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let urlReq = try buildRequest(from: request)
                    let lines = streaming.bytes(for: urlReq, format: .ndjson)
                    var calls = FunctionBuffer()
                    var complete = false
                    for try await line in lines {
                        if Task.isCancelled { break }
                        guard case .raw(let json) = line else { continue }
                        guard let data = json.data(using: .utf8) else { continue }
                        let chunk = try calls.read(data,format:.ollama,tools:!request.tools.isEmpty)
                        if let message = chunk["message"] as? [String:Any],
                           let text = message["content"] as? String, !text.isEmpty {
                            continuation.yield(TextDelta(text:text,model:chunk["model"] as? String))
                        }
                        if let done = chunk["done"] as? NSNumber, CFGetTypeID(done) == CFBooleanGetTypeID(), done.boolValue {
                            complete = true
                            break
                        }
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
        let endpoint = baseURL.appendingPathComponent("api/chat")
        var urlReq = URLRequest(url: endpoint)
        urlReq.httpMethod = "POST"
        urlReq.setValue("application/json", forHTTPHeaderField: "Content-Type")

        var body: [String: Any] = [
            "model": req.model,
            "messages": req.wireMessages(.ollama),
            "stream": true,
            "options": ["temperature": req.temperature]
        ]
        if !req.tools.isEmpty { body["tools"] = try req.wireTools(.ollama) }
        urlReq.httpBody = try JSONSerialization.data(withJSONObject: body, options: .withoutEscapingSlashes)
        return urlReq
    }
}

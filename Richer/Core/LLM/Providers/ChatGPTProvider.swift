import Foundation

struct ChatGPTProvider: LLMClient {
    var supportsTools: Bool { true }
    let account: String

    func stream(_ request: LLMRequest) -> AsyncThrowingStream<TextDelta, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let token = try await ChatGPTAuth.shared.accessToken(account: account)
                    var http = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!)
                    http.httpMethod = "POST"
                    http.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
                    http.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    http.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    let instructions = request.messages.filter { $0.role == .system }.map(\.content).joined(separator: "\n\n")
                    let input = request.wireMessages(.responses)
                    var body: [String: Any] = ["model": request.model, "input": input, "store": false, "stream": true]
                    if !request.tools.isEmpty {
                        body["tools"] = try request.wireTools(.responses)
                        body["parallel_tool_calls"] = false
                    }
                    if !instructions.isEmpty { body["instructions"] = instructions }
                    http.httpBody = try JSONSerialization.data(withJSONObject: body, options: .withoutEscapingSlashes)
                    var completed = false
                    for try await line in StreamingClient().bytes(for: http, format: .sse) {
                        try Task.checkCancellation()
                        guard case .data(let data) = line, data != "[DONE]",
                              let bytes = data.data(using: .utf8),
                              let event = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
                              let type = event["type"] as? String else { continue }
                        if let response = event["response"] as? [String:Any], let model = response["model"] as? String {
                            continuation.yield(TextDelta(text:"",model:model))
                        }
                        switch type {
                        case "response.output_text.delta":
                            if let delta = event["delta"] as? String { continuation.yield(TextDelta(text: delta)) }
                        case "response.output_item.done":
                            if let item = event["item"] as? [String:Any], item["type"] as? String == "function_call",
                               let id = item["call_id"] as? String, let name = item["name"] as? String,
                               let arguments = item["arguments"] as? String {
                                continuation.yield(.init(text:"",call:.init(id:id,name:name,arguments:arguments)))
                            }
                            if let item = event["item"] as? [String: Any], item["type"] as? String == "image_generation_call",
                               let result = item["result"] as? String, let image = OutputPicture.decode(result) {
                                continuation.yield(TextDelta(text: "", image: image))
                            }
                        case "response.completed":
                            if let report = request.reportUsage,
                               let response = event["response"] as? [String:Any],
                               let usage = response["usage"] as? [String:Any],
                               let input = usage["input_tokens"] as? Int, let output = usage["output_tokens"] as? Int {
                                let details = usage["input_tokens_details"] as? [String:Any]
                                report(input,output,details?["cached_tokens"] as? Int ?? 0)
                            }
                            completed = true
                        case "response.failed", "response.incomplete", "error":
                            throw ChatGPTAuthError.message("ChatGPT could not complete this request. Check your plan usage and selected model.")
                        default: break
                        }
                        if completed { break }
                    }
                    try Task.checkCancellation()
                    guard completed else { throw ChatGPTAuthError.message("ChatGPT stream ended before completion. Please retry.") }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

import Foundation

private struct Mock: LLMClient {
    let response: String
    let expectedCount: Int

    func stream(_ request: LLMRequest) -> AsyncThrowingStream<TextDelta, Error> {
        precondition(request.messages.count == expectedCount)
        return AsyncThrowingStream { continuation in
            continuation.yield(TextDelta(text: response))
            continuation.finish()
        }
    }
}

@main struct AgentTests {
    @MainActor static func main() async throws {
        for unsafe in [
            #"{"tool":"open","value":"file:///etc/hosts"}"#,
            #"{"tool":"open","value":"https://safe.example@bad.example"}"#,
            #"{"tool":"open","value":"shortcuts://run-shortcut?name=test"}"#,
            #"{"tool":"shell","value":"anything"}"#,
            #"{"tool":"shortcut","value":"a\nb"}"#,
            #"{"tool":"copy","value":" "}"#
        ] { precondition(AgentAction(unsafe) == nil) }
        guard case .shortcut(let name, let url) = AgentAction(#"{"tool":"shortcut","value":"工作&input=text"}"#),
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { fatalError() }
        precondition(parts.queryItems == [URLQueryItem(name: "name", value: name)])
        precondition(AgentAction(#"{"tool":"open","value":"https://example.org"}"#) == .open(URL(string: "https://example.org")!))

        let agent = AgentSession()
        precondition(agent.prepareLocal("/open http://example.com", invalid: "invalid"))
        precondition(agent.error == "invalid" && agent.proposal == nil)
        precondition(agent.prepareLocal("/copy private text", invalid: "invalid"))
        precondition(agent.proposal == .copy("private text"))
        agent.resolve("OK")
        precondition(agent.turns.isEmpty && agent.notice == "OK")
        let id = UUID()
        for index in 0..<8 {
            agent.send("Query", client: Mock(response: "ok", expectedCount: 2 + 2 * min(5, index)), model: "test", provider: id)
            while agent.running { await Task.yield() }
        }
        precondition(agent.turns.count == 6)
        agent.send("Copy", client: Mock(response: #"{"tool":"copy","value":"草稿"}"#, expectedCount: 2),
                   model: "test", provider: UUID())
        while agent.running { await Task.yield() }
        precondition(agent.turns.isEmpty && agent.proposal == .copy("草稿"))
        agent.resolve("Cancelled")
        agent.resolve("Duplicate")
        precondition(agent.turns.count == 1 && agent.proposal == nil)
        agent.send("Stop", client: Mock(response: "late", expectedCount: 2), model: "test", provider: id)
        agent.stop()
        await Task.yield()
        precondition(agent.turns.isEmpty && !agent.running)
        let stream = AsyncThrowingStream<TextDelta, Error> { continuation in
            for _ in 0..<10000 { continuation.yield(TextDelta(text: "字")) }
            continuation.finish()
        }
        var updates = 0
        var last = ""
        let output = try await collectText(stream) { updates += 1; last = $0 }
        precondition(last == output && output == String(repeating: "字", count: 10000))
        precondition(updates < 10000)
        print("Passed. 10000 deltas, \(updates) UI callbacks.")
    }
}

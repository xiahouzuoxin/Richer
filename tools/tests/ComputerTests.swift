import AppKit
import SwiftData
@testable import Richer

@main struct ComputerTests {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        guard AXIsProcessTrusted() else { print("Accessibility unavailable to test host"); exit(77) }
        let url = URL(fileURLWithPath: CommandLine.arguments[1])
        let app = try await NSWorkspace.shared.openApplication(at: url, configuration: .init())

        guard app.bundleURL?.standardizedFileURL.path == url.standardizedFileURL.path,
              app.bundleIdentifier == "com.zuoxin.Richer.TestSurface" else { throw TaskIssue("Wrong fixture") }
        defer { app.terminate() }
        try await Task.sleep(for: .milliseconds(700))
        guard let target = ComputerTarget(app) else { throw TaskIssue("No target") }
        let computer = ComputerSession(target)
        let state = try await computer.snapshot()
        precondition(!state.contains("fixture-secret") && !state.contains("AXSecureTextField"))
        precondition(state.contains("before-123"))
        let suite = "Richer.ComputerFixture." + UUID().uuidString
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        let store = ProviderStore(defaults: preferences)
        let provider = ProviderConfig(id: UUID(), kind: .ollama, label: "Offline", baseURL: "http://127.0.0.1:1",
                                      defaultModel: "test", keychainKeyId: nil)
        store.add(provider)
        let container = try ModelContainer(for: HistoryEntry.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let session = TaskSession(clientFactory: { _, _ in FixturePlanner() })
        let vm = InputViewModel(providerStore: store, agentStore: AgentStore(defaults: preferences),
                                library: SkillLibrary(defaults: preferences), session: session)
        vm.inputText = "Set the demo field to after-456, then press Fixture switch once."
        session.computer = target
        session.override = provider
        session.prepare(vm, context: container.mainContext)
        var approvals = 0
        for _ in 0..<500 where session.running {
            if let grant = session.grant {
                guard grant.detail.contains("fixture-secret") == false, app.bundleIdentifier == target.bundle,
                      app.processIdentifier == target.id && target.valid else { throw TaskIssue("Unexpected fixture state") }
                if grant.destination == target.bundle {
                    guard grant.detail.contains("after-456") || grant.detail.contains("Fixture switch") else {
                        throw TaskIssue("Unexpected fixture mutation")
                    }
                } else if grant.destination != provider.destination { throw TaskIssue("Unexpected recipient") }
                approvals += 1
                session.allow(grant.id)
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        let end = try await computer.snapshot()
        guard !session.running, approvals == 5, session.output == "verified", end.contains("Verified both actions"),
              try container.mainContext.fetchCount(FetchDescriptor<HistoryEntry>()) == 0 else {
            throw TaskIssue(session.error ?? "Unexpected approval count or result: \(approvals)")
        }
        print("PASS: real macOS AX read, secure field exclusion, model loop, five approvals, replace, press and independent verification")
    }
}

private struct FixturePlanner: LLMClient {
    func stream(_ request: LLMRequest) -> AsyncThrowingStream<TextDelta, Error> {
        AsyncThrowingStream { continuation in
            let state = request.messages.last!.content
            let output: String
            if request.messages.first!.content.contains("Decide whether a tool") {
                let key = state.contains("before-123") ? "before-123" : "Fixture switch"
                guard let row = state.split(separator: "\n").first(where: { $0.contains(key) }),
                      let index = Int(row.prefix(while: { $0.isNumber })) else {
                    continuation.finish(throwing: TaskIssue("Missing control: " + key))
                    return
                }
                if state.contains("Verified both actions") { output = #"{"done":true}"# }
                else if key == "before-123" {
                    output = #"{"computer":{"kind":"replace","element":\#(index),"text":"after-456"}}"#
                } else { output = #"{"computer":{"kind":"press","element":\#(index)}}"# }
            } else { output = state.contains("Verified both actions") ? "verified" : "failed" }
            continuation.yield(.init(text: output))
            continuation.finish()
        }
    }
}

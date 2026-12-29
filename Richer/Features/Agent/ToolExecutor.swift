import Foundation

struct ToolFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// Per-turn execution policy shared by the built-in loop and the CLI bridge.
@MainActor final class ToolExecutor {
    typealias Object = MCPClient.Object
    private var calls = Set<String>()
    private var declined = Set<UUID>()
    private var attempts = 0
    var completedRuns = [String: String]()
    private(set) var pendingGrant: UUID?
    let pause: (Duration) async throws -> Void
    private let reviewer: LLMClient?
    var bridgeReview: (() -> ActionReview?)?
    init(reviewer: LLMClient? = nil, pause: @escaping (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.reviewer = reviewer
        self.pause = pause
    }

    func invoke(_ tool: MCPTool, client: MCPClient, arguments: Object, session: TaskSession,
                destination: String, runtime: TaskRuntime) async throws -> String {
        try runtime.verify()
        let server = client.server
        guard !declined.contains(server.id) else { throw ToolFailure("Plugin declined for this turn.") }
        let monitor = client.tools.first { $0.name == "get_run" }
        let submit = tool.name == "ask_data_copilot" && monitor != nil
        guard runtime.servers.contains(server) else { throw TaskIssue("Connection changed.") }
        let args = try MCPClient.json(arguments)
        attempts += 1
        guard args.utf8.count < 64000, attempts <= 24 else { throw TaskIssue("Tool budget reached.") }
        let prefix = server.id.uuidString + ":"
        let signature = prefix + tool.name + ":" + args
        // A click or a page update can change the same observation's result.
        guard tool.repeatableObservation || calls.insert(signature).inserted else {
            throw ToolFailure("Already attempted this exact action. Use its previous result or explain what is missing. Do not resubmit.")
        }
        if tool.name == "get_run", let id = arguments["run_id"] as? String,
           let cached = completedRuns[prefix + id] { return cached }
        let label = server.displayName + " · " + tool.name
        try client.selectScopeIfNeeded()
        try runtime.verify()
        let target = client.reviewTarget(arguments)
        var trusted = false
        if runtime.automaticApprovals && server.trustReadOnly != false, let target {
            let policy = reviewer.flatMap { model in
                session.lastProvider.map { ActionReview(client:model,model:$0.defaultModel) }
            } ?? bridgeReview?()
            if let policy {
                trusted = await policy.evaluate(session:session,server:server,tool:tool,
                    arguments:arguments,target:target,destination:destination)
                try runtime.verify()
            }
        }
        func approve(_ title: String, _ detail: String) async throws {
            let id = UUID()
            pendingGrant = id
            defer { pendingGrant = nil }
            do {
                try await session.authorize(title, detail:detail, destination:server.endpoint + " → " + destination,
                                            id:id, canSkip:true)
            } catch let error as ToolFailure {
                declined.insert(server.id)
                throw error
            }
            try runtime.verify()
        }
        if !trusted {
            var detail = args
            if let target, !target.isEmpty { detail = target + "\n" + args }
            if submit {
                detail += "\n" + String(localized:"Includes status checks for this run (get_run).")
            }
            try await approve(label, detail)
        }
        session.markToolUse()
        let record = session.toolRecords.count
        session.toolRecords.append(.init(name: label, status: "failed"))
        func finished(_ output: String) -> String {
            if session.toolRecords.indices.contains(record) { session.toolRecords[record].status = "completed" }
            return output
        }
        session.status = label
        session.steps.append(label)
        let reply = try await client.begin(tool.name, arguments: args)
        try runtime.verify()
        return try await waitForResult(reply, client:client, session:session, runtime:runtime, submit:submit,
            tool:tool, arguments:arguments, prefix:prefix, record:record, approve:approve, finished:finished)
    }
}

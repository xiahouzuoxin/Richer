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
    private var grant: ObservationGrant?
    func invalidateObservation() { grant = nil }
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
        var previous = grant
        grant = nil
        try runtime.verify()
        let server = client.server
        guard !declined.contains(server.id) else { throw ToolFailure("Plugin declined for this turn.") }
        let submit = client.monitorsRun(for:tool)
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
        if tool.isRunStatus, let id = arguments["run_id"] as? String,
           let cached = completedRuns[prefix + id] { return cached }
        let label = server.displayName + " · " + tool.name
        let target = try client.prepareAction(tool.name,arguments,materials:session.requestMaterials.items)
        try runtime.verify()
        let reviewScope = submit ? target.map { $0 + " · includes get_run status checks for this returned run ID" } : target
        var trusted = false
        var next: ObservationGrant?
        let intent = session.chat.pending?.question ?? session.lastInput
        let turn = session.chat.latestID
        var reused = false
        let skill = session.lastSkill?.id ?? session.skill.id
        if runtime.automaticApprovals && server.trustReadOnly != false, let target = reviewScope {
            let policy = reviewer.flatMap { model in
                session.lastProvider.map { ActionReview(client:model,model:$0.defaultModel) }
            } ?? bridgeReview?()
            if let policy {
                let scope = await client.observationScope(tool,arguments)
                try runtime.verify()
                let key = scope.map { ObservationGrant.Key(client:ObjectIdentifier(client),chat:session.chat.id,
                    turn:turn,scope:$0,request:intent,skill:skill,signature:signature,destination:destination) }
                if let key, previous?.consume(key) == true {
                    trusted = true
                    reused = true
                    next = previous
                } else {
                    let verdict = await policy.evaluate(session:session,server:server,tool:tool,
                        arguments:arguments,target:target,destination:destination,canPoll:key != nil)
                    try runtime.verify()
                    trusted = verdict != .ask
                    if verdict == .poll, let key { next = ObservationGrant(key) }
                }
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
        if let next, !reused, await client.observationScope(tool,arguments) != next.key.scope {
            throw ToolFailure("Observation target changed. Re-evaluate the current target.")
        }
        try runtime.verify()
        guard turn == session.chat.latestID, intent == (session.chat.pending?.question ?? session.lastInput),
              skill == (session.lastSkill?.id ?? session.skill.id), session.agentInput.pending.isEmpty else {
            throw ToolFailure(String(localized:"Input or permissions changed. Run again."))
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
        let result = try await waitForResult(reply, client:client, session:session, runtime:runtime, submit:submit,
            tool:tool, arguments:arguments, prefix:prefix, record:record, approve:approve, finished:finished)
        if let next {
            guard await client.observationScope(tool,arguments) == next.key.scope else {
                throw ToolFailure("Observation target changed. Result discarded.")
            }
            try runtime.verify()
            grant = next
        }
        return result
    }
}

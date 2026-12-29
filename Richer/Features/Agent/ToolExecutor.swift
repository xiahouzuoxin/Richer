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
        let policy = AnalyticsPolicy(reviewer:reviewer)
        let decision = policy.classify(client, tool:tool, arguments:arguments, session:session,
                                       runtime:runtime, submit:submit)
        let args = try MCPClient.json(decision.payload)
        attempts += 1
        guard args.utf8.count < 64000, attempts <= 24 else { throw TaskIssue("Tool budget reached.") }
        let prefix = server.id.uuidString + ":"
        let signature = prefix + tool.name + ":" + args
        // A click or a page update can change the same observation's result.
        let observe = (server.plugin == .browser && tool.name == "snapshot") ||
            (server.plugin == .cua && ["list_windows","get_window_state"].contains(tool.name)) ||
            (server.plugin == .commander && ["list_directory","read_file"].contains(tool.name))
        guard observe || calls.insert(signature).inserted else {
            throw ToolFailure("Already attempted this exact action. Use its previous result or explain what is missing. Do not resubmit.")
        }
        if tool.name == "get_run", let id = arguments["run_id"] as? String,
           let cached = completedRuns[prefix + id] { return cached }
        let label = server.displayName + " · " + tool.name
        var trusted = decision.trusted || (runtime.folders.isEmpty && server.trustReadOnly != false &&
            (server.trustReadOnly == true || !session.hasPrivateContext) &&
            tool.readOnly && (!submit || (server.trustReadOnly == true && monitor?.readOnly == true)))
        if runtime.automaticApprovals && !trusted && decision.review {
            trusted = await policy.reviewAnalysis(arguments, session:session)
            try runtime.verify()
        }
        func approve(_ title: String, _ detail: String) async throws {
            let id = UUID()
            pendingGrant = id
            defer { pendingGrant = nil }
            do {
                try await session.authorize(title, detail:detail, destination:server.endpoint + " → " + destination,
                                            id:id, canSkip:server.plugin?.isDesktop == true)
            } catch let error as ToolFailure {
                declined.insert(server.id)
                throw error
            }
            try runtime.verify()
        }
        let internet = server.plugin == .web || server.plugin == .browser
        if internet {
            // Bind provenance to the configured UUID. Names are editable and localized.
            let clean = runtime.folders.isEmpty && !session.hasPrivateContext &&
                session.chat.isPublicContext(for:server.id, current:session.toolRecords)
            if !clean || !runtime.automaticApprovals || server.trustReadOnly == false {
                trusted = false
            } else if server.plugin == .web {
                switch WebReview.classify(tool.name,arguments,session.lastInput) {
                case .allow: trusted = true
                case .ask: trusted = false
                case .review:
                    trusted = await policy.reviewWeb(args,session:session)
                    try runtime.verify()
                }
            }
        }
        if !runtime.automaticApprovals || server.plugin?.isDesktop == true ||
            server.plugin == .shortcut || (server.plugin == .browser && !tool.readOnly) { trusted = false }
        if !trusted {
            var detail = args
            if let scope = server.desktop?.scope { detail = scope + "\n" + args }
            if let target = client.browserTarget(arguments) { detail = target + "\n" + detail }
            if submit {
                detail += "\n" + String(localized:"Includes status checks for this run (get_run).")
                if decision.review { detail += "\n" + String(localized:"Could not verify an aggregate query.") }
            }
            try await approve(label, detail)
        }
        session.markToolUse()
        let record = session.toolRecords.count
        session.toolRecords.append(.init(name: label, publicSource: (server.plugin == .browser || (internet && trusted)) ? server.id : nil, status: "failed"))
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

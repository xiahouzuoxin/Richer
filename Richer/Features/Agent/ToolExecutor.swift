import Foundation

struct ToolFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// Per-turn execution policy shared by the built-in loop and the CLI bridge.
@MainActor final class ToolExecutor {
    typealias Object = MCPClient.Object
    private var calls = Set<String>()
    private var completedRuns = [String: String]()
    private(set) var pendingGrant: UUID?
    private let pause: (Duration) async throws -> Void
    init(pause: @escaping (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.pause = pause
    }

    func invoke(_ tool: MCPTool, client: MCPClient, arguments: Object, session: TaskSession,
                destination: String, runtime: TaskRuntime) async throws -> String {
        try runtime.verify()
        let server = client.server
        let args = try MCPClient.json(arguments)
        guard args.utf8.count < 64000, calls.count < 24 else { throw TaskIssue("Tool budget reached.") }
        let prefix = server.id.uuidString + ":"
        let signature = prefix + tool.name + ":" + args
        guard calls.insert(signature).inserted else {
            throw ToolFailure("Already attempted this exact action. Use its previous result or explain what is missing. Do not resubmit.")
        }
        if tool.name == "get_run", let id = arguments["run_id"] as? String,
           let cached = completedRuns[prefix + id] { return cached }
        let label = server.name + " · " + tool.name
        let monitor = client.tools.first { $0.name == "get_run" }
        let submit = tool.name == "ask_data_copilot" && monitor != nil
        let trusted = runtime.folders.isEmpty && server.trustReadOnly != false &&
            (server.trustReadOnly == true || session.materials.items.isEmpty) &&
            tool.readOnly && (!submit || monitor?.readOnly == true)
        func approve(_ title: String, _ detail: String) async throws {
            let id = UUID()
            pendingGrant = id
            defer { pendingGrant = nil }
            try await session.authorize(title, detail: detail, destination: server.endpoint + " → " + destination, id: id)
            try runtime.verify()
        }
        if !trusted {
            try await approve(label, submit ? args + "\n" + String(localized:"Includes status checks for this run (get_run).") : args)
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
        var state: Object
        let standard: Bool
        let id: String
        if let task = reply["task"] as? Object, let taskID = task["taskId"] as? String {
            state = task
            id = taskID
            standard = true
        } else {
            let value = try MCPClient.content(reply)
            guard submit || tool.name == "get_run",
                  let parsed = Self.runState(value),
                  let run = (submit ? parsed["run_id"] : arguments["run_id"]) as? String,
                  !run.isEmpty else { return finished(value) }
            state = parsed
            id = run
            standard = false
        }
        session.toolRecords[record].runID = id
        let pollArgs = try MCPClient.json(["run_id": id])
        var deadline = ContinuousClock.now.advanced(by: .seconds(300))
        var delay = 1
        var errors = 0
        var polls = 0
        defer { session.progressDetail = "" }
        while true {
            try runtime.verify()
            let status = (state["status"] as? String ?? "").lowercased()
            switch status {
            case "complete", "completed", "succeeded", "success", "done", "finished":
                if polls > 0, let last = session.steps.indices.last {
                    session.steps[last] += " · " + String(localized:"Status checks: \(polls)")
                }
                if standard {
                    let response = try await client.task(id, result:true)
                    try runtime.verify()
                    return finished(try MCPClient.content(response))
                }
                // Service activity can include shell transcripts. Only expose the result.
                state.removeValue(forKey: "progress")
                let result = try MCPClient.json(state)
                completedRuns[prefix + id] = result
                return finished(result)
            case "failed", "cancelled", "canceled", "error", "expired":
                throw ToolFailure("Remote run \(id) ended: \(status). " + String((state["error"] as? String ?? "").prefix(500)))
            case "queued", "working", "pending", "running", "in_progress", "submitted", "accepted", "":
                break
            default:
                throw TaskIssue("Remote run \(id) requires attention (\(status.prefix(60))).")
            }
            if ContinuousClock.now >= deadline || errors >= 3 {
                try await approve(String(localized:"Continue waiting for this task?"), id)
                deadline = .now.advanced(by: .seconds(300))
                errors = 0
            }
            session.status = status == "queued" ? String(localized:"Queued") : String(localized:"Waiting for") + " " + server.name
            let detail = Self.progress(state)
            session.progressDetail = detail.isEmpty ? String(localized:"Status checks: \(polls)") : detail
            let interval = (state["pollInterval"] as? Int) ?? (state["poll_interval_ms"] as? Int) ?? delay * 1000
            guard interval <= 300_000 else { throw TaskIssue("Remote polling interval too long. Task: \(id)") }
            try await pause(.milliseconds(max(1000, interval)))
            polls += 1
            try runtime.verify()
            do {
                if standard {
                    state = try await client.task(id, result: false)
                    guard state["taskId"] as? String == id else { throw TaskIssue("Unexpected task ID.") }
                } else {
                    let value = try await client.call("get_run", arguments: pollArgs)
                    guard let next = Self.runState(value), (next["run_id"] as? String ?? id) == id,
                          next["status"] is String else { throw TaskIssue("Invalid run status for \(id).") }
                    state = next
                }
                errors = 0
            } catch let failure as URLError where [.timedOut,.networkConnectionLost,.notConnectedToInternet].contains(failure.code) {
                errors += 1
            }
            delay = min(10, delay * 2)
        }
    }

    static func runState(_ text: String) -> Object? {
        guard let value = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? Object else { return nil }
        if value["status"] == nil && value["run_id"] == nil {
            if let nested = value["result"] as? Object { return nested }
            if let text = value["result"] as? String, let nested = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? Object { return nested }
        }
        return value
    }

    static func progress(_ state: Object) -> String {
        let p = state["progress"] ?? state["statusMessage"]
        let latest = (p as? [Any])?.last ?? p
        let row = latest as? Object
        return String(((latest as? String) ?? (row?["message"] as? String) ?? (row?["title"] as? String) ?? "").prefix(180))
    }
}

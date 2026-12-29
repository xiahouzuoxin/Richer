import Foundation

// Compatibility with run-id services. Standard MCP tasks take precedence.
// Only pair a submission with an explicitly advertised status operation.
extension MCPTool {
    var isRunStatus: Bool { name == "get_run" }
}

extension MCPClient {
    func monitorsRun(for tool:MCPTool) -> Bool {
        guard !tool.isRunStatus, let monitor = tools.first(where:{ $0.isRunStatus }) else { return false }
        // Older servers publish no output schema.
        if tool.name == "ask_data_copilot" { return true }
        return tool.returnsRun && monitor.readOnly && monitor.acceptsRunID
    }
}

extension ToolExecutor {
    // Keep remote status checks out of the model loop. One submission, one ID.
    func waitForResult(_ reply:Object, client:MCPClient, session:TaskSession, runtime:TaskRuntime,
                       submit:Bool, tool:MCPTool, arguments:Object, prefix:String, record:Int,
                       approve:(String,String) async throws -> Void, finished:(String) -> String) async throws -> String {
        let server = client.server
        var state: Object
        let standard: Bool
        let id: String
        if let task = reply["task"] as? Object, let taskID = task["taskId"] as? String {
            state = task
            id = taskID
            standard = true
        } else {
            let value = try MCPClient.content(reply)
            guard submit || tool.isRunStatus,
                  let parsed = Self.runState(value),
                  let run = (submit ? parsed["run_id"] : arguments["run_id"]) as? String,
                  !run.isEmpty else { return finished(value) }
            state = parsed
            id = run
            standard = false
        }
        session.toolRecords[record].runID = id
        let pollArgs = try MCPClient.json(["run_id": id])
        let started = ContinuousClock.now
        var deadline = started.advanced(by: .seconds(300))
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
            case "queued", "working", "pending", "running", "in_progress", "finalizing", "submitted", "accepted", "":
                break
            default:
                throw TaskIssue("Remote run \(id) requires attention (\(status.prefix(60))).")
            }
            if ContinuousClock.now >= deadline || errors >= 3 {
                try await approve(String(localized:"Continue waiting for this task?"), id)
                deadline = .now.advanced(by: .seconds(300))
                errors = 0
            }
            let phase: String
            switch status {
            case "queued": phase = String(localized:"Queued")
            case "finalizing": phase = String(localized:"Finalizing results…")
            default: phase = String(localized:"Waiting for") + " " + server.name
            }
            // Update only when the existing poll loop wakes, without a UI timer.
            let seconds = started.duration(to:.now).components.seconds
            session.status = phase + String(format:" · %lld:%02lld",seconds / 60,seconds % 60)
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

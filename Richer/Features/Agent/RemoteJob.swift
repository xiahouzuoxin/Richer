import Foundation

/// Per-call MCP result handling. MCP Tasks take precedence over legacy jobs.
/// The executor owns budgets, consent and cancellation, never service schemas.
enum RemoteJob {
    typealias Object = AgentObject
    case ordinary, submission, lookup(String)

    var includesFollowUp: Bool {
        if case .submission = self { return true }
        return false
    }
    var reviewNote: String? {
        includesFollowUp ? "includes \(RunIDAdapter.statusName) status checks for this returned run ID" : nil
    }
    var confirmationNote: String? {
        includesFollowUp ? RunIDAdapter.confirmation : nil
    }

    func cached(in client:MCPClient) -> String? {
        guard case .lookup(let id) = self else { return nil }
        return client.finishedJobs[id]
    }

    @MainActor func resolve(_ reply:Object, client:MCPClient, session:TaskSession, runtime:TaskRuntime,
                       record:Int, pause:(Duration) async throws -> Void,
                       approve:(String,String) async throws -> Void) async throws -> String {
        let server = client.server
        var state: Object
        let standard: Bool
        let id: String
        if let task = reply["task"] as? Object, let taskID = task["taskId"] as? String {
            state = task
            id = taskID
            standard = true
        } else {
            if case .ordinary = self { return try MCPClient.content(reply) }
            let parsed: Object
            if reply["isError"] as? Bool != true, let fields = reply["structuredContent"] as? Object {
                parsed = RunIDAdapter.unwrap(fields)
            } else {
                let value = try MCPClient.content(reply)
                guard let fields = RunIDAdapter.runState(value) else { return value }
                parsed = fields
            }
            switch self {
            case .submission:
                guard let run = RunIDAdapter.identifier(parsed) else { return try MCPClient.content(reply) }
                id = run
            case .lookup(let requested):
                try RunIDAdapter.validate(parsed,id:requested)
                id = requested
            case .ordinary: return try MCPClient.content(reply)
            }
            state = parsed
            standard = false
        }
        session.toolRecords[record].runID = id
        session.toolRecords[record].status = "pending"
        let pollArgs = standard ? nil : try RunIDAdapter.arguments(for:id)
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
                    return try MCPClient.content(response)
                }
                let result = try RunIDAdapter.result(state)
                // Store at most four bounded results on this connection only.
                if result.utf8.count <= 32000 {
                    if client.finishedJobs.count >= 4 { client.finishedJobs.removeAll(keepingCapacity:true) }
                    client.finishedJobs[id] = result
                }
                return result
            case "failed", "cancelled", "canceled", "error", "expired":
                session.toolRecords[record].status = "failed"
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
                } else if let pollArgs {
                    let value = try await client.call(RunIDAdapter.statusName, arguments:pollArgs)
                    guard let next = RunIDAdapter.runState(value) else { throw TaskIssue("Invalid run status for \(id).") }
                    try RunIDAdapter.validate(next,id:id)
                    state = next
                }
                errors = 0
            } catch let failure as URLError where [.timedOut,.networkConnectionLost,.notConnectedToInternet].contains(failure.code) {
                errors += 1
            }
            delay = min(10, delay * 2)
        }
    }

    static func progress(_ state: Object) -> String {
        let p = state["progress"] ?? state["statusMessage"]
        let latest = (p as? [Any])?.last ?? p
        let row = latest as? Object
        return String(((latest as? String) ?? (row?["message"] as? String) ?? (row?["title"] as? String) ?? "").prefix(180))
    }
}

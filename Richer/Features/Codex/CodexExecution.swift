import Foundation

extension ProviderConfig {
    static func codex(_ model: String = "") -> ProviderConfig {
        ProviderConfig(id: UUID(uuidString:"F22DB5C8-BED2-4037-A147-B73155B03A31")!,
                       kind: .codex, label: "Codex", baseURL: "codex://local", defaultModel: model, keychainKeyId: nil)
    }
}

struct CodexSkill: Identifiable, Equatable {
    let name: String
    let path: String
    var id: String { path }
}

struct CodexOptions: Equatable {
    var skill: CodexSkill?
    var writableFolder: UUID?
}

struct CodexCatalog {
    static func loadSkills(directory: URL) async throws -> [CodexSkill] {
        let server = try CodexServer()
        defer { server.close() }
        try await server.initialize()
        return try await readSkills(server, directory)
    }

    private static func readSkills(_ server: CodexServer, _ directory: URL) async throws -> [CodexSkill] {
        var result = [CodexSkill]()
        let skills = try await server.call("skills/list", ["cwds":[directory.path]])
        for entry in skills["data"] as? [CodexObject] ?? [] {
            for item in entry["skills"] as? [CodexObject] ?? [] {
                if let name = item["name"] as? String, let path = item["path"] as? String,
                   item["enabled"] as? Bool == true { result.append(.init(name:name, path:path)) }
            }
        }
        return result
    }

    var models = [String]()
    var skills = [CodexSkill]()
    var servers = [String]()
    var login = ""

    static func load(directory: URL) async throws -> Self {
        let server = try CodexServer()
        defer { server.close() }
        try await server.initialize()
        let account = try await server.call("account/read", ["refreshToken":false])
        var result = Self()
        result.login = (account["account"] as? CodexObject)?["type"] as? String ?? ""
        let models = try await server.call("model/list")
        result.models = (models["data"] as? [CodexObject] ?? []).compactMap {
            $0["hidden"] as? Bool == true ? nil : $0["model"] as? String
        }
        result.skills = try await readSkills(server, directory)
        let mcp = try await server.call("mcpServerStatus/list")
        result.servers = (mcp["data"] as? [CodexObject] ?? []).compactMap { $0["name"] as? String }
        return result
    }
}

extension Material {
    var directory: URL? {
        if folder != nil, case .file(let url) = source { return url }
        return nil
    }
}

struct CodexExecution {
    let directory: URL
    let options: CodexOptions
    let resume: String?
    let write: Bool

    @MainActor init(session: TaskSession, ephemeral: Bool) throws {
        let folders = session.requestMaterials.items.filter { $0.folder != nil }
        guard folders.count <= 1 else { throw TaskIssue(String(localized: "Choose one workspace for Codex.")) }
        directory = folders.first?.directory ?? CodexServer.workspace
        options = session.codexOptions
        write = folders.first.map { $0.id == session.codexOptions.writableFolder } ?? false
        resume = ephemeral ? nil : session.requestChat.checkpoint(.codex)
    }

    @MainActor func execute(_ work: TaskPlan, session: TaskSession, server: CodexServer) async throws -> (String, String?) {
        var thread = ""
        var turn = ""
        var finished = false
        defer {
            if !finished && !turn.isEmpty { server.interrupt(thread: thread, turn: turn) }
            else { server.close() }
        }
        func check() throws {
            try Task.checkCancellation()
            guard session.requestMaterials.revision == work.revision, session.codexOptions == options else {
                throw TaskIssue(String(localized: "Input or permissions changed. Run again."))
            }
        }
        try check()
        try await server.initialize()
        // Let the installed Codex choose its configured reviewer. Richer still
        // constrains the sandbox and handles requests returned to the user.
        var params: CodexObject = ["cwd":directory.path, "approvalPolicy":"on-request",
                                    "sandbox":write ? "workspace-write" : "read-only"]
        if !work.provider.defaultModel.isEmpty { params["model"] = work.provider.defaultModel }
        if let resume {
            params["threadId"] = resume
            params["excludeTurns"] = true
        } else { params["ephemeral"] = work.privateSession }
        if let root = session.requestMaterials.items.compactMap(\.folder).first, !root.matches(directory) {
            throw TaskIssue(String(localized:"Folder unavailable. Choose a local folder directly."))
        }
        let state = try await server.call(resume == nil ? "thread/start" : "thread/resume", params)
        guard let id = (state["thread"] as? CodexObject)?["id"] as? String, resume == nil || id == resume else {
            throw TaskIssue("Invalid Codex thread.")
        }
        guard let sandbox = state["sandbox"] as? CodexObject,
              sandbox["type"] as? String == (write ? "workspaceWrite" : "readOnly"),
              state["approvalPolicy"] as? String == "on-request",
              let reviewer = state["approvalsReviewer"] as? String,
              ["user", "auto_review", "guardian_subagent"].contains(reviewer) else {
            throw TaskIssue(String(localized:"Codex did not confirm the requested permissions."))
        }
        session.recordModel(state["model"] as? String, for: work)
        thread = id
        let request = work.requests[0]
        let text = request.messages.map { message in
            switch message.role {
            case .system: return "Task instructions:\n" + message.content
            case .assistant: return "Previous answer:\n" + message.content
            case .user: return message.content
            }
        }.joined(separator: "\n\n")
        var inputs: [CodexObject] = [["type":"text", "text":text, "text_elements":[]]]
        for image in request.images { inputs.append(["type":"image", "url":"data:\(image.chatImageType);base64," + image.base64EncodedString()]) }
        if let skill = options.skill { inputs.append(["type":"skill","name":skill.name,"path":skill.path]) }
        try check()
        let started: CodexObject
        if work.input == "/review" || work.input.hasPrefix("/review ") {
            let instructions = String(work.input.dropFirst(7)).trimmingCharacters(in:.whitespacesAndNewlines)
            let target: CodexObject = instructions.isEmpty ? ["type":"uncommittedChanges"] : ["type":"custom","instructions":instructions]
            started = try await server.call("review/start", ["threadId":id,"target":target,"delivery":"inline"])
        } else {
            started = try await server.call("turn/start", ["threadId":id, "input":inputs])
        }
        guard let turnID = (started["turn"] as? CodexObject)?["id"] as? String else { throw TaskIssue("Invalid Codex turn.") }
        turn = turnID
        session.agentInput.connect(work.id) { item in
            let extra: CodexObject = ["type":"text", "text":item.text, "text_elements":[]]
            let args: CodexObject = ["threadId":id, "expectedTurnId":turnID, "input":[extra]]
            try await server.interactiveSend(["id":item.id, "method":"turn/steer", "params":args])
        }
        var answer = "", partial = "", active = ""
        var diffs = [String:String]()
        var last = ContinuousClock.now
        func step(_ text: String) {
            guard !text.isEmpty else { return }
            session.steps.append(String(text.prefix(180)))
            if session.steps.count > 24 { session.steps.removeFirst() }
        }
        while true {
            try check()
            let event = try await server.event()
            try check()
            if event["method"] == nil, let key = event["id"] as? Int, key < -1 {
                let result = event["result"] as? CodexObject
                session.acknowledge(key,accepted:event["error"] == nil && result?["turnId"] as? String == turnID)
                continue
            }
            guard let method = event["method"] as? String, let data = event["params"] as? CodexObject else { continue }
            let same = data["threadId"] as? String == id && (data["turnId"] as? String ?? turnID) == turnID
            if let key = event["id"] {
                guard same else { try await server.reject(key); continue }
                var result: CodexObject
                switch method {
                case "item/commandExecution/requestApproval", "item/fileChange/requestApproval":
                    let command = data["command"] as? String
                    let patch = diffs[data["itemId"] as? String ?? ""]
                    let detail = [data["reason"] as? String, data["cwd"] as? String, data["grantRoot"] as? String, command, patch].compactMap { $0 }.joined(separator:"\n")
                    guard command != nil || patch != nil, detail.utf8.count < 100_000 else {
                        try await server.interactiveSend(["id":key,"result":["decision":"decline"]]); continue
                    }
                    try await session.authorize(command == nil ? String(localized: "File changes") : String(localized: "Run command"),
                                                detail: detail, destination: "Codex · " + directory.lastPathComponent)
                    try check()
                    result = ["decision":"accept"]
                case "item/permissions/requestApproval":
                    result = ["permissions":CodexObject(),"scope":"turn"]
                    step(String(localized:"Additional permissions declined"))
                case "mcpServer/elicitation/request":
                    let fields = (data["requestedSchema"] as? CodexObject)?["properties"] as? CodexObject
                    let confirm = data["mode"] as? String == "form" && fields?.isEmpty == true
                    if confirm {
                        try await session.authorize(data["serverName"] as? String ?? "MCP", detail:data["message"] as? String ?? "", destination:"Codex")
                        try check()
                    }
                    result = ["action":confirm ? "accept" : "decline", "content":confirm ? CodexObject() as Any : NSNull(), "_meta":NSNull()]
                default: try await server.reject(key); continue
                }
                try await server.interactiveSend(["id":key,"result":result])
                continue
            }
            guard same else { continue }
            let item = data["item"] as? CodexObject ?? [:]
            let itemID = item["id"] as? String ?? ""
            switch method {
            case "model/rerouted":
                session.recordModel(data["toModel"] as? String, for: work)
            case "item/started":
                switch item["type"] as? String {
                case "commandExecution": step(item["command"] as? String ?? "Terminal")
                case "fileChange":
                    let changes = item["changes"] as? [CodexObject] ?? []
                    let diff = changes.compactMap { change -> String? in
                        guard let path = change["path"] as? String, let body = change["diff"] as? String else { return nil }
                        let kind = change["kind"] as? CodexObject
                        return [kind?["type"] as? String, path, kind?["move_path"] as? String, body]
                            .compactMap { $0 }.joined(separator:"\n")
                    }
                    if !diff.isEmpty && diff.count == changes.count { diffs[itemID] = diff.joined(separator:"\n") }
                    step(String(localized:"File changes"))
                case "mcpToolCall": step([item["server"],item["tool"]].compactMap { $0 as? String }.joined(separator:" · "))
                case "webSearch": step(String(localized:"Web search"))
                default: break
                }
            case "item/agentMessage/delta":
                if let token = data["delta"] as? String, let key = data["itemId"] as? String {
                    if key != active { active = key; partial = "" }
                    partial += token
                    if last.duration(to:.now) >= .milliseconds(65) {
                        session.output = partial
                        last = .now
                    }
                }
            case "item/completed":
                diffs[itemID] = nil
                if item["type"] as? String == "exitedReviewMode", let review = item["review"] as? String {
                    answer = review
                    session.output = review
                }
                if item["type"] as? String == "agentMessage", let text = item["text"] as? String {
                    if item["phase"] as? String == "commentary" { step(text); session.output = "" }
                    else { answer = text; session.output = text }
                }
            case "turn/completed":
                guard let done = data["turn"] as? CodexObject, done["id"] as? String == turnID else { continue }
                finished = true
                if done["status"] as? String != "completed" {
                    throw TaskIssue((done["error"] as? CodexObject)?["message"] as? String ?? "Codex task interrupted.")
                }
                guard !answer.isEmpty else { throw TaskIssue(String(localized:"Empty response. Try a different model.")) }
                return (answer, work.privateSession ? nil : id)
            default: break
            }
        }
    }
}

import Foundation

/// One native CLI turn. Reopen the CLI's own session instead of retaining an idle process.
struct CLIExecution {
    typealias Object = [String:Any]
    let engine: AgentEngine
    let directory: URL
    let resume: String?
    let folder: Material?

    @MainActor init(engine:AgentEngine, session:TaskSession, ephemeral:Bool) throws {
        self.engine = engine
        let folders = session.requestMaterials.items.filter { $0.directory != nil }
        guard folders.count <= 1 else { throw TaskIssue(String(localized:"Choose one workspace.")) }
        folder = folders.first
        directory = folder?.directory ?? URL.applicationSupportDirectory
            .appendingPathComponent("com.zuoxin.Richer/" + engine.rawValue,isDirectory:true)
        resume = ephemeral ? nil : session.requestChat.checkpoint(engine)
    }

    private func launch(model:String, ephemeral:Bool, executable:URL?, bridge:String? = nil) async throws -> AgentPipe {
        guard let binary = executable ?? engine.local?.find(in:LocalAgent.searchPaths(),apps:[]) else {
            throw TaskIssue(engine.title + " · " + String(localized:"CLI unavailable"))
        }
        if let folder {
            guard folder.folder?.matches(directory) == true else { throw TaskIssue(String(localized:"Choose one workspace.")) }
        } else { try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true) }
        var args = ["acp"]
        if engine == .claudeCode {
            args = ["-p","--verbose","--input-format","stream-json","--output-format","stream-json",
                    "--include-partial-messages","--replay-user-messages","--permission-mode","default","--permission-prompt-tool","stdio"]
            if let bridge {
                let spec:Object = ["type":"stdio","command":"/usr/bin/nc","args":["-U",bridge]]
                args += ["--mcp-config",try MCPClient.json(["mcpServers":["richer_task":spec]])]
            }
            if ephemeral { args.append("--no-session-persistence") }
            if let resume {
                guard UUID(uuidString:resume) != nil else { throw TaskIssue("Invalid Claude Code session.") }
                args += ["--resume",resume]
            }
            if !model.isEmpty { args.append("--model=" + model) }
        }
        try Task.checkCancellation()
        return try AgentPipe(binary:binary,arguments:args,directory:directory,name:engine.title)
    }

    @MainActor func execute(_ plan:TaskPlan, session:TaskSession, executable:URL?, bridge:String? = nil) async throws -> (String,String?) {
        let request = plan.requests[0]
        let model = plan.provider.defaultModel
        let pipe = try await launch(model:model,ephemeral:plan.privateSession,executable:executable,bridge:bridge)
        defer { pipe.close() }
        let stream = Stream(plan:plan, session:session, destination:engine.title + " · " + directory.lastPathComponent)
        try stream.check()
        let prompt = request.messages.map { message in
            switch message.role {
            case .system: return "Task instructions:\n" + message.content
            case .assistant: return "Previous answer:\n" + message.content
            case .user: return message.content
            }
        }.joined(separator:"\n\n")
        let id: String?
        if engine == .claudeCode {
            id = try await claude(pipe,stream,prompt,request.images)
        } else {
            id = try await openCode(pipe,stream,prompt,request.images,model,bridge)
        }
        try stream.check()
        guard !stream.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {
            throw TaskIssue(String(localized:"Empty response. Try a different model."))
        }
        return (stream.text,plan.privateSession ? nil : id)
    }

    @MainActor private final class Stream {
        let plan: TaskPlan
        let session: TaskSession
        let destination: String
        var text = ""
        var last = ContinuousClock.now
        init(plan:TaskPlan,session:TaskSession,destination:String) {
            self.plan = plan
            self.session = session
            self.destination = destination
        }
        func check() throws {
            try Task.checkCancellation()
            guard session.requestMaterials.revision == plan.revision else {
                throw TaskIssue(String(localized:"Input or permissions changed. Run again."))
            }
        }
        func append(_ chunk:String) throws {
            guard !chunk.isEmpty else { return }
            let first = text.isEmpty
            text += chunk
            guard text.utf8.count <= 4_000_000 else { throw TaskIssue("Agent output too large.") }
            if first || last.duration(to:.now) >= .milliseconds(45) {
                session.output = text
                last = .now
            }
        }
        func step(_ name:String?) {
            guard let name, !name.isEmpty else { return }
            session.steps.append(String(name.prefix(160)))
            if session.steps.count > 24 { session.steps.removeFirst() }
        }
        func approve(_ name:String, _ input:Any) async throws {
            let data = try JSONSerialization.data(withJSONObject:input,options:[.prettyPrinted,.sortedKeys])
            guard data.count < 100_000 else { throw TaskIssue("Permission request too large.") }
            try await session.authorize(name,detail:String(decoding:data,as:UTF8.self),destination:destination)
            try check()
        }
    }

    @MainActor private func claude(_ pipe:AgentPipe,_ stream:Stream,_ prompt:String,_ images:[Data]) async throws -> String? {
        try await pipe.send(["type":"control_request","request_id":"init","request":["subtype":"initialize"]])
        var id = resume
        var sent = false
        var previous = ""
        var awaitingReplay = false
        while true {
            let event: Object
            do {
                event = try await pipe.receive(until:.now.advanced(by:.seconds(awaitingReplay ? 5 : 300)))
            } catch {
                // Some CLI versions do not replay every user message. Preserve
                // the completed response and leave unconfirmed input recoverable.
                if awaitingReplay && !Task.isCancelled { return id }
                throw error
            }
            try stream.check()
            if ["user","stream_event","control_request","assistant"].contains(event["type"] as? String ?? "") {
                awaitingReplay = false
            }
            switch event["type"] as? String {
            case "control_response":
                guard !sent, let reply = event["response"] as? Object, reply["request_id"] as? String == "init" else { continue }
                guard reply["subtype"] as? String == "success" else { throw TaskIssue("Claude Code initialization failed.") }
                var blocks: [Object] = [["type":"text","text":prompt]]
                for image in images {
                    blocks.append(["type":"image","source":["type":"base64","media_type":image.chatImageType,"data":image.base64EncodedString()]])
                }
                let message:Object = ["role":"user","content":blocks]
                try await pipe.send(["type":"user","message":message,"parent_tool_use_id":NSNull(),"session_id":id ?? ""])
                sent = true
                stream.session.agentInput.connect(stream.plan.id) { item in
                    let message:Object = ["role":"user","content":[["type":"text","text":item.text]]]
                    try await pipe.interactiveSend(["type":"user","uuid":item.uuid,"message":message,
                                                    "parent_tool_use_id":NSNull(),"session_id":id ?? ""])
                }
            case "user":
                if let uuid = event["uuid"] as? String,
                   let item = stream.session.agentInput.pending.first(where: { $0.uuid == uuid }) {
                    stream.session.acknowledge(item.id,accepted:true)
                }
            case "system":
                if event["subtype"] as? String == "init" {
                    stream.session.recordModel(event["model"] as? String, for:stream.plan)
                }
                if let current = event["session_id"] as? String, UUID(uuidString:current) != nil {
                    guard resume == nil || resume == current else { throw TaskIssue("Unexpected Claude Code session.") }
                    id = current
                }
            case "control_request":
                guard let key = event["request_id"] as? String, let call = event["request"] as? Object,
                      call["subtype"] as? String == "can_use_tool", let name = call["tool_name"] as? String,
                      let input = call["input"] as? Object else { throw TaskIssue("Unsupported Claude Code request.") }
                try await stream.approve(name,input)
                let answer:Object = ["behavior":"allow","updatedInput":input]
                let reply:Object = ["subtype":"success","request_id":key,"response":answer]
                try await pipe.interactiveSend(["type":"control_response","response":reply])
            case "stream_event":
                guard let data = event["event"] as? Object else { continue }
                if let delta = data["delta"] as? Object, delta["type"] as? String == "text_delta" {
                    try stream.append(delta["text"] as? String ?? "")
                }
            case "assistant":
                let message = event["message"] as? Object
                if !(event["parent_tool_use_id"] is String) {
                    stream.session.recordModel(message?["model"] as? String, for:stream.plan)
                }
                for block in message?["content"] as? [Object] ?? [] where block["type"] as? String == "tool_use" {
                    stream.step(block["name"] as? String)
                }
            case "result":
                guard sent, event["subtype"] as? String == "success", event["is_error"] as? Bool != true else {
                    let error = event["result"] as? String ?? (event["errors"] as? [String])?.first ?? "Check Claude Code login."
                    throw TaskIssue(String(error.prefix(600)))
                }
                if let current = event["session_id"] as? String, UUID(uuidString:current) != nil {
                    guard resume == nil || resume == current else { throw TaskIssue("Unexpected Claude Code session.") }
                    id = current
                }
                if let final = event["result"] as? String, !final.isEmpty { stream.text = previous + final }
                if !stream.session.agentInput.pending.isEmpty {
                    // A result can precede the replay of the next user message.
                    // Wait for the CLI to consume it instead of dropping stdin.
                    previous = stream.text + "\n\n"
                    stream.text = previous
                    awaitingReplay = true
                    continue
                }
                return id
            default: continue
            }
        }
    }

    @MainActor private func openCode(_ pipe:AgentPipe,_ stream:Stream,_ prompt:String,_ images:[Data],_ model:String,_ bridge:String?) async throws -> String {
        var id = resume
        func call(_ n:Int, _ method:String, _ params:Object) async throws -> Object {
            try await pipe.send(["jsonrpc":"2.0","id":n,"method":method,"params":params])
            var original: Object?
            if method == "session/prompt", let current = id {
                stream.session.agentInput.connect(stream.plan.id) { item in
                    let body:Object = ["sessionId":current, "prompt":[["type":"text","text":item.text]]]
                    try await pipe.interactiveSend(["jsonrpc":"2.0","id":item.id,"method":"session/prompt","params":body])
                }
            }
            while true {
                let event = try await pipe.receive()
                try stream.check()
                if let incoming = event["method"] as? String {
                    let body = event["params"] as? Object ?? [:]
                    let same = method == "session/prompt" && id != nil && body["sessionId"] as? String == id
                    if let key = event["id"] {
                        guard same, incoming == "session/request_permission",
                              let tool = body["toolCall"] as? Object,
                              let option = (body["options"] as? [Object])?.first(where:{ $0["kind"] as? String == "allow_once" })?["optionId"] as? String
                        else { throw TaskIssue("Unsupported OpenCode permission request.") }
                        try await stream.approve(tool["title"] as? String ?? "OpenCode",tool)
                        let outcome = ["outcome":"selected","optionId":option]
                        try await pipe.interactiveSend(["jsonrpc":"2.0","id":key,"result":["outcome":outcome]])
                    } else if same, incoming == "session/update", let update = body["update"] as? Object {
                        switch update["sessionUpdate"] as? String {
                        case "agent_message_chunk":
                            if let part = update["content"] as? Object, part["type"] as? String == "text" {
                                try stream.append(part["text"] as? String ?? "")
                            }
                        case "tool_call": stream.step(update["title"] as? String)
                        default: break
                        }
                    }
                    continue
                }
                if let key = event["id"] as? Int, key < -1, method == "session/prompt" {
                    let result = event["result"] as? Object
                    stream.session.acknowledge(key,accepted:event["error"] == nil && result?["stopReason"] as? String == "end_turn")
                    if let original, stream.session.agentInput.pending.isEmpty { return original }
                    continue
                }
                guard event["id"] as? Int == n else { continue }
                if let error = event["error"] as? Object {
                    throw TaskIssue(String((error["message"] as? String ?? "OpenCode error").prefix(600)))
                }
                guard let result = event["result"] as? Object else { throw TaskIssue("Invalid OpenCode response.") }
                if method == "session/prompt", !stream.session.agentInput.pending.isEmpty {
                    original = result
                    continue
                }
                return result
            }
        }

        let hello = try await call(1,"initialize",["protocolVersion":1,"clientCapabilities":Object()])
        guard hello["protocolVersion"] as? Int == 1 else { throw TaskIssue("Unsupported OpenCode ACP version.") }
        var servers = [Object]()
        if let bridge { servers.append(["name":"richer_task","command":"/usr/bin/nc","args":["-U",bridge],"env":[Object]()]) }
        var params:Object = ["cwd":directory.path,"mcpServers":servers]
        if let resume { params["sessionId"] = resume }
        let metadata = try await call(2,resume == nil ? "session/new" : "session/load",params)
        if let reported = metadata["sessionId"] as? String, let resume, reported != resume {
            throw TaskIssue("Unexpected OpenCode session.")
        }
        if id == nil { id = metadata["sessionId"] as? String }
        guard let current = id, !current.isEmpty else { throw TaskIssue("Missing OpenCode session.") }
        if !model.isEmpty {
            _ = try await call(3,"session/set_model",["sessionId":current,"modelId":model])
        } else {
            let models = metadata["models"] as? Object
            let options = metadata["configOptions"] as? [Object]
            let selected = options?.first { $0["category"] as? String == "model" }
            stream.session.recordModel(models?["currentModelId"] as? String ?? selected?["currentValue"] as? String, for:stream.plan)
        }
        var blocks:[Object] = [["type":"text","text":prompt]]
        for image in images { blocks.append(["type":"image","mimeType":image.chatImageType,"data":image.base64EncodedString()]) }
        let result = try await call(4,"session/prompt",["sessionId":current,"prompt":blocks])
        guard result["stopReason"] as? String == "end_turn" else { throw TaskIssue("OpenCode: " + (result["stopReason"] as? String ?? "incomplete")) }
        return current
    }
}

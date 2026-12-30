import Foundation

struct ToolFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) {
        // Bound diagnostics before they enter any provider or CLI transcript.
        errorDescription = AgentContext.excerpt(message, bytes: 512)
    }
}

/// Per-turn execution policy shared by the built-in loop and the CLI bridge.
@MainActor final class ToolExecutor {
    typealias Object = MCPClient.Object
    private var calls = Set<String>()
    private(set) var declined = Set<UUID>()
    private var attempts = 0
    private var grant: ObservationGrant?
    private var cache = TaskApprovalCache()
    // This describes the last successful local observation. It grants no authority.
    private struct Readback {
        let key: ObservationGrant.Key
        let tool: MCPTool
        let arguments: Object
        let target: String
        var summary: String {
            let args = (try? JSONSerialization.data(withJSONObject:arguments,options:[.sortedKeys,.withoutEscapingSlashes]))
                .map { String(decoding:$0,as:UTF8.self) } ?? ""
            return target + " · " + tool.name + " " + args
        }
        var proposal: Object {
            ["tool":tool.name,"args":arguments,"target":target,"description":tool.hint]
        }
    }
    private var observation: Readback?
    func invalidateObservation() { grant = nil; observation = nil; cache = TaskApprovalCache() }
    private(set) var pendingGrant: UUID?
    let pause: (Duration) async throws -> Void
    private let reviewer: LLMClient?
    var bridgeReview: (() -> ActionReview?)?
    init(reviewer: LLMClient? = nil, pause: @escaping (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.reviewer = reviewer
        self.pause = pause
    }

    func invoke(_ tool: MCPTool, client: MCPClient, arguments: Object, session: TaskSession,
                destination: String, runtime: TaskRuntime, receiveImage: ((Data) -> Void)? = nil) async throws -> String {
        var cached = cache
        var previous = grant
        let prior = observation
        invalidateObservation()
        try runtime.verify()
        let server = client.server
        guard !declined.contains(server.id) else { throw ToolFailure("Plugin declined for this turn.") }
        let completion = client.completion(for:tool,arguments:arguments)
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
        if let cached = completion.cached(in:client) { return cached }
        let label = server.displayName + " · " + tool.name
        defer { client.discardPreparedAction() }
        let target = try client.prepareAction(tool.name,arguments,materials:session.requestMaterials.items)
        try runtime.verify()
        if client.preparedNative?.returnsImage == true && (!runtime.supportsImages || receiveImage == nil) {
            throw ToolFailure("Image input unavailable. Use text output if appropriate.")
        }
        let reviewScope = target.map { label in completion.reviewNote.map { label + " · " + $0 } ?? label }
        var trusted = false
        var next: ObservationGrant?
        var observed: Readback?
        var verifyAfterSuccess: Readback?
        var taskRead: Readback?
        var remember = false
        let intent = session.chat.pending?.question ?? session.lastInput
        let turn = session.chat.latestID
        var reused = false
        let skill = session.lastSkill?.id ?? session.skill.id
        let resolvedTool = client.reviewTool(tool,arguments)
        if !resolvedTool.requiresConfirmation && runtime.automaticApprovals && server.trustReadOnly != false, let target = reviewScope {
            let policy = reviewer.flatMap { model in
                session.lastProvider.map { ActionReview(client:model,model:$0.defaultModel) }
            } ?? bridgeReview?()
            if let policy {
                let scope = await client.observationScope(tool,arguments)
                try runtime.verify()
                func boundKey(_ scope:String, _ signature:String) -> ObservationGrant.Key {
                    .init(client:ObjectIdentifier(client),chat:session.chat.id,turn:turn,scope:scope,
                          request:intent,skill:skill,signature:signature,destination:destination,
                          reviewer:policy.model,privateContext:session.hasPrivateContext)
                }
                let key = scope.map { boundKey($0,signature) }
                if let key {
                    observed = Readback(key:key,tool:tool,arguments:arguments,target:target)
                }
                taskRead = observed
                if key == nil, !completion.includesFollowUp, let (read,args) = client.relatedRead(tool,arguments),
                   let identity = await client.observationScope(read,args), let label = client.reviewTarget(args) {
                    let exact = prefix + read.name + ":" + (try MCPClient.json(args))
                    taskRead = Readback(key:boundKey(identity,exact),tool:read,arguments:args,target:label)
                }
                try runtime.verify()
                if cached.take(key) {
                    trusted = true
                    reused = true
                    remember = true
                } else if let key, previous?.consume(key) == true {
                    trusted = true
                    reused = true
                    next = previous
                } else {
                    // Only a locally attested, unchanged target can be proposed for a second action.
                    // Server-provided readOnlyHint never authorizes reuse.
                    var candidate: Readback?
                    if taskRead == nil, !tool.repeatableObservation, !completion.includesFollowUp, !target.isEmpty, let prior,
                       prior.key == boundKey(prior.key.scope,prior.key.signature),
                       await client.observationScope(prior.tool,prior.arguments) == prior.key.scope {
                        try runtime.verify()
                        candidate = prior
                    }
                    let verdict = await policy.evaluate(session:session,server:server,tool:resolvedTool,
                        arguments:arguments,target:target,destination:destination,canPoll:key != nil,verification:candidate?.proposal,
                        taskRead:key == nil ? taskRead?.proposal : ["sameCall":true])
                    try runtime.verify()
                    trusted = verdict != .ask
                    remember = verdict == .task
                    if verdict == .verify { verifyAfterSuccess = candidate }
                    if verdict == .poll, let key { next = ObservationGrant(key) }
                }
            }
        }
        func approve(_ title: String, _ detail: String) async throws {
            let id = UUID()
            pendingGrant = id
            defer { pendingGrant = nil }
            do {
                let scope = title == label ? taskRead?.summary : nil
                remember = try await session.authorize(title, detail:detail, destination:server.approvalSource + " → " + destination,
                                            id:id, canSkip:true, taskRead:scope)
            } catch let error as ToolFailure {
                declined.insert(server.id)
                throw error
            }
            try runtime.verify()
        }
        if !trusted {
            var detail = args
            if let target, !target.isEmpty { detail = target + "\n" + args }
            if let note = completion.confirmationNote { detail += "\n" + note }
            try await approve(label, detail)
        }
        if remember, let read = taskRead, await client.observationScope(read.tool,read.arguments) != read.key.scope {
            throw ToolFailure("Observation target changed. Re-evaluate the current target.")
        }
        if let next, !reused, await client.observationScope(tool,arguments) != next.key.scope {
            throw ToolFailure("Observation target changed. Re-evaluate the current target.")
        }
        if let read = verifyAfterSuccess, await client.observationScope(read.tool,read.arguments) != read.key.scope {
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
        session.status = label
        session.steps.append(label)
        let (reply, image) = try await client.executeApproved(tool.name, arguments: args)
        try runtime.verify()
        let result = try await completion.resolve(reply,client:client,session:session,runtime:runtime,
                                                  record:record,pause:pause,approve:approve)
        try runtime.verify()
        if let next {
            guard await client.observationScope(tool,arguments) == next.key.scope else {
                throw ToolFailure("Observation target changed. Result discarded.")
            }
            try runtime.verify()
            grant = next
        }
        if remember, let read = taskRead {
            guard await client.observationScope(read.tool,read.arguments) == read.key.scope else {
                throw ToolFailure("Observation target changed. Result discarded.")
            }
            try runtime.verify()
            // Never carry earlier grants across a mutation, fallback or unverified call.
            if trusted, observed != nil { cache = cached }
            cache.remember(read.key)
        }
        if trusted, let observed { observation = observed }
        if let read = verifyAfterSuccess, await client.observationScope(read.tool,read.arguments) == read.key.scope {
            try runtime.verify()
            grant = ObservationGrant(read.key,singleUse:true)
        }
        if session.toolRecords.indices.contains(record) {
            session.toolRecords[record].status = "completed"
            session.toolRecords[record].outputFolder = client.outputFolder(tool,arguments)
        }
        if reused { NSLog("[Richer] Approval reused for scoped observation") }
        if let image { receiveImage?(image) }
        return result
    }
}

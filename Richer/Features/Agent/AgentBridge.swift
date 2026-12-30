import Foundation
import Network

/// A private stdio MCP server for one CLI turn. Clients see a socket, never upstream credentials.
@MainActor final class AgentBridge {
    typealias Object = [String:Any]
    private let runtime: TaskRuntime
    private let session: TaskSession
    private let destination: String
    private var catalog = [Object]()
    private var tools = [String:(MCPClient,MCPTool)]()
    private let executor = ToolExecutor()
    private let directory = URL(fileURLWithPath:"/tmp/richer-" + UUID().uuidString)
    var path: String { directory.appendingPathComponent("m").path }
    private var listener: NWListener?
    // Codex can inspect the tool catalog on a second connection during a turn.
    private var workers = [ObjectIdentifier:(NWConnection,Task<Void,Never>)]()
    private var busy = false

    private init(_ runtime: TaskRuntime, session: TaskSession, destination: String) {
        self.runtime = runtime
        self.session = session
        self.destination = destination
    }

    static func start(_ plan: TaskPlan, session: TaskSession, store: ProviderStore? = nil) async throws -> AgentBridge? {
        guard plan.provider.kind.engine != nil, let runtime = plan.runtime,
              !runtime.servers.isEmpty || !runtime.candidates.isEmpty else { return nil }
        let bridge = AgentBridge(runtime,session:session,destination:plan.provider.destination)
        if let provider = runtime.bridgeProvider, let store {
            var review: ActionReview?
            bridge.executor.bridgeReview = {
                if let review { return review }
                guard let client = try? store.makeClient(for:provider) else { return nil }
                review = ActionReview(client:client,model:provider.defaultModel)
                return review
            }
        }
        do {
            try bridge.prepare()
            try await bridge.listen()
            try bridge.check()
            return bridge
        } catch {
            bridge.stop()
            throw error
        }
    }

    private func check() throws {
        try Task.checkCancellation()
        guard runtime.current() else { throw TaskIssue(String(localized:"Input or permissions changed. Run again.")) }
    }

    private func prepare() throws {
        if !runtime.candidates.isEmpty {
            let labels = runtime.candidates.map { $0.id + " = " + $0.displayName }
            catalog.append(["name":"richer_skill","description":"Load task instructions by id. " + labels.joined(separator:", "),
                "inputSchema":["type":"object","properties":["id":["type":"string","enum":runtime.candidates.map(\.id)]],"required":["id"]]])
        }
        if !runtime.servers.isEmpty {
            let names = runtime.servers.enumerated().map { "\($0.offset) \($0.element.capability.prefix(128))" }
            catalog.append(["name":"richer_discover","description":"List tools by server index. " + names.joined(separator:", "),
                "inputSchema":["type":"object","properties":["server":["type":"integer"]],"required":["server"]]])
            catalog.append(["name":"richer_call","description":"Execute a tool returned by richer_discover with its exact name and JSON arguments.",
                "inputSchema":["type":"object","properties":["name":["type":"string"],"arguments":["type":"object"]],"required":["name","arguments"]]])
        }
        try check()
    }

    private var discovered = [Int:String]()
    private func discover(_ index:Int) async throws -> String {
        if let value = discovered[index] { return value }
        guard runtime.servers.indices.contains(index) else { throw TaskIssue("Invalid server.") }
        let server = runtime.servers[index]
        let client = runtime.client(server)
        PluginActivity.track(client, session:session)
        let specs = try await client.connect()
        try check()
        var rows = [Object]()
        var bytes = 0
        for tool in specs {
            let name = "\(index).\(tool.name)"
            let hint = String(tool.hint.prefix(512))
            bytes += hint.utf8.count + tool.schema.utf8.count
            guard bytes <= 96000, tools.count < 128 else { throw TaskIssue("MCP catalog too large.") }
            rows.append(["name":name,"description":hint,"inputSchema":try JSONSerialization.jsonObject(with:Data(tool.schema.utf8))])
            tools[name] = (client,tool)
        }
        let value = try MCPClient.json(rows,compact:true)
        discovered[index] = value
        return value
    }

    private func invoke(_ params:Object, receiveImage: @escaping (Data) -> Void) async throws -> String {
        try check()
        guard !busy else { throw TaskIssue("Tool busy. Retry after the current call.") }
        busy = true
        defer { busy = false }
        guard let name = params["name"] as? String else { throw TaskIssue("Missing tool name.") }
        let args = params["arguments"] as? Object ?? [:]
        if name != "richer_call" { executor.invalidateObservation() }
        if name == "richer_skill", let id = args["id"] as? String,
           let skill = runtime.candidates.first(where:{ $0.id == id }) {
            let plan = try runtime.resolve(skill)
            session.identifyPlugin(plan)
            return plan.requests.first?.messages.first?.content ?? skill.instruction
        }
        if name == "richer_discover", let index = args["server"] as? Int { return try await discover(index) }
        guard name == "richer_call", let key = args["name"] as? String, let arguments = args["arguments"] as? Object,
              let (client,tool) = tools[key] else { throw TaskIssue("Unknown tool.") }
        return try await executor.invoke(tool, client:client, arguments:arguments, session:session,
                                         destination:destination, runtime:runtime, receiveImage:receiveImage)
    }

    private func reply(_ request:Object) async throws -> Data? {
        guard let id = request["id"] else { return nil }
        let params = request["params"] as? Object ?? [:]
        var response: Object = ["jsonrpc":"2.0","id":id]
        switch request["method"] as? String {
        case "initialize":
            response["result"] = ["protocolVersion":params["protocolVersion"] as? String ?? "2025-06-18",
                                  "capabilities":["tools":Object()],"serverInfo":["name":"Richer","version":"1"]]
        case "ping": response["result"] = Object()
        case "tools/list": response["result"] = ["tools":catalog]
        case "tools/call":
            do {
                var image:Data?
                let value = try await invoke(params) { image = $0 }
                var content = [["type":"text","text":value]]
                if let image { content.append(["type":"image","mimeType":"image/jpeg","data":image.base64EncodedString()]) }
                response["result"] = ["content":content]
            } catch {
                response["result"] = ["isError":true,"content":[["type":"text","text":error.localizedDescription]]]
            }
        default: response["error"] = ["code":-32601,"message":"Method not found"]
        }
        return try JSONSerialization.data(withJSONObject:response) + Data([10])
    }

    private func listen() async throws {
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .unix(path:path)
        let socket = try NWListener(using:params)
        listener = socket
        let (ready,signal) = AsyncThrowingStream<Void,Error>.makeStream()
        socket.stateUpdateHandler = { state in
            switch state {
            case .ready: signal.finish()
            case .failed(let error), .waiting(let error): signal.finish(throwing:error)
            default: break
            }
        }
        socket.newConnectionHandler = { [weak self] client in
            Task { @MainActor in
                guard let self, self.listener != nil, self.workers.count < 3 else { client.cancel(); return }
                client.start(queue:.main)
                self.workers[ObjectIdentifier(client)] = (client,Task { await self.serve(client) })
            }
        }
        socket.start(queue:.main)
        for try await _ in ready {}
    }

    private func serve(_ client:NWConnection) async {
        defer { client.cancel(); workers[ObjectIdentifier(client)] = nil }
        var buffer = Data()
        do {
            while !Task.isCancelled {
                let chunk:Data = try await withCheckedThrowingContinuation { continuation in
                    client.receive(minimumIncompleteLength:1,maximumLength:65536) { data,_,_,_ in
                        if let data, !data.isEmpty { continuation.resume(returning:data) }
                        else { continuation.resume(throwing:CancellationError()) }
                    }
                }
                buffer.append(chunk)
                guard buffer.count <= 1048576 else { return }
                while let end = buffer.firstIndex(of:10) {
                    let line = buffer[..<end]
                    buffer = buffer[buffer.index(after:end)...]
                    if line.isEmpty { continue }
                    guard let request = try JSONSerialization.jsonObject(with:line) as? Object else { return }
                    if let message = try await reply(request) {
                        try Task.checkCancellation()
                        try await withCheckedThrowingContinuation { (continuation:CheckedContinuation<Void,Error>) in
                            client.send(content:message,completion:.contentProcessed { error in
                                if let error { continuation.resume(throwing:error) }
                                else { continuation.resume() }
                            })
                        }
                    }
                }
            }
        } catch { return }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        for (client,worker) in workers.values { worker.cancel(); client.cancel() }
        workers.removeAll()
        if let id = executor.pendingGrant { session.cancelGrant(id) }
        try? FileManager.default.removeItem(at:directory)
    }
}

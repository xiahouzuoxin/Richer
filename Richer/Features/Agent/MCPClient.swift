import Foundation

struct MCPServer: Identifiable, Codable, Equatable {
    var id = UUID()
    var name = ""
    var endpoint = ""
    var local = false
    var arguments = ""
    var hasToken = false
    var trustReadOnly: Bool?
    var oauth:Bool?
    var oauthClientID:String?
    var credentialRevision: UUID?
    var plugin: PluginKind?
    var resourceAccess: Set<ResourceAccess>?
    var localAccess: LocalShell.Access?
    var desktop: DesktopPlugin?
    var disabled: Bool?
    var shortcutID: UUID?
    var account: String { "mcp." + id.uuidString + (oauth == true ? ".oauth" : "") }
    static let key = "richer.mcp.servers.v1"

    static func load(from defaults:UserDefaults) -> [Self] {
        guard let data = defaults.data(forKey:key) else { return [] }
        return (try? JSONDecoder().decode([Self].self,from:data)) ?? []
    }

    func validate() throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw TaskIssue("Enter a server name.") }
        guard available else { throw TaskIssue("Plugin disabled.") }
        if let plugin, plugin.isDesktop {
            guard let desktop, (desktop.scope.isEmpty || desktop.scope.hasPrefix("/")), desktop.scope != "/", desktop.scope != NSHomeDirectory(),
                  (desktop.node != nil) == (plugin == .commander), local, arguments.isEmpty,
                  !hasToken, oauth != true else { throw TaskIssue("Invalid local plugin.") }
        } else if desktop != nil { throw TaskIssue("Unexpected local settings.") }
        else if let plugin {
            let expected = plugin.preset()
            guard endpoint == expected.endpoint, local == expected.local, arguments.isEmpty,
                  !hasToken, oauth != true, plugin != .shortcut || shortcutID != nil else {
                throw TaskIssue("Invalid plugin configuration.")
            }
        }
        // Validated host adapters have a static catalog. Only execution needs
        // their pinned helper. Custom executables still require an absolute path.
        if deferredDriver {
            guard desktop?.digest.isEmpty == true, desktop?.nodeDigest == nil else { throw TaskIssue("Invalid driver configuration.") }
            return
        }
        if plugin == .browser || plugin?.inProcess == true { return }
        if local {
            guard endpoint.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: endpoint),
                  !hasToken else { throw TaskIssue(String(localized: "Choose an executable by absolute path.")) }
            return
        }
        guard let url = URL(string: endpoint), let host = url.host, !host.isEmpty,
              url.scheme == "https" || (url.scheme == "http" && ["localhost", "127.0.0.1", "[::1]"].contains(host)),
              url.user == nil, url.password == nil, url.fragment == nil, url.query == nil || (plugin == .web && endpoint == PluginKind.webEndpoint) else {
            throw TaskIssue(String(localized: "Use HTTPS or localhost HTTP, without credentials or query parameters."))
        }
    }
}

struct MCPTool: Identifiable {
    let name: String
    var hint: String
    let schema: String
    let readOnly: Bool
    var taskSupport: String?
    var runRole: RunIDAdapter.Role = .none
    var requiresConfirmation = false
    var repeatableObservation = false
    var id: String { name }

    static func declaresReadOnly(_ annotations: [String: Any]?) -> Bool {
        // JSON numbers also bridge to Bool. Require actual boolean hints.
        func flag(_ key: String, missing: Bool) -> Bool? {
            guard let raw = annotations?[key] else { return missing }
            guard let number = raw as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
            return number.boolValue
        }
        return flag("readOnlyHint", missing:false) == true && flag("destructiveHint", missing:false) == false
    }
}

// One initialized connection per tool sheet. Commands are serialized by the sheet.
final class MCPClient {
    typealias Object = [String: Any]
    let server: MCPServer
    private var session: URLSession?
    private var process: AgentPipe?
    var activity: PluginActivity?
    var pluginState = PluginState()
    @MainActor var callerID: UUID?
    @MainActor weak var host: Coordinator?
    @MainActor var preparedNative: NativeAction?

    private var sessionID: String?
    private var version: String?
    private var token: String?
    private var sequence = 0
    private var supportsTasks = false
    var finishedJobs = [String:String]()
    private(set) var tools: [MCPTool] = []
    private let tokens:MCPTokenStore
    init(_ server:MCPServer, tokens:MCPTokenStore = .shared) {
        self.server = server
        self.tokens = tokens
    }
    deinit { session?.invalidateAndCancel() }

    static func json(_ value: Any, compact: Bool = false) throws -> String {
        var options: JSONSerialization.WritingOptions = [.sortedKeys, .withoutEscapingSlashes]
        if !compact { options.insert(.prettyPrinted) }
        return String(decoding: try JSONSerialization.data(withJSONObject:value,options:options), as: UTF8.self)
    }

    static func arguments(_ text: String) throws -> Object {
        guard text.utf8.count < 64_000,
              let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? Object else {
            throw TaskIssue(String(localized: "Enter a JSON object under 64 KB."))
        }
        return obj
    }

    func connect() async throws -> [MCPTool] {
        try server.validate()
        if let catalog = server.localCatalog { tools = catalog; return catalog }
        if server.local {
            process = try AgentPipe(binary:URL(fileURLWithPath:server.endpoint),
                                    arguments:server.arguments.split(separator:"\n").map(String.init),
                                    directory:FileManager.default.temporaryDirectory,name:"MCP")
        }
        if server.oauth == true {
            do { token = try await tokens.access(server) }
            catch {
                await PluginAuthentication.shared.record(server,accepted:false)
                throw error
            }
        } else if server.hasToken {
            guard let value = KeychainStore.shared.read(account: server.account), !value.isEmpty else {
                await PluginAuthentication.shared.record(server,accepted:false)
                throw TaskIssue(String(localized: "Could not read the MCP token from Keychain."))
            }
            token = value
        }
        tools = try await handshake()
        if !server.local, server.plugin == nil {
            await PluginAuthentication.shared.record(server,accepted:true)
        }
        return tools
    }

    private func handshake() async throws -> [MCPTool] {
        let versions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
        let hello = try await rpc("initialize", [
            "protocolVersion": versions[0], "capabilities": Object(),
            "clientInfo": ["name": "Richer", "version": Bundle.main.richerVersion]
        ])
        guard let selected = hello["protocolVersion"] as? String, versions.contains(selected),
              (hello["capabilities"] as? Object)?["tools"] is Object else {
            throw TaskIssue(String(localized: "This server does not support a compatible MCP tools session."))
        }
        version = selected
        let tasks = (hello["capabilities"] as? Object)?["tasks"] as? Object
        let requests = tasks?["requests"] as? Object
        supportsTasks = selected == "2025-11-25" && (requests?["tools"] as? Object)?["call"] is Object
        _ = try await rpc("notifications/initialized", [:], notify: true)
        var params: Object = [:]
        var found: [MCPTool] = []
        var names = Set<String>()
        for _ in 0..<20 {
            let page = try await rpc("tools/list", params)
            guard let rows = page["tools"] as? [Object] else { throw TaskIssue("Invalid tools/list response.") }
            for row in rows {
                guard let name = row["name"] as? String, !name.isEmpty, name.utf8.count <= 256,
                      let schema = row["inputSchema"] as? Object, names.insert(name).inserted,
                      found.count < 500 else { throw TaskIssue("Invalid or oversized MCP catalog.") }
                found.append(MCPTool(name: name, hint: row["description"] as? String ?? "", schema: try Self.json(schema,compact:true),
                    readOnly: MCPTool.declaresReadOnly(row["annotations"] as? Object),
                    taskSupport: (row["execution"] as? Object)?["taskSupport"] as? String,
                    runRole:RunIDAdapter.role(row,name:name)))
            }
            guard let cursor = page["nextCursor"] as? String, !cursor.isEmpty else {
                return server.adaptCatalog(found)
            }
            params["cursor"] = cursor
        }
        throw TaskIssue("Too many MCP pages.")
    }

    func call(_ name: String, arguments: String) async throws -> String {
        try Self.content(await begin(name, arguments: arguments, allowTask: false))
    }

    private func connectIfNeeded(_ launch: () async throws -> AgentPipe) async throws {
        guard process == nil else { return }
        process = try await launch()
        do {
            let names = Set(try await handshake().map(\.name))
            guard tools.allSatisfy({ names.contains($0.name) }) else {
                throw ToolFailure(String(localized:"Incompatible local plugin. Check the installed version."))
            }
        } catch { process = nil; throw error }
    }

    func begin(_ name: String, arguments: String, allowTask: Bool = true) async throws -> Object {
        guard let tool = tools.first(where: { $0.name == name }) else { throw TaskIssue("Unknown MCP tool.") }
        let args = try Self.arguments(arguments)
        if server.plugin != nil, let result = try await performPluginAction(name, args,
            connectIfNeeded:connectIfNeeded, send:{ try await self.rpc("tools/call",$0) }) {
            return result
        }
        var params: Object = ["name": name, "arguments": args]
        if allowTask && supportsTasks && ["required", "optional"].contains(tool.taskSupport ?? "") {
            params["task"] = Object()
        }
        let reply = try await rpc("tools/call", params)
        return pluginResult(name,reply)
    }

    func task(_ id: String, result: Bool) async throws -> Object {
        try await rpc(result ? "tasks/result" : "tasks/get", ["taskId":id])
    }

    static func content(_ reply: Object) throws -> String {
        let text: String
        if let structured = reply["structuredContent"] as? Object {
            text = try Self.json(structured,compact:true)
        } else {
            let blocks = reply["content"] as? [Object] ?? []
            text = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
        }
        if reply["isError"] as? Bool == true { throw ToolFailure(text.isEmpty ? "MCP tool failed." : text) }
        guard !text.isEmpty else { throw TaskIssue(String(localized: "This tool returned no text or JSON.")) }
        return text
    }

    private func rpc(_ method: String, _ params: Object, notify: Bool = false) async throws -> Object {
        try Task.checkCancellation()
        sequence += 1
        var body: Object = ["jsonrpc": "2.0", "method": method, "params": params]
        if !notify { body["id"] = sequence }
        let data = try JSONSerialization.data(withJSONObject: body)
        let response: Object
        if let process {
            try await process.sendBytes(data + Data([10]))
            if notify { return [:] }
            response = try await process.receive(until:.now.advanced(by:.seconds(60)),matchingID:sequence)
        } else {
            do {
                do { response = try await post(data,notify:notify) }
                catch let challenge as MCPLoginRequired {
                    guard method == "initialize", server.oauth == true else { throw challenge }
                    do { token = try await tokens.access(server,rejected:token) }
                    catch { throw challenge }
                    try Task.checkCancellation()
                    response = try await post(data,notify:notify)
                }
            } catch let challenge as MCPLoginRequired {
                await PluginAuthentication.shared.record(server,accepted:false)
                throw challenge
            }
            if notify { return [:] }
        }
        guard response["jsonrpc"] as? String == "2.0", response["id"] as? Int == sequence else {
            throw TaskIssue("Mismatched MCP response.")
        }
        if let error = response["error"] as? Object {
            let message = error["message"] as? String ?? "MCP request failed."
            if method == "tools/call" { throw ToolFailure(message) }
            throw TaskIssue(String(message.prefix(1000)))
        }
        guard let result = response["result"] as? Object else { throw TaskIssue("Invalid MCP response.") }
        return result
    }

    private func post(_ data: Data, notify: Bool) async throws -> Object {
        guard !server.local, let url = URL(string: server.endpoint) else { throw URLError(.badURL) }
        let session = self.session ?? DirectConnection.session()
        self.session = session
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = data
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        if let sessionID { request.setValue(sessionID, forHTTPHeaderField: "MCP-Session-Id") }
        if let version { request.setValue(version, forHTTPHeaderField: "MCP-Protocol-Version") }
        var line = Data(), event = Data(), sse = false
        let early:Object? = try await DirectConnection.receive(request,session:session,limit:2_000_000) { part in
            switch part {
            case .header(let http):
                if http.statusCode == 401 {
                    throw MCPLoginRequired(challenge:http.value(forHTTPHeaderField:"WWW-Authenticate") ?? "")
                }
                guard (200...299).contains(http.statusCode) else { throw TaskIssue("MCP HTTP \(http.statusCode)") }
                if notify { return [:] }
                if version == nil { sessionID = http.value(forHTTPHeaderField:"MCP-Session-Id") }
                sse = http.mimeType == "text/event-stream"
            case .data(let chunk):
                guard sse else { line.append(chunk); return nil }
                var start = chunk.startIndex
                while let end = chunk[start...].firstIndex(of:10) {
                    line.append(chunk[start..<end])
                    start = end + 1
                    if line.last == 13 { line.removeLast() }
                    if line.isEmpty && !event.isEmpty {
                        if let obj = try JSONSerialization.jsonObject(with:event) as? Object,
                           obj["id"] as? Int == sequence, obj["method"] == nil { return obj }
                        event.removeAll(keepingCapacity:true)
                    } else if line.starts(with:"data:".utf8) {
                        event.append(line.dropFirst(5))
                        event.append(10)
                    }
                    line.removeAll(keepingCapacity:true)
                }
                line.append(chunk[start...])
            }
            return nil
        }
        if let early { return early }
        guard !sse, let obj = try JSONSerialization.jsonObject(with: line) as? Object else {
            throw TaskIssue("Missing MCP response.")
        }
        return obj
    }
}

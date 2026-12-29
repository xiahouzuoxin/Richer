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
    var desktop: DesktopPlugin?
    var disabled: Bool?
    var shortcutID: UUID?
    var account: String { "mcp." + id.uuidString + (oauth == true ? ".oauth" : "") }
    static let key = "richer.mcp.servers.v1"

    // Static schemas only. Expanding this catalog never starts a program,
    // requests credentials or contacts a remote service.
    var localCatalog: [MCPTool]? {
        switch plugin {
        case .fileSearch: [LocalNameSearch.tool]
        case .browser: BrowserTurn.tools
        case .shortcut: [ShortcutChoice.tool]
        case .cua: DesktopPlugin.tools(.cua)
        case .commander: DesktopPlugin.tools(.commander)
        default: nil
        }
    }
    var exposesDirectTool: Bool { plugin == .fileSearch }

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
    let hint: String
    let schema: String
    let readOnly: Bool
    var taskSupport: String?
    var returnsRun = false
    var acceptsRunID = false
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
    private let session: URLSession?
    private var process: AgentPipe?
    private var browser: BrowserTurn?
    private var snapshot: WindowSnapshot?
    var activity: PluginActivity?
    private var scopedDesktop: DesktopPlugin?
    private var projectRoot: FolderSource?

    // Resolve local references before the common review, never from model-supplied paths.
    @MainActor func prepareAction(_ name:String, _ args:Object, materials:[Material] = []) throws -> String? {
        if server.plugin == .fileSearch {
            _ = try LocalNameSearch.term(args)
            return String(localized:"Home folder (~) · Share matching file and folder paths only")
        }
        try selectScopeIfNeeded(name,args,materials:materials)
        return reviewTarget(args)
    }

    @MainActor private func selectScopeIfNeeded(_ name:String, _ args:Object, materials:[Material] = []) throws {
        guard let kind = server.plugin, var desktop = server.desktop else { return }
        if kind == .cua {
            if name == "list_windows" || name == "launch_app" {
                if let app = args["app"] as? String, args.count == 1 {
                    desktop.scope = try desktop.resolveApp(app)
                } else if name == "list_windows", args.isEmpty {
                    desktop.scope = scopedDesktop?.scope ?? desktop.scope
                } else { throw ToolFailure("Specify only the app name or bundle ID.") }
                snapshot = nil
            } else {
                desktop.scope = scopedDesktop?.scope ?? desktop.scope
            }
            guard !desktop.scope.isEmpty, try desktop.permits(URL(fileURLWithPath:desktop.scope)) else {
                throw ToolFailure("Use list_windows with an app name or bundle ID first. Check access in Plugins.")
            }
        } else {
            guard scopedDesktop == nil else { return }
            if !desktop.scope.isEmpty {
                projectRoot = try FolderSource(URL(fileURLWithPath:desktop.scope))
                scopedDesktop = desktop
                return
            }
            let projects = materials.filter { $0.directory != nil }
            if projects.count == 1, let project = projects.first, let url = project.directory {
                guard project.folder?.matches(url) == true else { throw ToolFailure("Project changed.") }
                desktop.scope = try DesktopPlugin.scopePath(kind,url)
            } else {
                guard let url = DesktopPlugin.chooseTarget(kind) else { throw ToolFailure("Target selection cancelled.") }
                desktop.scope = try DesktopPlugin.scopePath(kind,url)
            }
            projectRoot = try FolderSource(URL(fileURLWithPath:desktop.scope))
        }
        scopedDesktop = desktop
    }

    // Each adapter resolves opaque references locally. Unknown controls require manual review.
    func reviewTarget(_ arguments:Object) -> String? {
        if let browser {
            if let url = arguments["url"] as? String { return url }
            guard let ref = arguments["ref"] as? String else { return browser.host }
            guard let label = browser.target(ref), label.contains(" ") else { return nil }
            return browser.host + " · " + label
        }
        if let desktop = scopedDesktop ?? server.desktop {
            let name = (desktop.scope as NSString).lastPathComponent
            guard let token = arguments["element_token"] as? String else { return name }
            guard let label = snapshot?.label(token) else { return nil }
            return name + " · " + label
        }
        return ""
    }
    // Only host adapters can propose additional exact operations. No remote
    // schema, tool name or read-only hint alone can opt a server in.
    @MainActor func relatedRead(_ tool:MCPTool,_ arguments:Object) -> (MCPTool,Object)? {
        guard server.plugin == .cua, tool.name == "list_windows",
              let desktop = scopedDesktop ?? server.desktop,
              let id = desktop.singleWindow(arguments),
              let read = tools.first(where:{ $0.name == "get_window_state" }) else { return nil }
        return (read,["window_id":id])
    }

    // Only locally constrained observations can request a grant.
    // Server annotations never create this capability.
    @MainActor func observationScope(_ tool:MCPTool,_ arguments:Object) async -> String? {
        guard tool.repeatableObservation else { return nil }
        switch server.plugin {
        case .browser:
            guard arguments.isEmpty, let browser else { return nil }
            return await browser.pageIdentity()
        case .cua:
            guard tool.name == "get_window_state" else { return nil }
            return (scopedDesktop ?? server.desktop)?.windowIdentity(arguments)
        case .commander:
            guard tool.name == "read_file", let desktop = scopedDesktop ?? server.desktop,
                  let checked = try? desktop.fileArguments(tool.name,arguments),
                  let path = checked["path"] as? String,
                  let attrs = try? FileManager.default.attributesOfItem(atPath:path),
                  let device = attrs[.systemNumber], let file = attrs[.systemFileNumber],
                  let modified = attrs[.modificationDate] as? Date, let size = attrs[.size] else { return nil }
            return "\(path):\(device):\(file):\(modified.timeIntervalSince1970):\(size)"
        default: return nil
        }
    }

    private var sessionID: String?
    private var version: String?
    private var token: String?
    private var sequence = 0
    private var supportsTasks = false
    private(set) var tools: [MCPTool] = []
    private let tokens:MCPTokenStore
    init(_ server:MCPServer, tokens:MCPTokenStore = .shared) {
        self.server = server
        self.tokens = tokens
        session = server.local ? nil : DirectConnection.session()
    }
    deinit { session?.invalidateAndCancel() }

    static func json(_ value: Any) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]), as: UTF8.self)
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
            token = try await tokens.access(server)
        } else if server.hasToken {
            guard let value = KeychainStore.shared.read(account: server.account), !value.isEmpty else {
                throw TaskIssue(String(localized: "Could not read the MCP token from Keychain."))
            }
            token = value
        }
        tools = try await handshake()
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
        for _ in 0..<20 {
            let page = try await rpc("tools/list", params)
            guard let rows = page["tools"] as? [Object] else { throw TaskIssue("Invalid tools/list response.") }
            for row in rows {
                guard let name = row["name"] as? String, !name.isEmpty, name.utf8.count <= 256,
                      let schema = row["inputSchema"] as? Object, !found.contains(where: { $0.name == name }),
                      found.count < 500 else { throw TaskIssue("Invalid or oversized MCP catalog.") }
                let output = (row["outputSchema"] as? Object)?["properties"] as? Object
                let input = schema["properties"] as? Object
                found.append(MCPTool(name: name, hint: row["description"] as? String ?? "", schema: try Self.json(schema),
                    readOnly: MCPTool.declaresReadOnly(row["annotations"] as? Object),
                    taskSupport: (row["execution"] as? Object)?["taskSupport"] as? String,
                    returnsRun:output?["run_id"] != nil && output?["status"] != nil,
                    acceptsRunID:input?.count == 1 && input?["run_id"] != nil))
            }
            guard let cursor = page["nextCursor"] as? String, !cursor.isEmpty else {
                return server.plugin == .web ? found.filter { PluginKind.webNames.contains($0.name) } : found
            }
            params["cursor"] = cursor
        }
        throw TaskIssue("Too many MCP pages.")
    }

    func call(_ name: String, arguments: String) async throws -> String {
        try Self.content(await begin(name, arguments: arguments, allowTask: false))
    }

    func begin(_ name: String, arguments: String, allowTask: Bool = true) async throws -> Object {
        guard let tool = tools.first(where: { $0.name == name }) else { throw TaskIssue("Unknown MCP tool.") }
        let args = try Self.arguments(arguments)
        switch server.plugin {
        case .fileSearch:
            let result = try await LocalNameSearch.run(args)
            return ["content":[["type":"text","text":result]]]
        case .browser:
            if name == "open_in_chrome" {
                let receipt = try await BrowserTurn.openInChrome(args)
                return ["content":[["type":"text","text":receipt]]]
            }
            if browser == nil, name == "inspect_page", let url = args["url"] as? String {
                browser = try BrowserTurn(host:PluginKind.publicHost(url))
            }
            guard let browser else { throw ToolFailure("Open the public page first.") }
            let result = try await browser.perform(name,args)
            return ["content":[["type":"text","text":result]]]
        case .shortcut:
            let result = try await ShortcutChoice.run(server,text:args["text"] as? String ?? "")
            return ["content":[["type":"text","text":result]]]
        case .web:
            if name == "web_fetch" {
                guard let urls = args["urls"] as? [String], (1...4).contains(urls.count) else { throw ToolFailure("Read one to four URLs.") }
                for url in urls { _ = try PluginKind.publicHost(url) }
            }
        case .cua, .commander:
            guard let desktop = scopedDesktop ?? server.desktop, !desktop.scope.isEmpty else { throw ToolFailure("Missing desktop scope.") }
            if server.plugin == .cua {
                try await desktop.validateApp(name,args:args)
                if name == "launch_app" { return try await desktop.launchApp() }
            }
            if process == nil {
                process = try desktop.launch(server)
                do {
                    let names = Set(try await handshake().map(\.name))
                    guard tools.allSatisfy({ names.contains($0.name) }) else {
                        throw ToolFailure(String(localized:"Incompatible local plugin. Check the installed version."))
                    }
                } catch { process = nil; throw error }
            }
            if let projectRoot, !projectRoot.matches(URL(fileURLWithPath:desktop.scope)) {
                throw ToolFailure("Project changed.")
            }
            let scoped = server.plugin == .cua ? try await desktop.windowArguments(name,args) : try desktop.fileArguments(name,args)
            if server.plugin == .cua {
                if name == "click" || name == "set_value" {
                    guard snapshot?.matches(scoped, args["window_id"] as? UInt32) == true else {
                        throw ToolFailure(String(localized:"Open the selected app and inspect its window again."))
                    }
                }
                snapshot = nil
            }
            let result = try await rpc("tools/call", ["name":name,"arguments":scoped])
            if name == "get_window_state" {
                snapshot = WindowSnapshot(scoped, result)
                if var tree = result["structuredContent"] as? Object, result["isError"] as? Bool != true {
                    if let reason = tree["degraded_reason"] as? String, reason.contains("kAXErrorAPIDisabled") {
                        throw ToolFailure(String(localized:"Allow Accessibility for Richer in System Settings, then retry."))
                    }
                    tree.removeValue(forKey:"timings_ms")
                    if let rows = tree["elements"] as? [Object] {
                        tree["elements"] = rows.map { row in
                            row.filter { !["frame","actions","depth"].contains($0.key) }
                        }
                    }
                    return ["structuredContent":tree]
                }
            }
            return result
        case nil: break
        }
        var params: Object = ["name": name, "arguments": args]
        if allowTask && supportsTasks && ["required", "optional"].contains(tool.taskSupport ?? "") {
            params["task"] = Object()
        }
        let reply = try await rpc("tools/call", params)
        guard server.plugin == .web, reply["isError"] as? Bool != true else { return reply }
        // Avoid passing duplicate markdown, request IDs and large service metadata into the model.
        let rows = (reply["structuredContent"] as? Object)?["results"] as? [Object]
        guard let rows, !rows.isEmpty else { return reply }
        let compact = rows.prefix(8).compactMap { row -> String? in
            guard let url = row["url"] as? String else { return nil }
            let title = row["title"] as? String ?? ""
            let date = row["publish_date"] as? String ?? ""
            let text = row["full_content"] as? String ?? (row["excerpts"] as? [String])?.joined(separator:"\n") ?? ""
            return "\(title) \(date)\n\(url)\n" + AgentContext.excerpt(text,bytes:name == "web_search" ? 2200 : 16000)
        }
        guard !compact.isEmpty else { return reply }
        return ["content":[["type":"text","text":compact.joined(separator:"\n\n")]]]
    }

    func task(_ id: String, result: Bool) async throws -> Object {
        try await rpc(result ? "tasks/result" : "tasks/get", ["taskId":id])
    }

    static func content(_ reply: Object) throws -> String {
        let blocks = reply["content"] as? [Object] ?? []
        var text = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
        if let structured = reply["structuredContent"] as? Object { text = try Self.json(structured) }
        if reply["isError"] as? Bool == true { throw ToolFailure(String((text.isEmpty ? "MCP tool failed." : text).prefix(1000))) }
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
            do { response = try await post(data,notify:notify) }
            catch let challenge as MCPLoginRequired {
                guard method == "initialize", server.oauth == true else { throw challenge }
                do { token = try await tokens.access(server,rejected:token) }
                catch { throw challenge }
                try Task.checkCancellation()
                response = try await post(data,notify:notify)
            }
            if notify { return [:] }
        }
        guard response["jsonrpc"] as? String == "2.0", response["id"] as? Int == sequence else {
            throw TaskIssue("Mismatched MCP response.")
        }
        if let error = response["error"] as? Object {
            throw TaskIssue(String((error["message"] as? String ?? "MCP request failed.").prefix(1000)))
        }
        guard let result = response["result"] as? Object else { throw TaskIssue("Invalid MCP response.") }
        return result
    }

    private func post(_ data: Data, notify: Bool) async throws -> Object {
        guard let session, let url = URL(string: server.endpoint) else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = data
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        if let sessionID { request.setValue(sessionID, forHTTPHeaderField: "MCP-Session-Id") }
        if let version { request.setValue(version, forHTTPHeaderField: "MCP-Protocol-Version") }
        let (bytes, response) = try await session.bytes(for: request)
        defer { bytes.task.cancel() }
        if let http = response as? HTTPURLResponse, http.statusCode == 401 {
            throw MCPLoginRequired(challenge:http.value(forHTTPHeaderField:"WWW-Authenticate") ?? "")
        }
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw TaskIssue("MCP HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)")
        }
        if notify { return [:] }
        if version == nil { sessionID = http.value(forHTTPHeaderField: "MCP-Session-Id") }
        let sse = http.mimeType == "text/event-stream"
        var line = Data(), event = Data(), total = 0
        for try await byte in bytes {
            total += 1
            guard total <= 2_000_000 else { throw TaskIssue("MCP response exceeds 2 MB.") }
            if !sse || byte != 10 { line.append(byte); continue }
            if line.last == 13 { line.removeLast() }
            if line.isEmpty && !event.isEmpty {
                if let obj = try JSONSerialization.jsonObject(with: event) as? Object,
                   obj["id"] as? Int == sequence, obj["method"] == nil { return obj }
                event.removeAll(keepingCapacity: true)
            } else if line.starts(with: "data:".utf8) {
                event.append(line.dropFirst(5))
                event.append(10)
            }
            line.removeAll(keepingCapacity: true)
        }
        guard !sse, let obj = try JSONSerialization.jsonObject(with: line) as? Object else {
            throw TaskIssue("Missing MCP response.")
        }
        return obj
    }
}

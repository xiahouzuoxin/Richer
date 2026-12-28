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
    var account: String { "mcp." + id.uuidString + (oauth == true ? ".oauth" : "") }
    static let key = "richer.mcp.servers.v1"

    func validate() throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw TaskIssue("Enter a server name.") }
        if local {
            guard endpoint.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: endpoint),
                  !hasToken else { throw TaskIssue(String(localized: "Choose an executable by absolute path.")) }
            return
        }
        guard let url = URL(string: endpoint), let host = url.host, !host.isEmpty,
              url.scheme == "https" || (url.scheme == "http" && ["localhost", "127.0.0.1", "[::1]"].contains(host)),
              url.user == nil, url.password == nil, url.fragment == nil, url.query == nil else {
            throw TaskIssue(String(localized: "Use HTTPS or localhost HTTP, without credentials or query parameters."))
        }
    }
}

struct MCPTool: Identifiable {
    let name: String
    let hint: String
    let schema: String
    let readOnly: Bool
    var id: String { name }
}

// One initialized connection per tool sheet. Commands are serialized by the sheet.
final class MCPClient {
    typealias Object = [String: Any]
    let server: MCPServer
    private let session = DirectConnection.session()
    private var process: MCPProcess?
    private var sessionID: String?
    private var version: String?
    private var token: String?
    private var sequence = 0
    private(set) var tools: [MCPTool] = []
    private let tokens:MCPTokenStore
    init(_ server:MCPServer, tokens:MCPTokenStore = .shared) {
        self.server = server
        self.tokens = tokens
    }
    deinit { session.invalidateAndCancel() }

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
        if server.local { process = try MCPProcess(server) }
        if server.oauth == true {
            token = try await tokens.access(server)
        } else if server.hasToken {
            guard let value = KeychainStore.shared.read(account: server.account), !value.isEmpty else {
                throw TaskIssue(String(localized: "Could not read the MCP token from Keychain."))
            }
            token = value
        }
        let versions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
        let hello = try await rpc("initialize", [
            "protocolVersion": versions[0], "capabilities": Object(),
            "clientInfo": ["name": "Richer", "version": "0.4"]
        ])
        guard let selected = hello["protocolVersion"] as? String, versions.contains(selected),
              (hello["capabilities"] as? Object)?["tools"] is Object else {
            throw TaskIssue(String(localized: "This server does not support a compatible MCP tools session."))
        }
        version = selected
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
                found.append(MCPTool(name: name, hint: row["description"] as? String ?? "", schema: try Self.json(schema),
                    readOnly: (row["annotations"] as? Object)?["readOnlyHint"] as? Bool == true))
            }
            guard let cursor = page["nextCursor"] as? String, !cursor.isEmpty else {
                tools = found
                return found
            }
            params["cursor"] = cursor
        }
        throw TaskIssue("Too many MCP pages.")
    }

    func call(_ name: String, arguments: String) async throws -> String {
        guard tools.contains(where: { $0.name == name }) else { throw TaskIssue("Unknown MCP tool.") }
        let reply = try await rpc("tools/call", ["name": name, "arguments": try Self.arguments(arguments)])
        let blocks = reply["content"] as? [Object] ?? []
        var text = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
        if let structured = reply["structuredContent"] as? Object { text = try Self.json(structured) }
        if reply["isError"] as? Bool == true { throw TaskIssue(String((text.isEmpty ? "MCP tool failed." : text).prefix(1000))) }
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
            try await process.send(data)
            if notify { return [:] }
            response = try await process.receive(id: sequence)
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
        guard let url = URL(string: server.endpoint) else { throw URLError(.badURL) }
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

// Use pipes directly: never interpret a shell command or inherit provider secrets.
private final class MCPProcess {
    private let child = Process()
    private let input = Pipe(), output = Pipe()
    private var buffer = Data()
    init(_ server: MCPServer) throws {
        child.executableURL = URL(fileURLWithPath: server.endpoint)
        child.arguments = server.arguments.split(separator: "\n").map(String.init)
        child.environment = ["HOME": NSHomeDirectory(), "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin",
                             "LANG": "en_US.UTF-8", "TMPDIR": NSTemporaryDirectory()]
        child.currentDirectoryURL = FileManager.default.temporaryDirectory
        child.standardInput = input
        child.standardOutput = output
        child.standardError = FileHandle.nullDevice
        let writer = input.fileHandleForWriting.fileDescriptor
        let reader = output.fileHandleForReading.fileDescriptor
        guard fcntl(writer, F_SETNOSIGPIPE, 1) == 0, fcntl(writer, F_SETFL, O_NONBLOCK) == 0,
              fcntl(reader, F_SETFL, O_NONBLOCK) == 0 else { throw TaskIssue("Cannot configure MCP pipes.") }
        try child.run()
    }
    deinit {
        try? input.fileHandleForWriting.close()
        if child.isRunning { child.terminate() }
    }
    func send(_ data: Data) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        let message = data + Data([10])
        var offset = 0
        while offset < message.count {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
            let n = message.withUnsafeBytes {
                Darwin.write(input.fileHandleForWriting.fileDescriptor, $0.baseAddress!.advanced(by: offset), message.count - offset)
            }
            if n > 0 { offset += n }
            else if errno == EAGAIN { try await Task.sleep(for: .milliseconds(15)) }
            else { throw TaskIssue("MCP stdin closed.") }
        }
    }
    func receive(id: Int) async throws -> MCPClient.Object {
        let deadline = ContinuousClock.now.advanced(by: .seconds(60))
        var bytes = [UInt8](repeating: 0, count: 16384)
        var total = 0
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            while let newline = buffer.firstIndex(of: 10) {
                let line = buffer[..<newline]
                buffer.removeSubrange(...newline)
                if line.isEmpty { continue }
                if let obj = try JSONSerialization.jsonObject(with: line) as? MCPClient.Object,
                   obj["id"] as? Int == id, obj["method"] == nil { return obj }
            }
            let n = Darwin.read(output.fileHandleForReading.fileDescriptor, &bytes, bytes.count)
            if n > 0 {
                total += n
                guard total <= 2_000_000 else { throw TaskIssue("MCP response exceeds 2 MB.") }
                buffer.append(contentsOf: bytes.prefix(n))
            } else if n < 0 && errno == EAGAIN { try await Task.sleep(for: .milliseconds(20)) }
            else { throw TaskIssue(String(localized: "MCP process closed. Check the executable and arguments.")) }
        }
        throw URLError(.timedOut)
    }
}

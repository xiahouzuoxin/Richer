import AppKit

extension PluginKind {
    var documentation: URL {
        URL(string:self == .cua ? "https://cua.ai/docs/cua-driver" : "https://github.com/wonderwhy-er/DesktopCommanderMCP")!
    }
    // Only called by the owner of a newly created instance lock. Never repair
    // or merge an existing registry, even if empty, disabled or unreadable.
    static func seedDefaults(in defaults:UserDefaults) {
        guard defaults.object(forKey:MCPServer.key) == nil,
              defaults.object(forKey:"richer.providers.v1") == nil else { return }
        var driver = PluginKind.cua.preset()
        driver.endpoint = MCPServer.managedDriver
        driver.desktop = DesktopPlugin(scope:"",digest:Data(),node:nil,nodeDigest:nil)
        let servers = [PluginKind.web.preset(),PluginKind.browser.preset(),driver,PluginKind.shell.preset()]
        if let data = try? JSONEncoder().encode(servers) { defaults.set(data,forKey:MCPServer.key) }
    }

    func preset() -> MCPServer {
        var server = MCPServer(name:title)
        server.plugin = self
        server.local = true
        switch definition.source {
        case .native: server.endpoint = "native:" + rawValue
        case .shell: server.endpoint = LocalShell.binary; server.localAccess = .all
        case .remote(let profile): server.local = false; server.endpoint = profile.endpoint
        case .browser: server.endpoint = BrowserPackage.binary.path
        case .desktop: break
        case .shortcut: server.endpoint = "/usr/bin/shortcuts"
        }
        return server
    }

    func install() async throws -> MCPServer {
        let server = preset()
        switch definition.source {
        case .shell, .native: try server.validate()
        case .remote(let profile):
            let tools = try await MCPClient(server).connect()
            try profile.requireTools(tools)
        case .browser: try await BrowserPackage.install()
        case .desktop:
            let binary = try await DesktopInstaller(kind:self).resolve()
            try Task.checkCancellation()
            return try await DesktopPlugin.link(self,binary:binary,target:nil)
        case .shortcut: throw TaskIssue("Choose a shortcut.")
        }
        try Task.checkCancellation()
        return server
    }

    static func publicHost(_ text: String) throws -> String {
        guard let url = URL(string:text), url.scheme == "https",
              url.user == nil, url.password == nil, url.port == nil || url.port == 443,
              let host = url.host?.lowercased(), host.count <= 253,
              host.range(of: #"^([a-z0-9][a-z0-9-]{0,62}\.)+[a-z]{2,63}$"#,options:.regularExpression) != nil,
              !["local","internal","lan","localhost","home","arpa"].contains(String(host.split(separator:".").last!))
        else { throw ToolFailure("Use a public HTTPS URL without credentials.") }
        return host
    }
}

extension MCPServer {
    static let managedDriver = "managed:cua"
    var deferredDriver:Bool { plugin == .cua && endpoint == Self.managedDriver }
    var capability: String {
        switch plugin {
        case .richer: "Richer: " + ResourceAccess.hint(resourceAccess ?? [])
        case .capture: "Automatically screenshot or OCR a screen area, current or named window. OCR attached images."
        case .captions: "Start, pause or stop microphone captions, translate live, read recent transcript."
        case .dictionary: "Look up a word, pronunciation and definitions."
        case .shell: shellAccess.hint
        case .web: "Parallel: search current public information or read public URLs. Cite source links."
        case .browser: "Open visible Chrome tabs for the user or inspect a website in an isolated browser."
        case .cua: "Inspect and operate windows of " + (desktop?.targetName ?? "Mac apps by name or bundle ID. Switch apps using list_windows(app).")
        case .commander: "Read and edit files relative to " + (desktop?.targetName ?? "the attached project. Ask if unclear.")
        case .shortcut: "Run the user-approved Apple shortcut: " + name
        case nil: name
        }
    }
    var displayName: String { plugin == .shortcut ? name : plugin?.title ?? name }
    var available: Bool { disabled != true }
}

enum PluginProcess {
    static func directory() throws -> URL {
        let url = URL(fileURLWithPath:"/tmp/richer-" + UUID().uuidString, isDirectory:true)
        try FileManager.default.createDirectory(at:url, withIntermediateDirectories:false, attributes:[.posixPermissions:0o700])
        return url
    }

    // No shell, inherited credentials or open-ended process lifetime.
    static func run(_ binary: URL, _ args: [String], in folder: URL, env: [String:String] = [:],
                    maxBytes: Int = 2_000_000, timeout: Duration = .seconds(45)) async throws -> Data {
        try Task.checkCancellation()
        let output = folder.appendingPathComponent(UUID().uuidString)
        try Data().write(to:output)
        defer { try? FileManager.default.removeItem(at:output) }
        let handle = try FileHandle(forWritingTo:output)
        defer { try? handle.close() }
        let task = Process()
        task.executableURL = binary
        task.currentDirectoryURL = folder
        task.arguments = args
        task.environment = ["PATH":"/usr/bin:/bin", "LANG":"en_US.UTF-8","HOME":NSHomeDirectory(),"TMPDIR":folder.path]
            .merging(env) { _, new in new }
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = handle
        task.standardError = FileHandle.nullDevice
        let (events, signal) = AsyncStream<Int32>.makeStream()
        task.terminationHandler = { child in signal.yield(child.terminationStatus); signal.finish() }
        try task.run()
        let timer = Task {
            try await Task.sleep(for:timeout)
            signal.finish()
        }
        defer {
            timer.cancel()
            if task.isRunning { task.terminate() }
        }
        for await status in events {
            try Task.checkCancellation()
            guard try handle.offset() <= maxBytes else { throw TaskIssue("Plugin output too large.") }
            let data = try Data(contentsOf:output,options:.mappedIfSafe)
            guard status == 0 else {
                if let response = try? JSONSerialization.jsonObject(with:data) as? AgentObject,
                   let message = response["error"] as? String { throw ToolFailure(String(message.prefix(500))) }
                throw TaskIssue("Plugin exited (\(status)).")
            }
            return data
        }
        try Task.checkCancellation()
        throw URLError(.timedOut)
    }
}

/// Coalesce concurrent first uses. Retain neither a helper nor a completed
/// result. Each connection verifies its executable before launching it.
actor PluginProvisioner {
    static let shared = PluginProvisioner()
    private struct Download {
        let task: Task<MCPServer,Error>
        var callers = Set<UUID>()
    }
    private var pending: [PluginKind:Download] = [:]
    private let install: @Sendable (PluginKind) async throws -> MCPServer

    init(install:@escaping @Sendable (PluginKind) async throws -> MCPServer = { try await $0.install() }) {
        self.install = install
    }

    func resolve(_ kind:PluginKind) async throws -> MCPServer {
        try Task.checkCancellation()
        let caller = UUID()
        var download = pending[kind] ?? Download(task: Task { try await install(kind) })
        download.callers.insert(caller)
        pending[kind] = download
        defer { release(kind,caller) }
        return try await withTaskCancellationHandler {
            let result = try await download.task.value
            try Task.checkCancellation()
            return result
        } onCancel: {
            Task { await self.release(kind,caller) }
        }
    }

    private func release(_ kind:PluginKind,_ caller:UUID) {
        guard pending[kind]?.callers.remove(caller) != nil else { return }
        if pending[kind]?.callers.isEmpty == true {
            pending.removeValue(forKey:kind)?.task.cancel()
        }
    }
}

struct ShortcutChoice: Identifiable {
    let id: UUID
    let name: String
    var server: MCPServer {
        var value = PluginKind.shortcut.preset()
        value.shortcutID = id
        value.name = name
        return value
    }
    static let tool = MCPTool(name:"run_shortcut",hint:"Run this selected Apple shortcut with optional plain text.",
        schema:#"{"type":"object","properties":{"text":{"type":"string"}},"additionalProperties":false}"#,readOnly:false)

    static func list() async throws -> [Self] {
        let work = try PluginProcess.directory()
        defer { try? FileManager.default.removeItem(at:work) }
        let data = try await PluginProcess.run(URL(fileURLWithPath:"/usr/bin/shortcuts"),
                                               ["list","--show-identifiers"],in:work)
        return String(decoding:data,as:UTF8.self).split(separator:"\n").compactMap { line in
            guard let start = line.lastIndex(of:"("), line.hasSuffix(")"),
                  let id = UUID(uuidString:String(line[start...].dropFirst().dropLast())) else { return nil }
            return Self(id:id,name:String(line[..<start]).trimmingCharacters(in:.whitespaces))
        }
    }

    static func run(_ server:MCPServer, text:String) async throws -> String {
        guard let id = server.shortcutID, try await list().contains(where: { $0.id == id && $0.name == server.name })
        else { throw ToolFailure("Shortcut changed or unavailable. Select it again.") }
        let work = try PluginProcess.directory()
        defer { try? FileManager.default.removeItem(at:work) }
        let input = work.appendingPathComponent("input.txt"), output = work.appendingPathComponent("output.txt")
        try Data(text.utf8).write(to:input)
        _ = try await PluginProcess.run(URL(fileURLWithPath:"/usr/bin/shortcuts"),
            ["run",id.uuidString,"-i",input.path,"-o",output.path,"--output-type","public.plain-text"],in:work,timeout:.seconds(120))
        guard FileManager.default.fileExists(atPath:output.path) else { return "Shortcut finished." }
        let file = try FileHandle(forReadingFrom:output)
        defer { try? file.close() }
        let data = try file.read(upToCount:64000) ?? Data()
        return data.isEmpty ? "Shortcut finished." : String(decoding:data,as:UTF8.self)
    }
}

// Live clients own a weakly registered cancellation handle, never the session.
@MainActor final class PluginActivity {
    private static let active = NSHashTable<PluginActivity>.weakObjects()
    private weak var session: TaskSession?
    private let serverID: UUID
    private init(_ id:UUID, _ session:TaskSession) {
        self.serverID = id
        self.session = session
    }
    static func track(_ client:MCPClient, session:TaskSession) {
        let handle = PluginActivity(client.server.id,session)
        client.activity = handle
        active.add(handle)
    }
    static func revoke(_ id:UUID) {
        for handle in active.allObjects where handle.serverID == id {
            if let session = handle.session, session.running { session.stop(discard:true) }
        }
    }
}

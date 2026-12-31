import AppKit
import CryptoKit

// A plugin can expose a remote MCP connection or a small, fixed native adapter.
// Keep using MCPServer.id for credentials, permissions and in-flight invalidation.
enum PluginKind: String, Codable, CaseIterable, Identifiable {
    case web, browser, shortcut, cua, commander, shell, capture, captions, dictionary, richer
    var isDesktop: Bool { self == .cua || self == .commander }
    var documentation: URL {
        URL(string:self == .cua ? "https://cua.ai/docs/cua-driver" : "https://github.com/wonderwhy-er/DesktopCommanderMCP")!
    }
    var id: Self { self }
    var title: String {
        switch self {
        case .richer: "Richer"
        case .capture: String(localized:"Capture")
        case .captions: String(localized:"Captions")
        case .dictionary: String(localized:"Dictionary")
        case .shell: "Local Shell"
        case .web: String(localized:"Search & read the web")
        case .browser: String(localized:"Browser automation")
        case .cua: "Cua Driver"
        case .commander: "Desktop Commander MCP"
        case .shortcut: String(localized:"Apple Shortcuts")
        }
    }
    var icon: String {
        switch self {
        case .richer: "bubble.left.and.text.bubble.right"
        case .capture: "camera.viewfinder"
        case .captions: "captions.bubble"
        case .dictionary: "book"
        case .shell: "terminal"
        case .web: "globe"
        case .browser: "safari"
        case .cua: "macwindow"
        case .commander: "folder.badge.gearshape"
        case .shortcut: "square.stack.3d.up"
        }
    }
    var summary: String {
        switch self {
        case .richer: String(localized:"Read saved chats and app information, and manage scheduled tasks. Temporary chats stay private.")
        case .capture: String(localized:"Capture an image or read text from a display, window or region. Recognize text in attachments.")
        case .captions: String(localized:"Control live captions, translate speech in segments and share recent text with permission.")
        case .dictionary: String(localized:"Look up words in the configured dictionary.")
        case .shell: String(localized:"Run offline commands. New files are temporary by default. Changes to your files require confirmation.")
        case .web: String(localized:"Parallel · Search public information and read pages. Queries and URLs go to Parallel.")
        case .browser: String(localized:"Open visible Chrome tabs or interact with one site in a separate private session.")
        case .cua: String(localized:"Open apps, inspect windows and edit controls. Requires Accessibility access.")
        case .commander: String(localized:"Read and edit files in one project. No shell access.")
        case .shortcut: String(localized:"Choose a shortcut. Its actions may require confirmation.")
        }
    }
    static let webEndpoint = "https://mcp.parallel.ai/mcp?tools=web_search,web_fetch"
    static let webNames: Set<String> = ["web_search","web_fetch"]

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
        server.local = self != .web
        switch self {
        case .capture, .captions, .dictionary, .richer: server.endpoint = "native:" + rawValue
        case .shell: server.endpoint = LocalShell.binary; server.localAccess = .all
        case .web: server.endpoint = Self.webEndpoint
        case .browser: server.endpoint = BrowserPackage.binary.path
        case .cua, .commander: break
        case .shortcut: server.endpoint = "/usr/bin/shortcuts"
        }
        return server
    }

    func install() async throws -> MCPServer {
        let server = preset()
        switch self {
        case .shell, .capture, .captions, .dictionary, .richer: try server.validate()
        case .web:
            let tools = try await MCPClient(server).connect()
            guard Set(tools.map(\.name)) == Self.webNames else { throw TaskIssue("Parallel tools unavailable.") }
        case .browser: try await BrowserPackage.install()
        case .cua, .commander:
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

enum BrowserPackage {
    static let version = "0.45.1"
    static let chrome = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
    static let binary = URL.applicationSupportDirectory
        .appendingPathComponent(Bundle.main.bundleIdentifier ?? "com.zuoxin.Richer")
        .appendingPathComponent("Plugins/agent-browser/\(version)/agent-browser")
    #if arch(arm64)
    static let arch = "arm64"
    static let integrity = "aXZ6WQx0vTf+vnxytm1B7ycprkcJ82NA8PzCXj9XisvhTeD0OqlJGMeKxgXXtEdZWY1/CI0oEUbMotcX4p2mfg=="
    static let checksum = "2d066f18d715ef7e89eb5bd4026cd2a266e9532c9e1dcd07fe018bdf87183fc7"
    #else
    static let arch = "x64"
    static let integrity = "p8oXKsVm0upt1GrE0tWNouL4PtrBpW3GI0vfhzACjF8hDodB8kvEdDLj22OrolLUy+Gl0SskbbtAaKQ/hAWYJg=="
    static let checksum = "8bedfd15ffc822f171ea835272d2afb0524489ecbf1204ea4d52d8c8dcf17e7b"
    #endif

    static func verified(_ data: Data) -> Bool {
        SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined() == checksum
    }

    static func install() async throws {
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: chrome) else { throw TaskIssue(String(localized:"Install Google Chrome first.")) }
        if fm.isExecutableFile(atPath:binary.path), verified(try Data(contentsOf:binary,options:.mappedIfSafe)) { return }
        let package = "cli-darwin-" + arch
        let url = URL(string:"https://registry.npmjs.org/@agent-browser/\(package)/-/\(package)-\(version).tgz")!
        let session = DirectConnection.session()
        defer { session.invalidateAndCancel() }
        let (file, response) = try await session.download(from:url)
        defer { try? fm.removeItem(at:file) }
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              Data(SHA512.hash(data:try Data(contentsOf:file,options:.mappedIfSafe))).base64EncodedString() == integrity
        else { throw TaskIssue("Package verification failed.") }
        let work = try PluginProcess.directory()
        defer { try? fm.removeItem(at:work) }
        let bytes = try await PluginProcess.run(URL(fileURLWithPath:"/usr/bin/tar"),
            ["-xOf",file.path,"package/bin/agent-browser"], in:work,maxBytes:40_000_000)
        guard verified(bytes) else { throw TaskIssue("Binary verification failed.") }
        try Task.checkCancellation()
        try fm.createDirectory(at:binary.deletingLastPathComponent(),withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        try bytes.write(to:binary,options:.atomic)
        try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:binary.path)
        _ = try await PluginProcess.run(binary,["--version"],in:work)
    }
}

final class BrowserTurn {
    static let tools = [
        MCPTool(name:"open_in_chrome",hint:"Open a public HTTPS URL visibly in the user's own Google Chrome and leave it open. Use when asked to open a site or show search results. For a search, pass the final encoded results URL. Returns handoff status only, no page content.",
                schema:#"{"type":"object","properties":{"url":{"type":"string"}},"required":["url"],"additionalProperties":false}"#,readOnly:false),
        MCPTool(name:"inspect_page",hint:"Invisible isolated automation only. Does NOT show the user a tab. One host per turn. Returns a snapshot with @eN element IDs.",
                schema:#"{"type":"object","properties":{"url":{"type":"string"}},"required":["url"],"additionalProperties":false}"#,readOnly:true),
        MCPTool(name:"snapshot",hint:"Read again only after an asynchronous change. Open, fill and click already return fresh snapshots.",
                schema:#"{"type":"object","properties":{},"additionalProperties":false}"#,readOnly:true,repeatableObservation:true),
        MCPTool(name:"click",hint:"Click an element in the latest snapshot. Check the returned page.",
                schema:#"{"type":"object","properties":{"ref":{"type":"string"}},"required":["ref"],"additionalProperties":false}"#,readOnly:false),
        MCPTool(name:"fill",hint:"Fill a text field in the latest snapshot. Never enter secrets.",
                schema:#"{"type":"object","properties":{"ref":{"type":"string"},"text":{"type":"string"}},"required":["ref","text"],"additionalProperties":false}"#,readOnly:false)
    ]
    @MainActor static func openInChrome(_ args: AgentObject) async throws -> String {
        guard args.count == 1, let raw = args["url"] as? String, raw.utf8.count < 4096,
              let url = URL(string:raw), !raw.contains("\\") else { throw ToolFailure("Expected one HTTPS URL.") }
        _ = try PluginKind.publicHost(url.absoluteString)
        let workspace = NSWorkspace.shared
        let identifier = "com.google.Chrome"
        guard let app = workspace.urlForApplication(withBundleIdentifier:identifier) else {
            throw ToolFailure(String(localized:"Install Google Chrome first."))
        }
        let options = NSWorkspace.OpenConfiguration()
        options.activates = true
        options.createsNewApplicationInstance = false
        try Task.checkCancellation()
        let running = try await workspace.open([url],withApplicationAt:app,configuration:options)
        guard running.bundleIdentifier == identifier, !running.isTerminated else { throw ToolFailure("Chrome did not accept the URL.") }
        return "macOS handed the URL to the user's visible Google Chrome. Page load and contents are not verified. URL: " + url.absoluteString
    }

    private let folder: URL
    private let executable: URL
    private let environment: [String:String]
    let host: String
    private var refs = [String:String]()
    func target(_ ref:String) -> String? {
        guard let value = refs[ref] else { return nil }
        return String(value.filter { !$0.isNewline }.prefix(140))
    }
    init(host: String) throws {
        self.host = host
        let binary = BrowserPackage.binary
        folder = try PluginProcess.directory()
        executable = folder.appendingPathComponent("agent-browser")
        do {
            // Keep a private link for cleanup even if the package is uninstalled mid-turn.
            do { try FileManager.default.linkItem(at: binary, to: executable) }
            catch { try FileManager.default.copyItem(at: binary, to: executable) }
            guard BrowserPackage.verified(try Data(contentsOf:executable,options:.mappedIfSafe)) else {
                throw TaskIssue("Reinstall the browser plugin.")
            }
        } catch {
            try? FileManager.default.removeItem(at:folder)
            throw error
        }
        let config = folder.appendingPathComponent("config.json")
        try Data("{}".utf8).write(to:config)
        environment = ["HOME":folder.path,"AGENT_BROWSER_SOCKET_DIR":folder.path,
            "AGENT_BROWSER_CONFIG":config.path,"AGENT_BROWSER_EXECUTABLE_PATH":BrowserPackage.chrome,
            "AGENT_BROWSER_ALLOWED_DOMAINS":host,"AGENT_BROWSER_SESSION":"richer",
            "AGENT_BROWSER_DOWNLOAD_PATH":folder.path,"AGENT_BROWSER_IDLE_TIMEOUT_MS":"90000"]
    }
    deinit {
        let directory = folder, env = environment, cli = executable
        Task.detached(priority:.utility) {
            _ = try? await PluginProcess.run(cli,["--json","close"],in:directory,env:env,timeout:.seconds(10))
            try? FileManager.default.removeItem(at:directory)
        }
    }

    private func command(_ args: [String]) async throws -> AgentObject {
        let data = try await PluginProcess.run(executable,["--json"] + args,in:folder,env:environment)
        guard let root = try JSONSerialization.jsonObject(with:data) as? AgentObject,
              let value = root["data"] as? AgentObject else { throw ToolFailure("No browser result.") }
        return value
    }

    func pageIdentity() async -> String? {
        guard let state = try? await command(["get","url"]), let url = state["url"] as? String,
              url.utf8.count <= 4096, (try? PluginKind.publicHost(url)) == host else { return nil }
        return url
    }

    func perform(_ name: String, _ args: AgentObject) async throws -> String {
        if name == "inspect_page", let url = args["url"] as? String {
            guard try PluginKind.publicHost(url) == host else { throw ToolFailure("Open another site in a new turn.") }
            _ = try await command(["open",url])
        } else if name != "snapshot" {
            guard let ref = args["ref"] as? String, refs[ref] != nil else {
                throw ToolFailure("Use a current element reference such as @e1.")
            }
            switch name {
            case "click": _ = try await command(["click",ref])
            case "fill":
                guard let text = args["text"] as? String, !text.hasPrefix("-"), text.utf8.count < 4096, !text.contains("\0")
                else { throw ToolFailure("Invalid field text.") }
                _ = try await command(["fill",ref,text])
            default: throw ToolFailure("Unknown browser operation.")
            }
        }
        refs.removeAll()
        let page = try await command(["snapshot","-c"])
        guard let text = page["snapshot"] as? String else { throw ToolFailure("No page snapshot.") }
        if let items = page["refs"] as? AgentObject {
            for (key,item) in items where key.range(of:"^e[0-9]+$",options:.regularExpression) != nil {
                guard let fields = item as? AgentObject, let role = fields["role"] as? String else { continue }
                refs["@" + key] = role + " " + (fields["name"] as? String ?? "")
            }
        }
        let url = (page["origin"] as? String) ?? host
        return "Isolated background session. Nothing opened in the user’s Chrome. " + url + "\n" + String(text.prefix(16000))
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

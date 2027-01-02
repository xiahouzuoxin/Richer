import AppKit
import CryptoKit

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

extension MCPClient {
    func performBrowserAction(_ name:String, _ args:Object) async throws -> String {
        if name == "open_in_chrome" { return try await BrowserTurn.openInChrome(args) }
        if pluginState.browser == nil, name == "inspect_page", let url = args["url"] as? String {
            let host = try PluginKind.publicHost(url)
            if !FileManager.default.isExecutableFile(atPath:BrowserPackage.binary.path) {
                _ = try await PluginProvisioner.shared.resolve(.browser)
            }
            try Task.checkCancellation()
            pluginState.browser = try BrowserTurn(host:host)
        }
        guard let browser = pluginState.browser else { throw ToolFailure("Open the public page first.") }
        return try await browser.perform(name,args)
    }
}

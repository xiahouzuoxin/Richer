import AppKit
import CryptoKit

/// Explicitly linked local software. No package manager, shell, or startup probes.
struct DesktopPlugin: Codable, Equatable {
    var scope: String
    var blockedApps: [String]?

    @MainActor func resolveApp(_ query:String) throws -> String {
        let invalid = ToolFailure(String(localized:"Use an exact app name or bundle ID. Check access in Plugins."))
        let name = query.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 150, !name.contains("/"), !name.contains("\\"),
              name.rangeOfCharacter(from:.controlCharacters) == nil else { throw invalid }
        let ws = NSWorkspace.shared
        var candidates = Set<URL>()
        func include(_ url:URL) { candidates.insert(url.resolvingSymlinksInPath()) }
        for app in ws.runningApplications where app.activationPolicy == .regular {
            if let url = app.bundleURL, [app.bundleIdentifier,app.localizedName,url.deletingPathExtension().lastPathComponent]
                .contains(where:{ $0?.caseInsensitiveCompare(name) == .orderedSame }) { include(url) }
        }
        if name.contains("."), let url = ws.urlForApplication(withBundleIdentifier:name) { include(url) }
        let base = (name as NSString).pathExtension.lowercased() == "app" ? String(name.dropLast(4)) : name
        for folder in ["/Applications","/System/Applications","/System/Applications/Utilities","/System/Library/CoreServices",NSHomeDirectory()+"/Applications"] {
            let url = URL(fileURLWithPath:folder).appendingPathComponent(base+".app")
            if FileManager.default.fileExists(atPath:url.path) { include(url) }
        }
        guard candidates.count == 1, let url = candidates.first, scope.isEmpty || scope == url.path,
              try permits(url) else { throw invalid }
        return url.path
    }

    func permits(_ url:URL) throws -> Bool {
        guard let bundle = Bundle(url:url), let id = bundle.bundleIdentifier,
              id != Bundle.main.bundleIdentifier, bundle.executableURL != nil,
              bundle.object(forInfoDictionaryKey:"CFBundlePackageType") as? String == "APPL",
              bundle.object(forInfoDictionaryKey:"LSBackgroundOnly") as? Bool != true,
              !(blockedApps ?? []).contains(where:{ $0.caseInsensitiveCompare(id) == .orderedSame }) else { return false }
        return try Self.scopePath(.cua,url) == url.path
    }

    @MainActor func validateApp(_ name:String, args:AgentObject) throws {
        guard try permits(URL(fileURLWithPath:scope)) else { throw ToolFailure("App changed.") }
        if let app = args["app"] as? String {
            guard args.count == 1, try resolveApp(app) == scope else { throw ToolFailure("App changed.") }
        } else if name == "launch_app" { throw ToolFailure("Specify the app to open.") }
    }

    @MainActor func launchApp() async throws -> AgentObject {
        let url = URL(fileURLWithPath:scope)
        guard try permits(url) else { throw ToolFailure("App unavailable.") }
        let app = try await NSWorkspace.shared.openApplication(at:url,configuration:.init())
        guard app.bundleURL?.resolvingSymlinksInPath().path == scope else { throw ToolFailure("App changed.") }
        return ["content":[["type":"text","text":"macOS accepted the launch of " + url.lastPathComponent + ". Window visibility is unverified. List its windows to check."]]]
    }

    var targetName: String? { scope.isEmpty ? nil : (scope as NSString).lastPathComponent }
    static func detect(_ kind:PluginKind, paths:[String]? = nil) async -> URL? {
        guard kind.isDesktop else { return nil }
        let command = kind == .cua ? "cua-driver" : "desktop-commander"
        var dirs = paths ?? LocalAgent.searchPaths()
        if paths == nil {
            dirs.insert(DesktopInstaller(kind:kind).binary.deletingLastPathComponent().path,at:0)
            if kind == .cua { dirs += ["/Applications/CuaDriver.app/Contents/MacOS",NSHomeDirectory() + "/Applications/CuaDriver.app/Contents/MacOS"] }
        }
        for dir in dirs {
            let url = URL(fileURLWithPath:dir).appendingPathComponent(command)
            if FileManager.default.isExecutableFile(atPath:url.path),
               (try? url.resolvingSymlinksInPath().resourceValues(forKeys:[.isRegularFileKey]).isRegularFile) == true { return url }
        }
        return nil
    }

    @MainActor static func chooseTarget(_ kind:PluginKind, blocking:Bool = false) -> URL? {
        let panel = NSOpenPanel()
        panel.title = kind.title
        panel.message = blocking ? String(localized:"Choose an app to block.") : kind == .cua ? String(localized:"Choose the app Richer can operate.") :
            String(localized:"Choose the project Richer can access.")
        panel.canChooseDirectories = kind == .commander
        panel.canChooseFiles = kind == .cua
        if kind == .cua {
            panel.allowedContentTypes = [.application]
            panel.directoryURL = URL(fileURLWithPath:"/Applications")
        }
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func scopePath(_ kind:PluginKind,_ target:URL) throws -> String {
        let url = target.resolvingSymlinksInPath()
        guard (try? url.resourceValues(forKeys:[.isDirectoryKey]).isDirectory) == true,
              kind == .commander ? (url.path != "/" && url.path != NSHomeDirectory()) : url.pathExtension == "app" else {
            throw ToolFailure(String(localized:"Choose one app or a project folder."))
        }
        return url.path
    }
    let digest: Data
    let node: String?
    let nodeDigest: Data?

    static func fingerprint(_ path: String) throws -> Data {
        let url = URL(fileURLWithPath:path)
        guard path.hasPrefix("/"), FileManager.default.isExecutableFile(atPath:path),
              try url.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile == true else {
            throw ToolFailure(String(localized:"Select the installed executable."))
        }
        let handle = try FileHandle(forReadingFrom:url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount:262144), !chunk.isEmpty {
            try Task.checkCancellation()
            hash.update(data:chunk)
        }
        return Data(hash.finalize())
    }

    static func link(_ kind:PluginKind, binary:URL, target:URL?) async throws -> MCPServer {
        let commander = kind == .commander
        guard kind.isDesktop, binary.lastPathComponent == (commander ? "desktop-commander" : "cua-driver") else {
            throw ToolFailure(String(localized:"Select the installed executable."))
        }
        let scope = try target.map { try scopePath(kind,$0) } ?? ""
        let path = binary.resolvingSymlinksInPath().path
        var node: String?
        if commander {
            let installer = DesktopInstaller(kind:kind)
            let bins = binary.path == installer.binary.path ? [installer.root.appendingPathComponent("bin").path] :
                [binary.deletingLastPathComponent().path] + LocalAgent.searchPaths()
            guard let match = bins.map({$0 + "/node"}).first(where:FileManager.default.isExecutableFile(atPath:)) else {
                throw ToolFailure(String(localized:"Install Node.js 22.12 or later first."))
            }
            node = URL(fileURLWithPath:match).resolvingSymlinksInPath().path
        }
        var server = kind.preset()
        server.endpoint = path
        server.desktop = try Self(scope:scope,digest:fingerprint(path),node:node,nodeDigest:node.map(fingerprint))
        return server
    }

    func launch(_ server:MCPServer) throws -> AgentPipe {
        guard try Self.fingerprint(server.endpoint) == digest,
              try node.map(Self.fingerprint) == nodeDigest else {
            throw ToolFailure(String(localized:"Local program changed. Remove and reconnect the plugin."))
        }
        return try AgentPipe(binary:URL(fileURLWithPath:node ?? server.endpoint),
            arguments:node == nil ? ["mcp","--legacy-mcp","--text-only","--direct"] : [server.endpoint],
            directory:FileManager.default.temporaryDirectory,name:"MCP")
    }

    // Only expose tools whose entire argument surface we can constrain.
    static func tools(_ kind:PluginKind) -> [MCPTool] {
        func spec(_ name:String,_ hint:String,_ fields:[String:String],_ required:[String]) -> MCPTool {
            var properties = fields.mapValues { ["type":$0] }
            if kind == .commander { properties["project"] = ["type":"string","description":"Exact ~/… folder if no project attached. Ask if unclear."] }
            let schema:AgentObject = ["type":"object","properties":properties,"required":required,"additionalProperties":false]
            return MCPTool(name:name,hint:hint,schema:try! MCPClient.json(schema),readOnly:false,
                           repeatableObservation:["list_windows","get_window_state","list_directory","read_file"].contains(name))
        }
        if kind == .cua {
            return [
                spec("list_windows","List windows by exact running app name or bundle ID. Supply app to switch targets.",["app":"string"],[]),
                spec("launch_app","Open an installed app by exact name or bundle ID, then list its windows.",["app":"string"],["app"]),
                spec("get_window_state","Read accessibility tree only. Use an exact window ID.",["window_id":"integer"],["window_id"]),
                spec("click","Click once. After any action call get_window_state for fresh tokens before another action.",["window_id":"integer","element_token":"string"],["window_id","element_token"]),
                spec("set_value","Replace a field from the last window tree.",["window_id":"integer","element_token":"string","value":"string"],["window_id","element_token","value"])
            ]
        }
        guard kind == .commander else { return [] }
        return [
            spec("list_directory","List one project directory. Use . for root.",["path":"string"],["path"]),
            spec("read_file","Read up to 250 lines. Use project-relative paths.",["path":"string","offset":"integer","length":"integer"],["path"]),
            spec("edit_block","Replace one exact match in a project file.",["file_path":"string","old_string":"string","new_string":"string"],["file_path","old_string","new_string"])
        ]
    }

    func fileArguments(_ name:String, _ args:AgentObject) throws -> AgentObject {
        let invalid = ToolFailure(String(localized:"Use an existing file or folder inside the selected project."))
        let key = name == "edit_block" ? "file_path" : "path"
        guard !scope.isEmpty, let path = args[key] as? String, !path.isEmpty, !path.hasPrefix("/"),
              !path.contains("\0"), !path.contains("\\"), path.split(separator:"/").allSatisfy({ $0 == "." || FolderSource.permitted(String($0)) }) else { throw invalid }
        let url = URL(fileURLWithPath:scope,isDirectory:true).appendingPathComponent(path).standardizedFileURL
        let full = url.path
        guard (full == scope || full.hasPrefix(scope + "/")), url.resolvingSymlinksInPath().path == full else { throw invalid }
        let attrs = try FileManager.default.attributesOfItem(atPath:full)
        if name == "list_directory", attrs[.type] as? FileAttributeType == .typeDirectory, args.count == 1 {
            return ["path":full,"depth":1]
        }
        guard attrs[.type] as? FileAttributeType == .typeRegular, attrs[.referenceCount] as? Int == 1 else { throw invalid }
        if name == "read_file", Set(args.keys).isSubset(of:["path","offset","length"]),
           let offset = (args["offset"] ?? 0) as? Int, offset >= 0,
           let length = (args["length"] ?? 120) as? Int, (1...250).contains(length) {
            return ["path":full,"offset":offset,"length":length,"isUrl":false]
        }
        if name == "edit_block", args.count == 3, let before = args["old_string"] as? String,
           !before.isEmpty, let after = args["new_string"] as? String {
            return ["file_path":full,"old_string":before,"new_string":after,"expected_replacements":1]
        }
        throw invalid
    }

    // A lookup may propose a follow-up only when the app has exactly one
    // visible normal window. Never send other window metadata to the reviewer.
    @MainActor func singleWindow(_ args:AgentObject) -> UInt32? {
        guard let checked = try? windowArguments("list_windows",args), let pid = checked["pid"] as? Int32,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],0) as? [AgentObject] else { return nil }
        var candidate: UInt32?
        for row in windows where row[kCGWindowOwnerPID as String] as? Int32 == pid &&
            row[kCGWindowLayer as String] as? Int == 0 {
            guard candidate == nil, let id = row[kCGWindowNumber as String] as? UInt32 else { return nil }
            candidate = id
        }
        return candidate
    }

    @MainActor func windowIdentity(_ args:AgentObject) -> String? {
        guard let checked = try? windowArguments("get_window_state",args),
              let pid = checked["pid"] as? Int32, let id = checked["window_id"] as? UInt32,
              let app = NSRunningApplication(processIdentifier:pid), let start = app.launchDate,
              let rows = CGWindowListCopyWindowInfo([.optionIncludingWindow],id) as? [AgentObject],
              let row = rows.first, row[kCGWindowOwnerPID as String] as? Int32 == pid,
              row[kCGWindowIsOnscreen as String] as? Bool == true else { return nil }
        let title = row[kCGWindowName as String] as? String ?? ""
        return "\(scope):\(pid):\(start.timeIntervalSince1970):\(id):\(title.hashValue)"
    }

    @MainActor func windowArguments(_ name:String,_ args:AgentObject) throws -> AgentObject {
        let invalid = ToolFailure(String(localized:"Open the selected app and inspect its window again."))
        let apps = NSWorkspace.shared.runningApplications.filter { $0.bundleURL?.resolvingSymlinksInPath().path == scope }
        guard apps.count == 1, let pid = apps.first?.processIdentifier, pid > 0, pid != ProcessInfo.processInfo.processIdentifier else { throw invalid }
        if name == "list_windows", args.isEmpty || (args.count == 1 && args["app"] is String) { return ["pid":pid] }
        guard let id = args["window_id"] as? UInt32, id > 0,
              let info = CGWindowListCopyWindowInfo([.optionIncludingWindow],id) as? [AgentObject],
              info.first?[kCGWindowOwnerPID as String] as? Int32 == pid else { throw invalid }
        if name == "get_window_state", args.count == 1 {
            return ["pid":pid,"window_id":id,"include_screenshot":false,"tree_format":"elements","max_elements":250]
        }
        guard let token = args["element_token"] as? String, !token.isEmpty else { throw invalid }
        var call:AgentObject = ["pid":pid,"element_token":token]
        if name == "click", args.count == 2 { return call }
        if name == "set_value", args.count == 3, let value = args["value"] as? String {
            call["value"] = value
            return call
        }
        throw invalid
    }
}

// A Cua token embeds its target. Never pass an arbitrary token or mix it with
// window coordinates. Consume our binding even on a failed mutation.
struct WindowSnapshot {
    let id: String
    let pid: Int32
    let window: UInt32

    private var labels = [String:String]()
    private var tokens = Set<String>()
    func label(_ token:String) -> String? { labels[token] }

    init?(_ scoped:AgentObject, _ response:AgentObject) {
        guard let pid = scoped["pid"] as? Int32, let window = scoped["window_id"] as? UInt32,
              response["isError"] as? Bool != true else { return nil }
        let text = (response["content"] as? [AgentObject])?.first?["text"] as? String ?? ""
        let body = (response["structuredContent"] as? AgentObject) ??
            (try? JSONSerialization.jsonObject(with:Data(text.utf8)) as? AgentObject)
        if let owner = body?["pid"] as? Int32, owner != pid { return nil }
        if let target = body?["window_id"] as? UInt32, target != window { return nil }
        if let snapshot = body?["snapshot_id"] as? String {
            id = snapshot
        } else if let match = text.prefix(512).firstMatch(of:#/\bsnapshot_id[:= ]+([a-zA-Z0-9_-]+)/#) {
            id = String(match.1)
        } else { return nil }
        guard !id.isEmpty, id.count < 100 else { return nil }
        self.pid = pid
        self.window = window
        // Keep only small role/label pairs, never the complete accessibility tree.
        for element in ((body?["elements"] as? [AgentObject]) ?? []).prefix(500) {
            let token = element["element_token"] as? String ?? (element["index"] as? Int).map { id + ":" + String($0) }
            guard let token, token.hasPrefix(id + ":"),
                  token.utf8.count < 120 else { continue }
            tokens.insert(token)
            guard let title = (element["label"] ?? element["title"] ?? element["name"]) as? String,
                  !title.isEmpty, title.utf8.count < 240 else { continue }
            labels[token] = String((element["role"] as? String ?? "").prefix(48)) + " " + title
        }
    }

    func matches(_ args:AgentObject, _ target:UInt32?) -> Bool {
        guard target == window, args["pid"] as? Int32 == pid, let token = args["element_token"] as? String,
              token.hasPrefix(id + ":") else { return false }
        return tokens.contains(token) && UInt32(token.dropFirst(id.count + 1)) != nil
    }
}

// State belongs to one connection. It is never shared across approvals.
struct DesktopState {
    fileprivate var snapshot: WindowSnapshot?
    fileprivate var scopedDesktop: DesktopPlugin?
    fileprivate var projectRoot: FolderSource?
}

extension MCPClient {
    @MainActor func prepareDesktop(_ name:String, _ args:Object, materials:[Material]) throws -> String? {
        if server.plugin == .commander, let project = args["project"] {
            guard server.desktop?.scope.isEmpty == true, pluginState.desktop.scopedDesktop == nil else {
                throw ToolFailure("Use relative paths in the existing project.")
            }
            let path = try RequestedFolder.path(project)
            let access = name == "edit_block" ? String(localized:"Edit a file in this folder") : String(localized:"Read from this folder")
            return access + "\n" + path
        }
        if server.plugin == .cua, name == "click" || name == "set_value" {
            guard let token = args["element_token"] as? String, let snapshot = pluginState.desktop.snapshot,
                  snapshot.matches(["pid":snapshot.pid,"element_token":token],args["window_id"] as? UInt32) else {
                throw ToolFailure("Stale target. Call get_window_state again and use a fresh element token.")
            }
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
                    desktop.scope = pluginState.desktop.scopedDesktop?.scope ?? desktop.scope
                } else { throw ToolFailure("Specify only the app name or bundle ID.") }
                pluginState.desktop.snapshot = nil
            } else {
                desktop.scope = pluginState.desktop.scopedDesktop?.scope ?? desktop.scope
            }
            guard !desktop.scope.isEmpty, try desktop.permits(URL(fileURLWithPath:desktop.scope)) else {
                throw ToolFailure("Use list_windows with an app name or bundle ID first. Check access in Plugins.")
            }
        } else {
            guard pluginState.desktop.scopedDesktop == nil else { return }
            if !desktop.scope.isEmpty {
                pluginState.desktop.projectRoot = try FolderSource(URL(fileURLWithPath:desktop.scope))
                pluginState.desktop.scopedDesktop = desktop
                return
            }
            let projects = materials.filter { $0.directory != nil }
            if projects.count == 1, let project = projects.first, let url = project.directory {
                guard project.folder?.matches(url) == true else { throw ToolFailure("Project changed.") }
                desktop.scope = try DesktopPlugin.scopePath(kind,url)
            } else {
                throw ToolFailure("Provide the project folder in project or ask the user which folder in chat.")
            }
            pluginState.desktop.projectRoot = try FolderSource(URL(fileURLWithPath:desktop.scope))
        }
        pluginState.desktop.scopedDesktop = desktop
    }

    func desktopTarget(_ arguments:Object) -> String? {
        if let desktop = pluginState.desktop.scopedDesktop ?? server.desktop {
            let name = (desktop.scope as NSString).lastPathComponent
            guard let token = arguments["element_token"] as? String else { return name }
            guard let label = pluginState.desktop.snapshot?.label(token) else { return nil }
            return name + " · " + label
        }
        return ""
    }
    // Only host adapters can propose additional exact operations. No remote
    // schema, tool name or read-only hint alone can opt a server in.
    @MainActor func relatedRead(_ tool:MCPTool,_ arguments:Object) -> (MCPTool,Object)? {
        guard server.plugin == .cua, tool.name == "list_windows",
              let desktop = pluginState.desktop.scopedDesktop ?? server.desktop,
              let id = desktop.singleWindow(arguments),
              let read = tools.first(where:{ $0.name == "get_window_state" }) else { return nil }
        return (read,["window_id":id])
    }

    @MainActor func desktopObservation(_ tool:MCPTool,_ arguments:Object) -> String? {
        switch server.plugin {
        case .cua:
            guard tool.name == "get_window_state" else { return nil }
            return (pluginState.desktop.scopedDesktop ?? server.desktop)?.windowIdentity(arguments)
        case .commander:
            guard tool.name == "read_file", let desktop = pluginState.desktop.scopedDesktop ?? server.desktop,
                  let checked = try? desktop.fileArguments(tool.name,arguments),
                  let path = checked["path"] as? String,
                  let attrs = try? FileManager.default.attributesOfItem(atPath:path),
                  let device = attrs[.systemNumber], let file = attrs[.systemFileNumber],
                  let modified = attrs[.modificationDate] as? Date, let size = attrs[.size] else { return nil }
            return "\(path):\(device):\(file):\(modified.timeIntervalSince1970):\(size)"
        default: return nil
        }
    }

    func performDesktopAction(_ name:String, _ args:Object,
        connectIfNeeded: (() async throws -> AgentPipe) async throws -> Void,
        send: (Object) async throws -> Object) async throws -> Object {
        guard var desktop = pluginState.desktop.scopedDesktop ?? server.desktop else { throw ToolFailure("Missing desktop scope.") }
        var args = args
        if server.plugin == .commander, let project = args.removeValue(forKey:"project") {
            guard desktop.scope.isEmpty else { throw ToolFailure("Project already bound.") }
            desktop.scope = try RequestedFolder.open(RequestedFolder.path(project)).path
        }
        guard !desktop.scope.isEmpty else { throw ToolFailure("Missing desktop scope.") }
        if server.plugin == .cua {
            try await desktop.validateApp(name,args:args)
            if name == "launch_app" { return try await desktop.launchApp() }
        }
        try await connectIfNeeded {
            if server.deferredDriver {
                let linked = try await PluginProvisioner.shared.resolve(.cua)
                try Task.checkCancellation()
                try await desktop.validateApp(name,args:args)
                guard let driver = linked.desktop else { throw ToolFailure("Missing driver.") }
                return try driver.launch(linked)
            }
            return try desktop.launch(server)
        }
        if let projectRoot = pluginState.desktop.projectRoot, !projectRoot.matches(URL(fileURLWithPath:desktop.scope)) {
            throw ToolFailure("Project changed.")
        }
        let scoped = server.plugin == .cua ? try await desktop.windowArguments(name,args) : try desktop.fileArguments(name,args)
        if server.plugin == .cua {
            if name == "click" || name == "set_value" {
                guard pluginState.desktop.snapshot?.matches(scoped, args["window_id"] as? UInt32) == true else {
                    throw ToolFailure(String(localized:"Open the selected app and inspect its window again."))
                }
            }
            pluginState.desktop.snapshot = nil
        }
        let result = try await send(["name":name,"arguments":scoped])
        if name == "get_window_state" {
            pluginState.desktop.snapshot = WindowSnapshot(scoped, result)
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
    }
}

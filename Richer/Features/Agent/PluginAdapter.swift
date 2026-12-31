import Foundation

extension MCPServer {
    // Static schemas only. Expanding this catalog never starts a program,
    // requests credentials or contacts a remote service.
    var localCatalog: [MCPTool]? {
        switch plugin {
        case .richer: ResourceAccess.catalog(resourceAccess ?? []) + (resourceAccess?.contains(.schedules) == true ? Schedule.tools : [])
        case .captions where resourceAccess?.isEmpty == true:
            PluginKind.captionControls
        case .capture, .captions, .dictionary: plugin?.nativeCatalog
        case .shell: shellAccess.catalog
        case .browser: BrowserTurn.tools
        case .shortcut: [ShortcutChoice.tool]
        case .cua: DesktopPlugin.tools(.cua)
        case .commander: DesktopPlugin.tools(.commander)
        default: nil
        }
    }
    var approvalSource: String { plugin?.inProcess == true || plugin == .shell || deferredDriver ? displayName : endpoint }
    var shellAccess: LocalShell.Access { localAccess ?? .commands }

    func adaptCatalog(_ discovered:[MCPTool]) -> [MCPTool] {
        if plugin == .web { return discovered.filter { PluginKind.webNames.contains($0.name) } }
        var catalog = discovered
        RunIDAdapter.bind(&catalog)
        return catalog
    }
}

// Per connection. No plugin process or filesystem handle until actually needed.
struct PluginState {
    fileprivate var shell = LocalShell.Session()
    fileprivate var browser: BrowserTurn?
    fileprivate var snapshot: WindowSnapshot?
    fileprivate var scopedDesktop: DesktopPlugin?
    fileprivate var projectRoot: FolderSource?
}

extension MCPClient {
    func outputFolder(_ tool:MCPTool,_ args:Object) -> URL? {
        guard server.plugin == .shell, let action = try? LocalShell.Action(tool.name,args),
              action.write, action.folder == nil, action.workspace != true else { return nil }
        return pluginState.shell.temporaryOutput
    }

    @MainActor func reviewTool(_ tool:MCPTool, _ args:Object) -> MCPTool {
        if server.plugin == .shell { return pluginState.shell.reviewTool(tool,args) }
        if server.plugin == .commander, args["project"] != nil {
            var scoped = tool
            scoped.requiresConfirmation = true
            return scoped
        }
        return tool
    }

    // Resolve local references before the common review, never from model-supplied paths.
    @MainActor func prepareAction(_ name:String, _ args:Object, materials:[Material] = []) throws -> String? {
        if server.plugin?.inProcess == true {
            preparedNative = nil
            guard let host else { throw ToolFailure("Native plugin unavailable.") }
            if server.plugin == .richer, name.hasPrefix("schedule_") {
                let action = try host.schedules.prepare(host,server,callerID,name,args)
                preparedNative = action
                return action.target
            }
            let action = try server.plugin == .richer
                ? ResourceReader.prepare(host,server,callerID,name,args,materials)
                : NativeAction.prepare(host,server,name,args,materials)
            preparedNative = action
            return action.target
        }
        if server.plugin == .shell {
            return try pluginState.shell.prepare(name,args,materials:materials)
        }
        if server.plugin == .commander, let project = args["project"] {
            guard server.desktop?.scope.isEmpty == true, pluginState.scopedDesktop == nil else {
                throw ToolFailure("Use relative paths in the existing project.")
            }
            let path = try RequestedFolder.path(project)
            let access = name == "edit_block" ? String(localized:"Edit a file in this folder") : String(localized:"Read from this folder")
            return access + "\n" + path
        }
        if server.plugin == .cua, name == "click" || name == "set_value" {
            guard let token = args["element_token"] as? String, let snapshot = pluginState.snapshot,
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
                    desktop.scope = pluginState.scopedDesktop?.scope ?? desktop.scope
                } else { throw ToolFailure("Specify only the app name or bundle ID.") }
                pluginState.snapshot = nil
            } else {
                desktop.scope = pluginState.scopedDesktop?.scope ?? desktop.scope
            }
            guard !desktop.scope.isEmpty, try desktop.permits(URL(fileURLWithPath:desktop.scope)) else {
                throw ToolFailure("Use list_windows with an app name or bundle ID first. Check access in Plugins.")
            }
        } else {
            guard pluginState.scopedDesktop == nil else { return }
            if !desktop.scope.isEmpty {
                pluginState.projectRoot = try FolderSource(URL(fileURLWithPath:desktop.scope))
                pluginState.scopedDesktop = desktop
                return
            }
            let projects = materials.filter { $0.directory != nil }
            if projects.count == 1, let project = projects.first, let url = project.directory {
                guard project.folder?.matches(url) == true else { throw ToolFailure("Project changed.") }
                desktop.scope = try DesktopPlugin.scopePath(kind,url)
            } else {
                throw ToolFailure("Provide the project folder in project or ask the user which folder in chat.")
            }
            pluginState.projectRoot = try FolderSource(URL(fileURLWithPath:desktop.scope))
        }
        pluginState.scopedDesktop = desktop
    }

    // Each adapter resolves opaque references locally. Unknown controls require manual review.
    func reviewTarget(_ arguments:Object) -> String? {
        if let browser = pluginState.browser {
            if let url = arguments["url"] as? String { return url }
            guard let ref = arguments["ref"] as? String else { return browser.host }
            guard let label = browser.target(ref), label.contains(" ") else { return nil }
            return browser.host + " · " + label
        }
        if let desktop = pluginState.scopedDesktop ?? server.desktop {
            let name = (desktop.scope as NSString).lastPathComponent
            guard let token = arguments["element_token"] as? String else { return name }
            guard let label = pluginState.snapshot?.label(token) else { return nil }
            return name + " · " + label
        }
        return ""
    }
    // Only host adapters can propose additional exact operations. No remote
    // schema, tool name or read-only hint alone can opt a server in.
    @MainActor func relatedRead(_ tool:MCPTool,_ arguments:Object) -> (MCPTool,Object)? {
        guard server.plugin == .cua, tool.name == "list_windows",
              let desktop = pluginState.scopedDesktop ?? server.desktop,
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
            guard arguments.isEmpty, let browser = pluginState.browser else { return nil }
            return await browser.pageIdentity()
        case .cua:
            guard tool.name == "get_window_state" else { return nil }
            return (pluginState.scopedDesktop ?? server.desktop)?.windowIdentity(arguments)
        case .commander:
            guard tool.name == "read_file", let desktop = pluginState.scopedDesktop ?? server.desktop,
                  let checked = try? desktop.fileArguments(tool.name,arguments),
                  let path = checked["path"] as? String,
                  let attrs = try? FileManager.default.attributesOfItem(atPath:path),
                  let device = attrs[.systemNumber], let file = attrs[.systemFileNumber],
                  let modified = attrs[.modificationDate] as? Date, let size = attrs[.size] else { return nil }
            return "\(path):\(device):\(file):\(modified.timeIntervalSince1970):\(size)"
        default: return nil
        }
    }

    @MainActor func executeApproved(_ name:String, arguments:String) async throws -> (Object, Data?, ChatSession.Sources?) {
        if server.plugin?.inProcess == true {
            let value = try await performNative(name,Self.arguments(arguments))
            return (["content":[["type":"text","text":value.text]]],value.jpeg,value.sources)
        }
        return (try await begin(name,arguments:arguments),nil,nil)
    }

    func performPluginAction(_ name:String, _ args:Object,
        connectIfNeeded: (() async throws -> AgentPipe) async throws -> Void,
        send: (Object) async throws -> Object) async throws -> Object? {
        switch server.plugin {
        case .capture, .captions, .dictionary, .richer:
            throw ToolFailure("This plugin requires an approved call.")
        case .shell:
            let result = try await pluginState.shell.run(name,args)
            return ["content":[["type":"text","text":result]]]
        case .browser:
            if name == "open_in_chrome" {
                let receipt = try await BrowserTurn.openInChrome(args)
                return ["content":[["type":"text","text":receipt]]]
            }
            if pluginState.browser == nil, name == "inspect_page", let url = args["url"] as? String {
                let host = try PluginKind.publicHost(url)
                if !FileManager.default.isExecutableFile(atPath:BrowserPackage.binary.path) {
                    _ = try await PluginProvisioner.shared.resolve(.browser)
                }
                try Task.checkCancellation()
                pluginState.browser = try BrowserTurn(host:host)
            }
            guard let browser = pluginState.browser else { throw ToolFailure("Open the public page first.") }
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
            guard var desktop = pluginState.scopedDesktop ?? server.desktop else { throw ToolFailure("Missing desktop scope.") }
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
            if let projectRoot = pluginState.projectRoot, !projectRoot.matches(URL(fileURLWithPath:desktop.scope)) {
                throw ToolFailure("Project changed.")
            }
            let scoped = server.plugin == .cua ? try await desktop.windowArguments(name,args) : try desktop.fileArguments(name,args)
            if server.plugin == .cua {
                if name == "click" || name == "set_value" {
                    guard pluginState.snapshot?.matches(scoped, args["window_id"] as? UInt32) == true else {
                        throw ToolFailure(String(localized:"Open the selected app and inspect its window again."))
                    }
                }
                pluginState.snapshot = nil
            }
            let result = try await send(["name":name,"arguments":scoped])
            if name == "get_window_state" {
                pluginState.snapshot = WindowSnapshot(scoped, result)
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
        return nil
    }

    func pluginResult(_ name:String, _ reply:Object) -> Object {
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
}

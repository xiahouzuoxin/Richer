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
        if let profile = plugin?.profile { return profile.catalog(discovered) }
        var catalog = discovered
        RunIDAdapter.bind(&catalog)
        return catalog
    }
}

// Per connection. No plugin process or filesystem handle until actually needed.
struct PluginState {
    fileprivate var shell = LocalShell.Session()
    var browser: BrowserTurn?
    var desktop = DesktopState()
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
        if server.plugin?.isDesktop == true {
            return try prepareDesktop(name,args,materials:materials)
        }
        return reviewTarget(args)
    }

    // Each adapter resolves opaque references locally. Unknown controls require manual review.
    func reviewTarget(_ arguments:Object) -> String? {
        if let browser = pluginState.browser {
            if let url = arguments["url"] as? String { return url }
            guard let ref = arguments["ref"] as? String else { return browser.host }
            guard let label = browser.target(ref), label.contains(" ") else { return nil }
            return browser.host + " · " + label
        }
        return desktopTarget(arguments)
    }

    // Only locally constrained observations can request a grant.
    // Server annotations never create this capability.
    @MainActor func observationScope(_ tool:MCPTool,_ arguments:Object) async -> String? {
        guard tool.repeatableObservation else { return nil }
        switch server.plugin {
        case .browser:
            guard arguments.isEmpty, let browser = pluginState.browser else { return nil }
            return await browser.pageIdentity()
        case .cua, .commander: return desktopObservation(tool,arguments)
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
        let result: String
        switch server.plugin?.definition.source {
        case .native:
            throw ToolFailure("This plugin requires an approved call.")
        case .shell:
            result = try await pluginState.shell.run(name,args)
        case .browser:
            result = try await performBrowserAction(name,args)
        case .shortcut:
            result = try await ShortcutChoice.run(server,text:args["text"] as? String ?? "")
        case .remote(let profile): try profile.validate(name,args); return nil
        case .desktop:
            return try await performDesktopAction(name,args,connectIfNeeded:connectIfNeeded,send:send)
        case nil: return nil
        }
        return ["content":[["type":"text","text":result]]]
    }
}

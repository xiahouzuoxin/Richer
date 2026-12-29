import AppKit
import CryptoKit

/// Explicitly linked local software. No package manager, shell, or startup probes.
struct DesktopPlugin: Codable, Equatable {
    let scope: String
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

    static func link(_ kind:PluginKind, binary:URL, target:URL) async throws -> MCPServer {
        let commander = kind == .commander
        guard kind.isDesktop, binary.lastPathComponent == (commander ? "desktop-commander" : "cua-driver") else {
            throw ToolFailure(String(localized:"Select the installed executable."))
        }
        let scope = target.resolvingSymlinksInPath().path
        guard commander ? (scope != "/" && scope != NSHomeDirectory()) : target.pathExtension == "app" else {
            throw ToolFailure(String(localized:"Choose one app or a project folder."))
        }
        let path = binary.resolvingSymlinksInPath().path
        var node: String?
        if commander {
            let bins = [binary.deletingLastPathComponent().path, "/opt/homebrew/bin", "/usr/local/bin"]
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
            arguments:node == nil ? ["mcp","--legacy-mcp"] : [server.endpoint],
            directory:FileManager.default.temporaryDirectory,name:"MCP")
    }

    // Only expose tools whose entire argument surface we can constrain.
    static func tools(_ kind:PluginKind) -> [MCPTool] {
        func spec(_ name:String,_ hint:String,_ fields:[String:String],_ required:[String]) -> MCPTool {
            let properties = fields.mapValues { ["type":$0] }
            let schema:AgentObject = ["type":"object","properties":properties,"required":required,"additionalProperties":false]
            return MCPTool(name:name,hint:hint,schema:try! MCPClient.json(schema),readOnly:false)
        }
        if kind == .cua {
            return [
                spec("list_windows","List windows of the configured running app.",[:],[]),
                spec("get_window_state","Read accessibility tree only. Use an exact window ID.",["window_id":"integer"],["window_id"]),
                spec("click","Click a token from the last window tree.",["window_id":"integer","element_token":"string"],["window_id","element_token"]),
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
        guard let path = args[key] as? String, !path.isEmpty, !path.hasPrefix("/"),
              !path.contains("\0"), !path.contains("\\"), !path.split(separator:"/").contains("..") else { throw invalid }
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

    @MainActor func windowArguments(_ name:String,_ args:AgentObject) throws -> AgentObject {
        let invalid = ToolFailure(String(localized:"Open the selected app and inspect its window again."))
        let apps = NSWorkspace.shared.runningApplications.filter { $0.bundleURL?.resolvingSymlinksInPath().path == scope }
        guard apps.count == 1, let pid = apps.first?.processIdentifier, pid > 0, pid != ProcessInfo.processInfo.processIdentifier else { throw invalid }
        if name == "list_windows", args.isEmpty { return ["pid":pid] }
        guard let id = args["window_id"] as? UInt32, id > 0,
              let info = CGWindowListCopyWindowInfo([.optionIncludingWindow],id) as? [AgentObject],
              info.first?[kCGWindowOwnerPID as String] as? Int32 == pid else { throw invalid }
        if name == "get_window_state", args.count == 1 {
            return ["pid":pid,"window_id":id,"include_screenshot":false]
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

    init?(_ scoped:AgentObject, _ response:AgentObject) {
        guard let pid = scoped["pid"] as? Int32, let window = scoped["window_id"] as? UInt32,
              let text = try? MCPClient.content(response) else { return nil }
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
    }

    func matches(_ args:AgentObject, _ target:UInt32?) -> Bool {
        guard target == window, args["pid"] as? Int32 == pid, let token = args["element_token"] as? String,
              token.hasPrefix(id + ":") else { return false }
        return UInt32(token.dropFirst(id.count + 1)) != nil
    }
}

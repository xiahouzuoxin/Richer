import Foundation

extension LocalShell {
    enum Access:String, Codable, CaseIterable {
        case all, commands, documents
        var title:String {
            switch self {
            case .all: String(localized:"Commands and documents")
            case .commands: String(localized:"Commands only")
            case .documents: String(localized:"Documents only")
            }
        }
        var hint:String {
            switch self {
            case .all: "Query system status, find files, read documents (PDF, Office, OCR) and run sandboxed commands."
            case .commands: "Query system status, find files and run sandboxed commands."
            case .documents: "Read local documents (PDF, Office, OCR) by path."
            }
        }
        var catalog:[MCPTool] {
            switch self {
            case .all: LocalShell.catalog
            case .commands: LocalShell.tools
            case .documents: [Documents.tool]
            }
        }
    }
    private static let catalog = tools + [Documents.tool]

    // Keep the command plugin's UUID and approval policy when both existed.
    // A legacy installation never gains a capability it didn't have enabled.
    static func migrate(in defaults:UserDefaults) {
        guard let data = defaults.data(forKey:MCPServer.key),
              var rows = try? JSONSerialization.jsonObject(with:data) as? [AgentObject] else { return }
        let local = rows.indices.filter { ["fileSearch","shell"].contains(rows[$0]["plugin"] as? String ?? "") }
        guard !local.isEmpty, !local.contains(where:{ rows[$0]["localAccess"] != nil }) else { return }
        let shell = local.first { rows[$0]["plugin"] as? String == "shell" }
        let docs = local.first { rows[$0]["plugin"] as? String == "fileSearch" }
        guard local.count == (shell == nil ? 0 : 1) + (docs == nil ? 0 : 1),
              let keep = shell ?? docs else { return }
        for i in local {
            let row = rows[i]
            let valid = i == shell ? [binary] : ["native:documents","/usr/bin/mdfind"]
            guard valid.contains(row["endpoint"] as? String ?? ""), row["local"] as? Bool == true,
                  row["arguments"] as? String == "", row["hasToken"] as? Bool == false,
                  row["oauth"] as? Bool != true, row["desktop"] == nil else { return }
        }
        let enabled = local.filter { rows[$0]["disabled"] as? Bool != true }
        let scope = enabled.isEmpty ? local : enabled
        let access:Access = scope.count == 2 ? .all : scope.first == shell ? .commands : .documents
        rows[keep]["plugin"] = "shell"
        rows[keep]["name"] = PluginKind.shell.title
        rows[keep]["endpoint"] = binary
        rows[keep]["localAccess"] = access.rawValue
        rows[keep]["disabled"] = enabled.isEmpty
        // The old document plugin forced confirmation. Unscoped paths still do.
        if shell == nil { rows[keep].removeValue(forKey:"trustReadOnly") }
        if let docs, docs != keep { rows.remove(at:docs) }
        guard let updated = try? JSONSerialization.data(withJSONObject:rows),
              (try? JSONDecoder().decode([MCPServer].self,from:updated)) != nil,
              defaults.data(forKey:MCPServer.key) == data else { return }
        defaults.set(updated,forKey:MCPServer.key)
    }

    struct Session {
        private var workspace:LocalShell?
        private var scratch:LocalShell?
        var temporaryOutput:URL? { scratch?.directory }

        func reviewTool(_ tool:MCPTool, _ args:AgentObject) -> MCPTool {
            guard let action = try? Action(tool.name,args) else { return tool }
            var resolved = tool
            if action.folder != nil || action.workspace == true || (!action.write && action.workspace == nil && workspace != nil) {
                resolved.requiresConfirmation = action.write || action.folder != nil
                resolved.hint = action.write ? "Read and write in the named folder. No network." :
                    "Read-only Bash in one attached or user-chosen folder. Use find, grep, git, Python etc. No network. Use pwd for absolute paths. 30s, bounded output."
            } else {
                resolved.requiresConfirmation = false
                resolved.hint = action.write ? "Bash in a private temporary directory. No user folder or network." : "Read-only Bash. No user folder or network."
            }
            return resolved
        }

        @MainActor mutating func prepare(_ name:String,_ args:AgentObject,materials:[Material]) throws -> String? {
            if name == Documents.tool.name {
                if workspace == nil && materials.contains(where:{ $0.directory != nil }) {
                    workspace = try LocalShell.attached(materials)
                }
                _ = try documents(args)
                guard let workspace else { return nil }
                return String(localized:"Read documents and share text with the model") + " · " + workspace.directory.path
            }
            let action = try Action(name,args)
            if let path = action.folder {
                let access = action.write ? String(localized:"Read and write · No network") : String(localized:"Read only · No network")
                return access + "\n" + path
            }
            if action.workspace == true || (!action.write && action.workspace == nil &&
                (workspace != nil || materials.contains(where:{ $0.directory != nil }))) {
                let selected = try workspace ?? LocalShell.attached(materials)
                workspace = selected
                return try selected.target(action)
            }
            if action.write && scratch == nil { scratch = try LocalShell.scratch() }
            try scratch?.verify()
            return action.write ? String(localized:"Temporary files only · No user folder or network") :
                String(localized:"System only · Read only · No network · No user folder")
        }

        private func documents(_ args:AgentObject) throws -> Documents {
            guard let workspace else { return try Documents(args) }
            try workspace.verify()
            return try Documents(args,root:workspace.directory,scoped:true)
        }

        func run(_ name:String,_ args:AgentObject) async throws -> String {
            if name == Documents.tool.name {
                let text = try await documents(args).run()
                try workspace?.verify()
                return text
            }
            let action = try Action(name,args)
            if let path = action.folder {
                let shell = try LocalShell(RequestedFolder.open(path))
                guard shell.directory.path == path else { throw ToolFailure("Folder changed.") }
                return try await shell.run(action)
            }
            if action.workspace == true || (!action.write && action.workspace == nil && workspace != nil) {
                guard let workspace else { throw ToolFailure("No attached folder.") }
                return try await workspace.run(action)
            }
            if let scratch {
                return "[Temporary folder: \(scratch.directory.path)]\n" + (try await scratch.run(action,temporary:true))
            }
            guard !action.write else { throw ToolFailure("Temporary folder not prepared.") }
            let path = "/private/var/empty"
            let shell = try LocalShell(URL(fileURLWithPath:path,isDirectory:true))
            guard shell.directory.path == path else { throw ToolFailure("Unavailable system sandbox.") }
            return "[No user folder. Use folder for a specific path.]\n" + (try await shell.run(action))
        }
    }
}

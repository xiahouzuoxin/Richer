import AppKit

/// Open an interactive CLI in Terminal without Apple Events or interpolating drafts.
enum AgentTerminal {
    static func quote(_ value:String) -> String {
        "'" + value.replacingOccurrences(of:"'",with:"'\\''") + "'"
    }

    @MainActor static func open(_ engine:AgentEngine,session:TaskSession,command:String) throws {
        guard let binary = engine.local?.find(in:LocalAgent.searchPaths(),apps:[]) else {
            throw TaskIssue(String(localized:"CLI unavailable"))
        }
        let resume = session.temporary ? nil : session.requestChat.checkpoint(engine)
        let context = try CLIExecution(engine:engine,session:session,resume:resume)
        let directory = context.directory
        if let folder = context.folder {
            guard folder.folder?.matches(directory) == true else { throw TaskIssue(String(localized:"Choose one workspace.")) }
        } else { try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true) }
        var args = [binary.path]
        if command == "/help" { args.append("--help") }
        else if engine == .codex {
            let task = try CodexExecution(session:session,resume:resume)
            args += ["-a","on-request","-s",task.write ? "workspace-write" : "read-only"]
            if session.override?.kind.engine == engine, let model = session.override?.defaultModel, !model.isEmpty { args.append("--model=" + model) }
            if command == "/resume" { args.append("resume") }
            else if context.folder == nil, let id = task.resume, UUID(uuidString:id) != nil { args += ["resume",id] }
        } else if command == "/resume" {
            args.append(engine == .claudeCode ? "--resume" : "--continue")
        } else if context.folder == nil, let id = context.resume {
            if engine == .claudeCode, UUID(uuidString:id) != nil { args += ["--resume",id] }
            if engine == .openCode, id.hasPrefix("ses_"), id.count < 128 { args += ["--session",id] }
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Richer-\(UUID()).command")
        let script = """
        #!/bin/zsh -f
        /bin/rm -f -- "$0"
        cd -- \(quote(directory.path)) || exit 1
        export PATH=\(quote(binary.deletingLastPathComponent().path + ":/opt/homebrew/bin:/usr/local/bin")):"$PATH"
        exec \(args.map(quote).joined(separator:" "))
        """
        try Data(script.utf8).write(to:file,options:.withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:file.path)
        let terminal = URL(fileURLWithPath:"/System/Applications/Utilities/Terminal.app")
        NSWorkspace.shared.open([file],withApplicationAt:terminal,configuration:.init()) { _,error in
            if let error {
                try? FileManager.default.removeItem(at:file)
                Task { @MainActor in session.error = error.localizedDescription }
            }
        }
    }
}

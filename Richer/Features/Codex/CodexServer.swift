import Foundation

typealias CodexObject = AgentObject

final class CodexServer: AgentPipe {
    static var executable: URL? {
        LocalAgent.codex.find(in:binaryPaths,apps:[])
    }
    private static let binaryPaths = LocalAgent.searchPaths()
    static let workspace = URL.applicationSupportDirectory.appendingPathComponent("com.zuoxin.Richer/Codex", isDirectory: true)
    private var sequence = 0
    private var queued = [CodexObject]()
    init(executable: URL? = CodexServer.executable, bridge:String? = nil) throws {
        guard let executable else { throw TaskIssue(String(localized: "Install Codex CLI and run codex login.")) }
        try FileManager.default.createDirectory(at: Self.workspace, withIntermediateDirectories: true)
        var args = ["app-server","--listen","stdio://"]
        if let bridge {
            args += ["-c",#"mcp_servers.richer_task.command="/usr/bin/nc""#,"-c",#"mcp_servers.richer_task.args=["-U","\#(bridge)"]"#]
        }
        try super.init(binary:executable,arguments:args,directory:Self.workspace,name:"Codex")
    }

    func initialize() async throws {
        _ = try await call("initialize", ["clientInfo": ["name":"richer", "title":"Richer", "version":Bundle.main.richerVersion],
                                          "capabilities":["experimentalApi":false]])
        try await send(["method":"initialized"])
    }

    func call(_ method: String, _ params: CodexObject = [:]) async throws -> CodexObject {
        sequence += 1
        try await send(["id":sequence, "method":method, "params":params])
        let deadline = ContinuousClock.now.advanced(by: .seconds(60))
        while true {
            let message = try await receive(until: deadline)
            if message["method"] != nil {
                if method == "turn/start" {
                    guard queued.count < 128 else { throw TaskIssue("Too many pending Codex events.") }
                    queued.append(message)
                } else if let id = message["id"] {
                    try await reject(id)
                }
                continue
            }
            guard message["id"] as? Int == sequence else { continue }
            if let error = message["error"] as? CodexObject {
                throw TaskIssue(String((error["message"] as? String ?? method).prefix(600)))
            }
            guard let result = message["result"] as? CodexObject else { throw TaskIssue("Invalid Codex response.") }
            return result
        }
    }

    func event() async throws -> CodexObject {
        if !queued.isEmpty { return queued.removeFirst() }
        return try await receive(until: .now.advanced(by: .seconds(300)))
    }

    func reject(_ id: Any) async throws {
        try await send(["id":id, "error":["code":-32601, "message":"Unsupported request"] as CodexObject])
    }

    func interrupt(thread: String, turn: String) {
        Task.detached { [self] in
            try? await send(["id":-1,"method":"turn/interrupt","params":["threadId":thread,"turnId":turn]])
            close()
        }
    }
}

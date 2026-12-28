import Foundation

typealias CodexObject = [String: Any]

/// One sequential consumer per subprocess. JSONL framing and pipe I/O run off the UI actor.
final class CodexServer {
    static let executable: URL? = {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["\(home)/.local/bin/codex", "/opt/homebrew/bin/codex", "/usr/local/bin/codex",
                "/Applications/Codex.app/Contents/Resources/codex"]
            .first(where: FileManager.default.isExecutableFile(atPath:)).map { URL(fileURLWithPath: $0) }
    }()
    static let workspace = URL.applicationSupportDirectory.appendingPathComponent("com.zuoxin.Richer/Codex", isDirectory: true)
    private let process = Process()
    private let input = Pipe(), output = Pipe()
    private var buffer = Data()
    private var sequence = 0
    private var queued = [CodexObject]()
    private var closed = false

    static var environment: [String:String] {
        var env = ProcessInfo.processInfo.environment.filter {
            ["HOME","USER","LOGNAME","LANG","LC_CTYPE","TMPDIR","CODEX_HOME","SSH_AUTH_SOCK"].contains($0.key)
        }
        env["PATH"] = "\(NSHomeDirectory())/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        return env
    }

    init(executable: URL? = CodexServer.executable) throws {
        guard let executable else { throw TaskIssue(String(localized: "Install Codex CLI and run codex login.")) }
        try FileManager.default.createDirectory(at: Self.workspace, withIntermediateDirectories: true)
        process.executableURL = executable
        process.arguments = ["app-server", "--listen", "stdio://"]
        process.currentDirectoryURL = Self.workspace
        process.environment = Self.environment
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let writer = input.fileHandleForWriting.fileDescriptor
        guard fcntl(writer, F_SETNOSIGPIPE, 1) == 0, fcntl(writer, F_SETFL, O_NONBLOCK) == 0,
              fcntl(output.fileHandleForReading.fileDescriptor, F_SETFL, O_NONBLOCK) == 0 else { throw TaskIssue("Codex pipes unavailable.") }
        try process.run()
    }

    deinit { close() }
    func close() {
        guard !closed else { return }
        closed = true
        try? input.fileHandleForWriting.close()
        let child = process
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1) {
            if child.isRunning { child.terminate() }
        }
    }

    func initialize() async throws {
        _ = try await call("initialize", ["clientInfo": ["name":"richer", "title":"Richer", "version":"0.4.0"],
                                          "capabilities":["experimentalApi":false]])
        try await send(["method":"initialized"])
    }

    func send(_ object: CodexObject) async throws {
        let message = try JSONSerialization.data(withJSONObject: object) + Data([10])
        var offset = 0
        let deadline = ContinuousClock.now.advanced(by: .seconds(12))
        while offset < message.count {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
            let n = message.withUnsafeBytes {
                Darwin.write(input.fileHandleForWriting.fileDescriptor, $0.baseAddress!.advanced(by: offset), message.count - offset)
            }
            if n > 0 { offset += n }
            else if errno == EAGAIN || errno == EINTR { try await Task.sleep(for: .milliseconds(10)) }
            else { throw TaskIssue("Codex stdin closed.") }
        }
    }

    private func receive(until deadline: ContinuousClock.Instant) async throws -> CodexObject {
        var chunk = [UInt8](repeating: 0, count: 32768)
        var scanned = 0
        var wait = 10
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            if let newline = buffer.dropFirst(scanned).firstIndex(of: 10) {
                let line = buffer[..<newline]
                buffer = buffer[buffer.index(after: newline)...]
                scanned = 0
                if line.isEmpty { continue }
                guard let obj = try JSONSerialization.jsonObject(with: line) as? CodexObject else { throw TaskIssue("Invalid Codex response.") }
                return obj
            }
            scanned = buffer.count
            guard scanned <= 16 * 1024 * 1024 else { throw TaskIssue("Codex event too large.") }
            let n = Darwin.read(output.fileHandleForReading.fileDescriptor, &chunk, chunk.count)
            if n > 0 {
                buffer.append(contentsOf: chunk.prefix(n))
                wait = 10
            } else if n < 0 && (errno == EAGAIN || errno == EINTR) {
                try await Task.sleep(for: .milliseconds(wait))
                wait = min(150, wait * 2)
            }
            else { throw TaskIssue(String(localized: "Codex stopped. Check the CLI installation and login.")) }
        }
        throw URLError(.timedOut)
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

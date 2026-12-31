import Foundation
import Observation

typealias AgentObject = [String: Any]

/// One sequential consumer per subprocess. JSONL framing and pipe I/O run off the UI actor.
class AgentPipe {
    private let name: String
    private let isMCP: Bool
    private let process = Process()
    private let input = Pipe(), output = Pipe()
    private var buffer = Data()
    private var chunk = [UInt8](repeating:0,count:32768)

    /// Only arm a read event when no complete message is buffered. The stream
    /// also wakes on task cancellation, even if the CLI is awaiting input.
    private func waitForIO(until deadline:ContinuousClock.Instant, writing:Bool = false) async throws {
        let (events,signal) = AsyncStream<Void>.makeStream()
        let source: DispatchSourceProtocol
        if writing {
            source = DispatchSource.makeWriteSource(fileDescriptor:input.fileHandleForWriting.fileDescriptor,queue:.global(qos:.userInitiated))
        } else {
            source = DispatchSource.makeReadSource(fileDescriptor:output.fileHandleForReading.fileDescriptor,queue:.global(qos:.userInitiated))
        }
        source.setEventHandler { signal.finish() }
        source.activate()
        let timeout = Task {
            do { try await Task.sleep(until:deadline,clock:.continuous) }
            catch { return }
            signal.finish()
        }
        defer { source.cancel(); timeout.cancel() }
        for await _ in events {}
        try Task.checkCancellation()
    }
    private var closed = false

    static var environment: [String:String] {
        var env = ProcessInfo.processInfo.environment.filter {
            ["HOME","USER","LOGNAME","LANG","LC_CTYPE","TMPDIR","CODEX_HOME","SSH_AUTH_SOCK"].contains($0.key)
        }
        env["PATH"] = "\(NSHomeDirectory())/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        return env
    }

    init(binary:URL, arguments:[String], directory:URL, name:String) throws {
        self.name = name
        isMCP = name == "MCP"
        process.executableURL = binary
        process.arguments = arguments
        process.currentDirectoryURL = directory
        if isMCP {
            // Do not pass agent login paths or SSH agent sockets to tool servers.
            process.environment = ["HOME": NSHomeDirectory(), "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin",
                                   "LANG":"en_US.UTF-8", "TMPDIR":NSTemporaryDirectory()]
        } else {
            var env = Self.environment
            let keys = name == "Claude Code" ? ["CLAUDE_CONFIG_DIR"] : name == "OpenCode" ?
                ["OPENCODE_CONFIG_DIR","XDG_CONFIG_HOME","XDG_DATA_HOME","XDG_CACHE_HOME","XDG_STATE_HOME"] : []
            let inherited = ProcessInfo.processInfo.environment
            for key in keys { env[key] = inherited[key] }
            env["PATH"] = binary.deletingLastPathComponent().path + ":" + (env["PATH"] ?? "")
            process.environment = env
        }
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let writer = input.fileHandleForWriting.fileDescriptor
        guard fcntl(writer, F_SETNOSIGPIPE, 1) == 0, fcntl(writer, F_SETFL, O_NONBLOCK) == 0,
              fcntl(output.fileHandleForReading.fileDescriptor, F_SETFL, O_NONBLOCK) == 0 else { throw TaskIssue("Agent pipes unavailable.") }
        try process.run()
    }

    deinit { close() }
    func close() {
        guard !closed else { return }
        closed = true
        try? input.fileHandleForWriting.close()
        if isMCP {
            if process.isRunning { process.terminate() }
            return
        }
        guard process.isRunning else { return }
        let child = process
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1) {
            if child.isRunning { child.terminate() }
        }
    }

    // Serialize live input and approval replies even when a large JSON line
    // needs several nonblocking writes. Keep encoding and I/O off the UI actor.
    @MainActor private var lastWrite: Task<Void,Error>?
    @MainActor func interactiveSend(_ object: AgentObject) async throws {
        let previous = lastWrite
        let write = Task {
            _ = await previous?.result
            try Task.checkCancellation()
            try await send(object)
        }
        lastWrite = write
        try await withTaskCancellationHandler { try await write.value } onCancel: { write.cancel() }
    }

    func send(_ object: AgentObject) async throws {
        var message = try JSONSerialization.data(withJSONObject: object, options:.withoutEscapingSlashes)
        message.append(10)
        try await sendBytes(message)
    }

    func sendBytes(_ message:Data) async throws {
        var offset = 0
        let deadline = ContinuousClock.now.advanced(by: .seconds(isMCP ? 10 : 12))
        while offset < message.count {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
            let n = message.withUnsafeBytes {
                Darwin.write(input.fileHandleForWriting.fileDescriptor, $0.baseAddress!.advanced(by: offset), message.count - offset)
            }
            if n > 0 { offset += n }
            else if errno == EAGAIN || errno == EINTR { try await waitForIO(until:deadline,writing:true) }
            else { throw TaskIssue("Agent stdin closed.") }
        }
    }

    func receive(until deadline: ContinuousClock.Instant = .now.advanced(by:.seconds(300)), matchingID:Int? = nil) async throws -> AgentObject {
        var scanned = 0
        var remaining = 2_000_000
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            if let newline = buffer.dropFirst(scanned).firstIndex(of: 10) {
                let line = buffer[..<newline]
                let rest = buffer[buffer.index(after: newline)...]
                // A tiny slice would otherwise pin a multi-MiB event for the
                // lifetime of a quiet tool process.
                if rest.isEmpty { buffer = Data() }
                else if rest.startIndex >= 262144 && rest.count <= chunk.count { buffer = rest.withUnsafeBytes { Data($0) } }
                else { buffer = rest }
                scanned = 0
                if isMCP {
                    remaining -= line.count + 1
                    guard remaining >= 0 else { throw TaskIssue("MCP response exceeds 2 MB.") }
                }
                if line.isEmpty { continue }
                guard let obj = try JSONSerialization.jsonObject(with: line) as? AgentObject else { throw TaskIssue("Invalid agent response.") }
                if let matchingID, obj["id"] as? Int != matchingID || obj["method"] != nil { continue }
                return obj
            }
            scanned = buffer.count
            if isMCP && scanned >= remaining { throw TaskIssue("MCP response exceeds 2 MB.") }
            guard scanned <= 16 * 1024 * 1024 else { throw TaskIssue("Agent event too large.") }
            let n = Darwin.read(output.fileHandleForReading.fileDescriptor, &chunk, chunk.count)
            if n > 0 {
                buffer.append(contentsOf: chunk.prefix(n))
            } else if n < 0 && (errno == EAGAIN || errno == EINTR) {
                try await waitForIO(until:deadline)
            }
            else if isMCP { throw TaskIssue(String(localized:"MCP process closed. Check the executable and arguments.")) }
            else { throw TaskIssue(name + " · " + String(localized:"Check the CLI installation and login.")) }
        }
        throw URLError(.timedOut)
    }
}

/// One reader owns stdout throughout a turn. Additional prompts share that
/// reader and use independent request IDs, never another process or turn.
@MainActor @Observable final class AgentInput {
    struct Message: Identifiable {
        let id: Int
        let uuid = UUID().uuidString
        let text: String
    }
    private(set) var pending = [Message]()
    private(set) var unconfirmed = [Message]()
    private(set) var active: UUID?
    @ObservationIgnored private var next = -2
    @ObservationIgnored private var writer: ((Message) async throws -> Void)?
    @ObservationIgnored private var writes: Task<Void,Never>?

    func begin(_ id: UUID) {
        close()
        active = id
    }
    func connect(_ id: UUID, write:@escaping (Message) async throws -> Void) {
        guard active == id else { return }
        writer = write
        for item in pending { dispatch(item) }
    }
    func submit(_ text:String) {
        guard active != nil else { return }
        let item = Message(id:next,text:text)
        next -= 1
        pending.append(item)
        dispatch(item)
    }
    private func dispatch(_ item:Message) {
        guard let writer, let active else { return }
        let previous = writes
        writes = Task { [weak self] in
            await previous?.value
            guard let self, self.active == active, !Task.isCancelled else { return }
            do { try await writer(item) }
            catch { _ = resolve(item.id, accepted:false) }
        }
    }
    func resolve(_ id:Int, accepted:Bool) -> String? {
        guard let index = pending.firstIndex(where:{ $0.id == id }) else { return nil }
        let item = pending.remove(at:index)
        if accepted { return item.text }
        unconfirmed.append(item)
        return nil
    }
    func dismiss(_ id:Int) { unconfirmed.removeAll { $0.id == id } }
    func close() {
        active = nil
        writes?.cancel()
        writes = nil
        writer = nil
        unconfirmed += pending
        pending.removeAll()
    }
}

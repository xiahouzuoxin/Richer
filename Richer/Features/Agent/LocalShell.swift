import Foundation
import Darwin

/// Proposed paths are data. Only the host binds a directory after approval.
struct LocalShell {
    static let binary = "/usr/bin/sandbox-exec"
    static let tools = [spec("shell", "Read-only Bash. System queries need no folder. Defaults to attached folder or scratch. 30s.", write:false),
                        spec("shell_write", "Bash. Default: create temporary files using relative paths in private scratch. Report filenames. Richer reveals the folder. User folder writes require confirmation. 30s.", write:true)]
    private static func spec(_ name:String, _ hint:String, write:Bool) -> MCPTool {
        return MCPTool(name:name,hint:hint + " Sandbox: no network, GUI or Apple events. Use workspace:true for an attachment, false for scratch, or folder for a specific ~/… directory. Ask if unclear.",
            schema:#"{"type":"object","properties":{"command":{"type":"string","maxLength":4096},"workspace":{"type":"boolean"},"folder":{"type":"string","maxLength":2048}},"required":["command"],"additionalProperties":false}"#,
            readOnly:!write, requiresConfirmation:write)
    }

    struct Action {
        let command:String
        let write:Bool
        let workspace:Bool?
        let folder:String?
        init(_ name:String, _ args:AgentObject) throws {
            guard let spec = tools.first(where:{ $0.name == name }), args.keys.allSatisfy({ ["command","workspace","folder"].contains($0) }),
                  args["workspace"] == nil || (args["folder"] == nil && CFGetTypeID(args["workspace"] as CFTypeRef) == CFBooleanGetTypeID()),
                  let text = args["command"] as? String, text.utf8.count <= 4096,
                  !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
                  !text.unicodeScalars.contains(where:{ ($0.properties.generalCategory == .control && $0 != "\n" && $0 != "\t") || $0.properties.isBidiControl })
            else { throw ToolFailure("Supply one plain command up to 4096 bytes.") }
            command = text
            write = !spec.readOnly
            workspace = args["workspace"] as? Bool
            folder = try args["folder"].map { try RequestedFolder.path($0) }
        }
    }

    let directory:URL
    private let pin:FolderSource
    init(_ url:URL) throws {
        guard url.isFileURL, let path = realpath(url.path,nil) else { throw ToolFailure("Unavailable folder.") }
        defer { free(path) }
        let root = String(cString:path)
        let home = NSHomeDirectory()
        let restricted = ["/Users/Shared","/Library","/System","/usr","/bin","/sbin","/private/etc",home+"/Library"]
        guard root.split(separator:"/").count >= 2, root != home, !home.hasPrefix(root+"/"),
              root != "/private/tmp", root != "/private/var",
              !restricted.contains(where:{ root == $0 || root.hasPrefix($0+"/") }), !root.split(separator:"/").contains(where:{ $0.hasPrefix(".") }),
              root.rangeOfCharacter(from:.controlCharacters) == nil, !root.unicodeScalars.contains(where:{ $0.properties.isBidiControl }) else {
            throw ToolFailure(String(localized:"Choose a specific project or document folder."))
        }
        directory = URL(fileURLWithPath:root,isDirectory:true)
        pin = try FolderSource(directory)
    }

    static func attached(_ materials:[Material]) throws -> Self {
        let folders = materials.filter { $0.directory != nil }
        guard folders.count == 1, let item = folders.first, let url = item.directory else {
            throw ToolFailure("No unique attachment. Use folder for an exact user directory or ask the user which folder in chat.")
        }
        let selected = try Self(url)
        guard item.folder?.matches(selected.directory) == true else { throw ToolFailure("Folder changed.") }
        return selected
    }

    static func scratch() throws -> Self {
        let fm = FileManager.default
        let url = fm.temporaryDirectory.appendingPathComponent("Richer-"+UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:url,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        return try Self(url)
    }

    func verify() throws {
        guard pin.matches(directory) else { throw ToolFailure("Folder changed.") }
    }

    func target(_ action:Action) throws -> String {
        try verify()
        let access = action.write ? String(localized:"Read and write · No network") : String(localized:"Read only · No network")
        return access + " · " + directory.path
    }

    // Seatbelt parameters are passed as data. Never interpolate paths in SBPL.
    private static let profile = #"""
    (version 1)
    (deny default)
    (import "/System/Library/Sandbox/Profiles/dyld-support.sb")
    (allow process-fork)
    (allow process-exec (subpath "/bin") (subpath "/usr/bin") (subpath "/usr/libexec") (subpath "/Library/Developer/CommandLineTools"))
    (allow signal (target same-sandbox))
    (allow sysctl-read)
    (allow process-info* (target same-sandbox))
    (allow file-read* file-map-executable
        (subpath "/bin") (subpath "/usr/bin") (subpath "/usr/lib") (subpath "/usr/libexec")
        (subpath "/usr/share") (subpath "/System/Library") (subpath "/Library/Developer/CommandLineTools")
        (literal "/dev/null") (literal "/dev/urandom") (literal "/dev/random")
        (literal "/private/etc/localtime") (literal "/private/etc/gitconfig") (literal "/etc") (literal "/private/etc/paths"))
    (allow file-read-metadata (literal "/") (literal "/System/Volumes/Data") (literal "/usr") (literal "/Library") (literal "/Library/Developer") (literal "/private") (literal "/private/etc") (literal "/var/empty") (literal "/dev"))
    (allow file-write-data (literal "/dev/null"))
    (allow file-read* (subpath (param "ROOT")))
    """#
    private static let writes = #"""

    (allow file-write-data file-write-create file-write-unlink
        (require-all (subpath (param "ROOT"))
                     (require-not (literal (param "ROOT")))
                     (require-not (regex #"/\.[^/]+(/|$)"))))
    """#
    private static let exclusions = #"""

    (deny file-read-data file-write-data file-write-unlink file-write-create (regex #"/(\.(ssh|aws|gnupg|config|kube|codex|claude|netrc|env[^/]*)|id_(rsa|ed25519)|credentials|auth\.json|[^/]+\.(pem|key|p12|pfx))(/|$)"))
    """#

    func run(_ action:Action, temporary:Bool = false, timeout:Duration = .seconds(30)) async throws -> String {
        try Task.checkCancellation()
        _ = try target(action)
        let task = Process()
        task.executableURL = URL(fileURLWithPath:Self.binary)
        task.arguments = ["-D","ROOT="+directory.path,"-p",Self.profile + (action.write ? Self.writes : "") + Self.exclusions,
                          "/bin/bash","--noprofile","--norc","-c",
                          "ulimit -c 0 && ulimit -t 20 && ulimit -f 32768 && ulimit -n 128 || exit 125; exec /bin/bash --noprofile --norc -c \"$1\"", "richer",action.command]
        task.currentDirectoryURL = directory
        task.environment = ["PATH":"/Library/Developer/CommandLineTools/usr/bin:/usr/bin:/bin",
                            "HOME":"/var/empty","LANG":"en_US.UTF-8","PYTHONDONTWRITEBYTECODE":"1",
                            "GIT_CONFIG_NOSYSTEM":"1","GIT_CONFIG_GLOBAL":"/dev/null","GIT_TERMINAL_PROMPT":"0","GIT_OPTIONAL_LOCKS":"0"]
        if temporary { task.environment?["TMPDIR"] = directory.path }
        task.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = pipe
        let (events,signal) = AsyncStream<Bool>.makeStream(bufferingPolicy:.bufferingOldest(1))
        task.terminationHandler = { _ in signal.yield(true) }
        let output = ShellOutput()
        let input = pipe.fileHandleForReading
        input.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil }
            else if !output.append(chunk) { signal.yield(false) }
        }
        defer { input.readabilityHandler = nil; try? input.close(); signal.finish() }
        try task.run()
        let pid = task.processIdentifier
        let group = pid > 1 && getpgid(pid) == pid
        let timer = Task { try await Task.sleep(for:timeout); signal.yield(false) }
        defer { timer.cancel() }
        var iterator = events.makeAsyncIterator()
        let completed = await iterator.next() == true
        if group { kill(-pid,SIGKILL) }
        if !completed && pid > 1 && task.isRunning { kill(pid,SIGKILL) }
        try Task.checkCancellation()
        input.readabilityHandler = nil
        // Drain the last pipe buffer without waiting for a background writer.
        let fd = input.fileDescriptor
        if fcntl(fd,F_SETFL,O_NONBLOCK) == 0 {
            var bytes = [UInt8](repeating:0,count:8192)
            while true {
                let n = read(fd,&bytes,bytes.count)
                guard n > 0, output.append(Data(bytes.prefix(n))) else { break }
            }
        }
        let (text,overflow) = output.result()
        guard completed || overflow else { throw ToolFailure("Shell timed out. No retry was made.") }
        guard pin.matches(directory) else { throw ToolFailure("Folder changed. Output discarded.") }
        if overflow { throw ToolFailure("Output limit reached. Narrow the command.\n" + text) }
        guard task.terminationReason == .exit, task.terminationStatus == 0 else {
            throw ToolFailure("Shell exited \(task.terminationStatus).\n" + text)
        }
        return text.isEmpty ? "Exit 0 (no output)" : text
    }
}

private final class ShellOutput: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private let limit = 16384
    func append(_ bytes:Data) -> Bool {
        lock.lock(); defer { lock.unlock() }
        data.append(bytes.prefix(limit+1-data.count))
        return data.count <= limit
    }
    func result() -> (String,Bool) {
        lock.lock(); defer { lock.unlock() }
        return (String(decoding:data.prefix(limit),as:UTF8.self),data.count > limit)
    }
}

/// No filesystem lookup (including symlink resolution) before inline consent.
enum RequestedFolder {
    static func path(_ value:Any) throws -> String {
        let invalid = ToolFailure("Specify one exact folder under ~/ outside Library. If unclear, ask in chat.")
        guard let raw = value as? String else { throw invalid }
        let home = NSHomeDirectory()
        let path = raw.hasPrefix("~/") ? home + raw.dropFirst() : raw
        guard path.hasPrefix(home+"/"), path.utf8.count <= 2048,
              path.rangeOfCharacter(from:.controlCharacters) == nil,
              !path.unicodeScalars.contains(where:{ $0.properties.isBidiControl }),
              !path.contains("\\"), !path.contains("*"), !path.contains("?") else { throw invalid }
        let parts = path.dropFirst(home.count+1).split(separator:"/",omittingEmptySubsequences:false)
        guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") && $0.lowercased() != "library" }) else { throw invalid }
        return String(path)
    }

    static func open(_ path:String) throws -> URL {
        let url = URL(fileURLWithPath:path,isDirectory:true)
        guard let resolved = realpath(path,nil) else { throw ToolFailure("Folder unavailable.") }
        defer { free(resolved) }
        guard String(cString:resolved) == path else { throw ToolFailure("Use the actual folder, not a link.") }
        return url
    }
}

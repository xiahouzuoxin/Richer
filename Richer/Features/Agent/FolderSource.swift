import Darwin
import Foundation

/// A task-local capability. Pin the selected directory, never reopen its absolute path.
final class FolderSource: @unchecked Sendable {
    struct Query: Codable, Hashable {
        let folder: Int
        let action: String
        var path: String?
        var query: String?
        var start: Int?
        var count: Int?
    }
    private let root: Int32
    private let device: dev_t
    private static let excluded = Set(["node_modules", "vendor", "deriveddata", "build", "dist", "target",
        "pods", "carthage", "venv", "__pycache__", "coverage", "out", "id_rsa", "id_ed25519", "id_dsa",
        "id_ecdsa", "netrc", "auth.json", "kubeconfig"])
    private static let blocked = Set(["pem","key","p12","pfx","cer","der","crt","jks","keystore","mobileprovision",
        "sqlite","db","zip","gz","o","a","dylib","pdf","png","jpeg","jpg","mp4","mov","woff","ttf","app","bundle"])
    private static var unavailable: TaskIssue { TaskIssue(String(localized: "Folder unavailable. Choose a local folder directly.")) }

    init(_ url: URL) throws {
        let fd = url.withUnsafeFileSystemRepresentation { ptr in
            ptr.map { open($0, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW) } ?? -1
        }
        guard fd >= 0 else { throw Self.unavailable }
        var info = stat()
        guard fstat(fd, &info) == 0 else { close(fd); throw Self.unavailable }
        root = fd
        device = info.st_dev
    }
    deinit { close(root) }

    func matches(_ url: URL) -> Bool {
        var original = stat(), current = stat()
        return fstat(root, &original) == 0 && lstat(url.path, &current) == 0
            && original.st_dev == current.st_dev && original.st_ino == current.st_ino
    }

    static func permitted(_ name: String) -> Bool {
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), !name.contains("\\"),
              name.utf8.count <= 255, !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        else { return false }
        let lower = name.lowercased()
        return !excluded.contains(lower) && !blocked.contains((lower as NSString).pathExtension)
            && !["secret","credential","password","private_key","private-key"].contains(where: lower.contains)
    }

    // All filesystem access is relative to held descriptors, component by component.
    private func child(_ name: String, at parent: Int32, directory: Bool) -> Int32? {
        guard Self.permitted(name) else { return nil }
        var info = stat()
        let kind = directory ? S_IFDIR : S_IFREG
        guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
              info.st_mode & S_IFMT == kind, info.st_dev == device, directory || info.st_nlink == 1,
              info.st_flags & UInt32(SF_DATALESS) == 0 else { return nil }
        let fd = openat(parent, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK | (directory ? O_DIRECTORY : 0))
        guard fd >= 0 else { return nil }
        var opened = stat()
        guard fstat(fd, &opened) == 0, opened.st_dev == device, opened.st_ino == info.st_ino,
              opened.st_mode & S_IFMT == kind, directory || opened.st_nlink == 1 else {
            close(fd)
            return nil
        }
        return fd
    }

    // Conservative subset of .gitignore: positive basename and relative path globs.
    // Never run git or a repository-supplied command. Negations cannot loosen exclusions.
    private struct Rule {
        let base: String
        let pattern: String
        let relative: Bool

        func matches(_ name: String, path: String) -> Bool {
            let candidate = relative ? String(path.dropFirst(base.count)) : name
            return fnmatch(pattern, candidate, 0) == 0
        }
    }

    private func addingRules(_ rules: [Rule], at parent: Int32, prefix: String) -> [Rule] {
        guard rules.count < 256 else { return rules }
        var info = stat()
        guard fstatat(parent, ".gitignore", &info, AT_SYMLINK_NOFOLLOW) == 0,
              info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1, info.st_dev == device,
              info.st_size <= 32768, info.st_flags & UInt32(SF_DATALESS) == 0 else { return rules }
        let fd = openat(parent, ".gitignore", O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return rules }
        defer { close(fd) }
        var opened = stat()
        guard fstat(fd, &opened) == 0, opened.st_dev == device, info.st_ino == opened.st_ino,
              let data = try? FileHandle(fileDescriptor: fd, closeOnDealloc: false).read(upToCount: 32768),
              let value = String(data: data, encoding: .utf8) else { return rules }
        var result = rules
        for line in value.split(whereSeparator: \.isNewline) {
            if result.count == 256 { break }
            var pattern = line.trimmingCharacters(in: .whitespaces).lowercased()
            if pattern.hasPrefix("#") || pattern.hasPrefix("!") || pattern.utf8.count > 200 { continue }
            if pattern.hasSuffix("/") { pattern.removeLast() }
            let relative = pattern.contains("/")
            if pattern.hasPrefix("/") { pattern.removeFirst() }
            if !pattern.isEmpty { result.append(Rule(base: prefix, pattern: pattern, relative: relative)) }
        }
        return result
    }

    func run(_ q: Query, reportFailure:Bool = false) async throws -> String {
        func failure(_ message:String) throws -> String {
            if reportFailure { throw ToolFailure(message) }
            return message
        }
        try Task.checkCancellation()
        var path = q.path ?? ""
        if path.hasPrefix("./") { path.removeFirst(2) }
        if path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        let parts = path.isEmpty || path == "." ? [] : path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        let readFile = q.action == "read"
        let search = q.action == "search"
        let namesOnly = q.action == "names"
        let needle = q.query ?? ""
        let needleBytes = Data(needle.utf8)
        let first = q.start ?? 1
        let limit = min(120, q.count ?? 80)
        guard (readFile || search || namesOnly || q.action == "list"), parts.count <= 24,
              parts.allSatisfy(Self.permitted), !readFile || !parts.isEmpty,
              !search || (!needle.isEmpty && needle.utf8.count <= 200),
              (1...2_000_000).contains(first), limit > 0 else { return try failure("Invalid folder request.") }
        var fd = openat(root, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw Self.unavailable }
        defer { close(fd) }
        var prefix = ""
        var rules = [Rule]()
        for (index, name) in parts.enumerated() {
            rules = addingRules(rules, at: fd, prefix: prefix)
            let lower = name.lowercased()
            if rules.contains(where: { $0.matches(lower, path: prefix + lower) }) { return try failure("Excluded path.") }
            prefix += lower + "/"
            guard let next = child(name, at: fd, directory: !readFile || index < parts.count - 1) else {
                return try failure("Unavailable or excluded path.")
            }
            close(fd)
            fd = next
        }

        var remaining = 8 * 1024 * 1024
        var entries = 4096
        var files = 256
        var lines = 0
        var skipped = 0
        var output = ""
        var truncated = false
        func emit(_ row: String) {
            guard output.utf8.count + row.utf8.count < 7900, lines < limit else { truncated = true; return }
            output += row + "\n"
            lines += 1
        }
        func scan(_ file: Int32, _ relative: String) throws {
            var info = stat()
            guard fstat(file, &info) == 0, info.st_size > 0, info.st_size <= 2 * 1024 * 1024 else { return }
            guard info.st_size <= remaining, files > 0 else { truncated = true; return }
            remaining -= Int(info.st_size)
            files -= 1
            let handle = FileHandle(fileDescriptor: file, closeOnDealloc: false)
            guard let data = try? handle.read(upToCount: Int(info.st_size)), !data.contains(0),
                  !search || data.range(of: needleBytes) != nil,
                  let text = String(data: data, encoding: .utf8), DocumentReader.readable(text) else { return }
            var number = 0
            text.enumerateLines { line, stop in
                number += 1
                if Task.isCancelled { stop = true; return }
                guard search ? line.contains(needle) : number >= first else { return }
                let prefix = search ? relative + ":" : ""
                let cap = search ? 240 : 1600
                let snippet = String(decoding: line.utf8.prefix(cap), as: UTF8.self)
                emit("\(prefix)\(number): \(snippet)" + (line.utf8.count > cap ? "…" : ""))
                stop = truncated
            }
        }
        func walk(_ directory: Int32, _ prefix: String, _ depth: Int, _ inherited: [Rule]) throws {
            let rules = addingRules(inherited, at: directory, prefix: prefix.lowercased())
            let copy = dup(directory)
            guard copy >= 0 else { return }
            guard let stream = fdopendir(copy) else { close(copy); return }
            defer { closedir(stream) }
            while !truncated, let entry = readdir(stream) {
                try Task.checkCancellation()
                entries -= 1
                guard entries >= 0 else { truncated = true; break }
                let name = withUnsafePointer(to: &entry.pointee.d_name) {
                    $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(validatingUTF8: $0) }
                }
                guard let name, Self.permitted(name) else { continue }
                if !rules.isEmpty {
                    let lower = name.lowercased(), path = prefix.lowercased() + lower
                    if rules.contains(where: { $0.matches(lower, path: path) }) { continue }
                }
                var info = stat()
                guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_dev == device,
                      info.st_flags & UInt32(SF_DATALESS) == 0 else { continue }
                let dir = info.st_mode & S_IFMT == S_IFDIR
                guard dir || (info.st_mode & S_IFMT == S_IFREG && info.st_nlink == 1) else { continue }
                if namesOnly {
                    let path = prefix + name
                    if path.localizedCaseInsensitiveContains(needle) { emit(path + (dir ? "/" : "")) }
                    if dir, depth < 12, let nested = child(name, at:directory, directory:true) {
                        defer { close(nested) }
                        try walk(nested,path + "/",depth + 1,rules)
                    }
                } else if !search {
                    if first - 1 > skipped { skipped += 1; continue }
                    emit(name + (dir ? "/" : ""))
                } else if !dir || depth < 12 {
                    guard let next = child(name, at: directory, directory: dir) else { continue }
                    defer { close(next) }
                    if dir { try walk(next, prefix + name + "/", depth + 1, rules) }
                    else { try autoreleasepool { try scan(next, prefix + name) } }
                }
            }
        }
        if readFile { try scan(fd, path) }
        else { try walk(fd, parts.isEmpty ? "" : path + "/", 0, rules) }
        try Task.checkCancellation()
        if truncated { output += "[Partial. Narrow scope or continue from the next line/entry.]" }
        return output.isEmpty ? "No matches or readable UTF-8 text (2 MiB/file)." : output
    }
}

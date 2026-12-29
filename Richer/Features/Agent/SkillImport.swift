import SwiftUI
import Yams

// Never forward user-supplied MCP authorization or skill links across redirects.
final class DirectConnection: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }

    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 25
        config.timeoutIntervalForResource = 60
        return URLSession(configuration: config, delegate: DirectConnection(), delegateQueue: nil)
    }
}

struct SkillImport {
    private struct Header: Decodable {
        let name: String
        let description: String
        let compatibility: String?
    }
    static let limit = 96_000
    static func parse(_ data: Data, origin: String) throws -> Skill {
        guard data.count <= limit, var text = String(data: data, encoding: .utf8), !text.contains("\0") else {
            throw TaskIssue(String(localized: "Use UTF-8 SKILL.md up to 96 KB."))
        }
        if text.first == "\u{feff}" { text.removeFirst() }
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        guard lines.first == "---", let end = lines.indices.dropFirst().first(where: {
            lines[$0].trimmingCharacters(in: .whitespaces) == "---" && lines[$0].hasPrefix("---")
        }) else { throw TaskIssue(String(localized: "Missing YAML front matter.")) }
        let yaml = lines[1..<end].joined(separator: "\n")
        let body = lines.dropFirst(end + 1).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard yaml.utf8.count <= 16384, let header = try? YAMLDecoder().decode(Header.self, from: yaml),
              (1...64).contains(header.name.count), !header.name.hasPrefix("-"), !header.name.hasSuffix("-"),
              !header.name.contains("--"), header.name == header.name.lowercased(),
              header.name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }),
              !header.description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              header.description.count <= 1024, (header.compatibility?.count ?? 0) <= 500, !body.isEmpty
        else { throw TaskIssue(String(localized: "Check the plugin name, description and Markdown instructions.")) }
        return Skill(name: header.name, instruction: body, summary: header.description, origin: origin,
                     compatibility: header.compatibility)
    }

    static func resolve(_ link: String) throws -> URL {
        guard let url = URL(string: link.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme == "https", let host = url.host, url.user == nil, url.password == nil else {
            throw TaskIssue(String(localized: "Use an HTTPS link to SKILL.md or a GitHub folder."))
        }
        guard host.lowercased() == "github.com" else { return url }
        let parts = url.pathComponents.dropFirst().filter { $0 != "/" }
        guard parts.count == 2 || (parts.count >= 4 && ["tree", "blob"].contains(parts[2])),
              !parts.contains(".."), !parts.contains(".") else {
            throw TaskIssue(String(localized: "Use an HTTPS link to SKILL.md or a GitHub folder."))
        }
        var raw = URL(string: "https://raw.githubusercontent.com")!
        for part in parts.prefix(2) { raw.appendPathComponent(part) }
        if parts.count == 2 { raw.appendPathComponent("HEAD") }
        else { for part in parts.dropFirst(3) { raw.appendPathComponent(part) } }
        if parts.count == 2 || parts[2] == "tree" { raw.appendPathComponent("SKILL.md") }
        return raw
    }

    static func load(_ url: URL) async throws -> Skill {
        if url.isFileURL {
            let file = url.hasDirectoryPath ? url.appendingPathComponent("SKILL.md") : url
            guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw TaskIssue("Expected a regular SKILL.md file.")
            }
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            return try parse(try handle.read(upToCount: limit + 1) ?? Data(), origin: file.lastPathComponent)
        }
        let session = DirectConnection.session()
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(from: url)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw TaskIssue(String(localized: "Cannot download SKILL.md. Check the public file or folder link."))
        }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw TaskIssue(String(localized: "Use UTF-8 SKILL.md up to 96 KB.")) }
            data.append(byte)
        }
        return try parse(data, origin: (url.host ?? "") + url.path)
    }
}

struct SkillInstaller: View {
    let library: SkillLibrary
    let installed: (Skill) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var link = ""
    @State private var preview: Skill?
    @State private var error = ""
    @State private var job: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Install plugin", systemImage: "square.and.arrow.down").font(.title2.bold())
            HStack {
                TextField("GitHub folder or SKILL.md URL", text: Binding(get: { link }, set: { link = $0; preview = nil; error = "" }))
                Button("Preview") {
                    do { load(try SkillImport.resolve(link)) } catch { self.error = error.localizedDescription }
                }.disabled(link.isEmpty)
                Button("Choose file…") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    if panel.runModal() == .OK, let url = panel.url { load(url) }
                }
            }.disabled(job != nil)
            if job != nil { ProgressView().controlSize(.small) }
            if !error.isEmpty { Text(verbatim: error).foregroundStyle(.red) }
            if let preview {
                Text(verbatim: preview.name).font(.headline)
                Text(verbatim: preview.origin ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(2)
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(verbatim: preview.summary ?? "")
                        if let hint = preview.compatibility { Text(verbatim: hint).foregroundStyle(.secondary) }
                        Divider()
                        Text(verbatim: preview.instruction).font(.system(.body, design: .monospaced))
                    }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled).padding(10)
                }.frame(height: 215).background(.quaternary, in: .rect(cornerRadius: 8))
            }
            Text("Only SKILL.md is imported. Review the instructions before installing. Scripts and linked files are not loaded. No tools are granted.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Install") {
                    guard var skill = preview else { return }
                    let base = skill.name
                    var index = 1
                    while library.list.contains(where: { $0.name.caseInsensitiveCompare(skill.name) == .orderedSame }) {
                        index += 1
                        skill.name = "\(base) (\(index))"
                    }
                    library.save(skill)
                    installed(skill)
                    dismiss()
                }.disabled(preview == nil).buttonStyle(.borderedProminent)
            }
        }.padding(22).frame(width: 560).richerSurface().onDisappear { job?.cancel() }
    }

    private func load(_ url: URL) {
        if url.isFileURL { link = "" }
        error = ""
        preview = nil
        job = Task {
            defer { job = nil }
            do { preview = try await SkillImport.load(url) }
            catch { self.error = error.localizedDescription }
        }
    }
}

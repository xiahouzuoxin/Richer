import SwiftUI
import UniformTypeIdentifiers

// Declarative HTTP entries only. Never run a command or import credentials from a link.
enum PluginImport {
    static func remote(_ address:String, existing:[MCPServer]) throws -> MCPServer {
        let endpoint = address.trimmingCharacters(in:.whitespacesAndNewlines)
        let host = try PluginKind.publicHost(endpoint)
        let name = host.split(separator:".").first.map(String.init) ?? host
        let candidate = MCPServer(name:name,endpoint:endpoint)
        try candidate.validate()
        guard !existing.contains(where:{ $0.endpoint == endpoint || $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
            throw TaskIssue(String(localized:"A server name or address is already in use."))
        }
        return candidate
    }

    static func decode(_ data:Data) throws -> [MCPServer] {
        let unsupported = TaskIssue(String(localized:"Choose a JSON file with HTTPS MCP servers only. Add local commands and credentials manually."))
        guard data.count <= 96000, let object = try JSONSerialization.jsonObject(with:data) as? AgentObject,
              let entries = object["mcpServers"] as? [String:AgentObject], (1...24).contains(entries.count),
              Set(object.keys).isSubset(of:["mcpServers","name","version","description","author","license","homepage","repository","$schema"])
        else { throw unsupported }
        return try entries.keys.sorted().map { key in
            let entry = entries[key]!
            guard !key.isEmpty, key.utf8.count <= 100, key.rangeOfCharacter(from:.controlCharacters) == nil,
                  Set(entry.keys).isSubset(of:["url","type"]),
                  entry["type"] == nil || ["http","streamable-http"].contains(entry["type"] as? String ?? ""),
                  let url = entry["url"] as? String else { throw unsupported }
            _ = try PluginKind.publicHost(url)
            let server = MCPServer(name:key,endpoint:url)
            try server.validate()
            return server
        }
    }

    static func load(_ url:URL) async throws -> [MCPServer] {
        if url.isFileURL {
            guard try url.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile == true else { throw CocoaError(.fileReadUnsupportedScheme) }
            let file = try FileHandle(forReadingFrom:url)
            defer { try? file.close() }
            return try decode(file.read(upToCount:96001) ?? Data())
        }
        _ = try PluginKind.publicHost(url.absoluteString)
        let session = DirectConnection.session()
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(from:url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 96000 else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return try decode(data)
    }
}

struct PluginImportView: View {
    let existing: [MCPServer]
    let add: ([MCPServer]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var link = ""
    @State private var entries: [MCPServer] = []
    @State private var failure = ""
    @State private var job: Task<Void,Never>?

    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Text("Import MCP connections").font(.headline)
            HStack {
                TextField("HTTPS link to mcp.json",text:$link)
                    .onChange(of:link) { entries = []; failure = "" }
                Button("Preview") {
                    do { load(try SkillImport.resolve(link)) } catch { failure = error.localizedDescription }
                }.disabled(link.isEmpty)
                Button("Choose file…") {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.json]
                    if panel.runModal() == .OK, let url = panel.url { link = ""; load(url) }
                }
            }.disabled(job != nil)
            if job != nil { ProgressView().controlSize(.small) }
            if !failure.isEmpty { Text(verbatim:failure).foregroundStyle(.red) }
            if !entries.isEmpty {
                ScrollView {
                    VStack(alignment:.leading,spacing:8) {
                        ForEach(entries) { entry in
                            Text(verbatim:entry.name).bold()
                            Text(verbatim:entry.endpoint).textSelection(.enabled)
                        }
                    }.frame(maxWidth:.infinity,alignment:.leading)
                }.frame(maxHeight:230)
            }
            Text("Review each address. Imported tools use your approval settings. Existing connections are preserved.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Install") { add(entries); dismiss() }
                    .buttonStyle(.borderedProminent).disabled(entries.isEmpty)
            }
        }.padding(20).frame(width:510).richerSurface().onDisappear { job?.cancel() }
    }

    private func load(_ url:URL) {
        failure = ""
        entries = []
        job = Task {
            defer { job = nil }
            do {
                let items = try await PluginImport.load(url)
                var names = Set(existing.map { $0.name.lowercased() })
                var endpoints = Set(existing.map(\.endpoint))
                guard items.allSatisfy({ names.insert($0.name.lowercased()).inserted && endpoints.insert($0.endpoint).inserted })
                else { throw TaskIssue(String(localized:"A server name or address is already in use.")) }
                entries = items
            } catch { failure = error.localizedDescription }
        }
    }
}

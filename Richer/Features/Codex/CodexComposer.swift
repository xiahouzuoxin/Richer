import AppKit
import Observation

struct CodexToken: Equatable {
    let marker: Character
    let query: String
    let range: NSRange

    static func parse(_ text: String, selection: NSRange) -> Self? {
        guard selection.length == 0, let end = Range(selection, in:text)?.lowerBound else { return nil }
        let left = text[..<end]
        var start = left.lastIndex(where: \.isWhitespace).map { text.index(after:$0) } ?? text.startIndex
        if let marker = left[start...].lastIndex(where:{ $0 == "@" || $0 == "$" }), marker > start {
            let previous = text[text.index(before:marker)]
            if !previous.isASCII || "([{".contains(previous) { start = marker }
        }
        guard start < end, "/@$".contains(text[start]), text[start] != "/" || start == text.startIndex else { return nil }
        let token = text[start..<end]
        guard token.utf8.count <= 256, !token.contains("\""),
              text[start] != "/" || !token.dropFirst().contains("/") else { return nil }
        let right = text[end...].firstIndex { $0.isWhitespace || ")]}，。？！".contains($0) } ?? text.endIndex
        return Self(marker:text[start],query:String(token.dropFirst()),range:NSRange(start..<right,in:text))
    }
}

struct CodexSuggestion: Identifiable {
    enum Action {
        case command(String), file(String), skill(CodexSkill), attach
    }
    let title: String
    let detail: String
    let symbol: String
    let action: Action
    var id: String { title + "\n" + detail }

    static let commands: [Self] = [
        ("model","Choose model"),("skills","Skills"),("mention","Attach files or folders"),
        ("review","Review changes"),("plan","Plan mode"),("permissions","Permissions"),("mcp","MCP"),
        ("status","Status"),("new","New task"),("resume","Resume CLI session"),("history","History"),
        ("fork","Fork session"),("compact","Compact context"),("diff","Show changes"),("rename","Rename thread"),
        ("init","Create AGENTS.md"),("goal","Set a goal"),("plugins","Plugins"),("apps","Apps"),
        ("copy","Copy result"),("clear","New task"),("help","Codex CLI"),("cli","Codex CLI")
    ].map { name, hint in
        Self(title:"/" + name,detail:String(localized:String.LocalizationValue(hint)),symbol:"command",action:.command(name))
    }

    static func files(in folder: Material, query: String, local:Bool = false) async throws -> [Self] {
        guard let url = folder.directory, let source = folder.folder, source.matches(url) else { return [] }
        let paths: [String]
        if query.isEmpty || local {
            let names = try await source.run(.init(folder:1,action:query.isEmpty ? "list" : "names",query:query,count:36))
            paths = names.split(separator:"\n").map(String.init).filter { !$0.hasPrefix("[Partial.") && !$0.hasPrefix("No matches or") }
        } else {
            let server = try CodexServer()
            defer { server.close() }
            try await server.initialize()
            let reply = try await server.call("fuzzyFileSearch",["query":query,"roots":[url.path],"cancellationToken":NSNull()])
            paths = (reply["files"] as? [CodexObject] ?? []).prefix(40).compactMap { entry in
                guard let path = entry["path"] as? String, entry["root"] as? String == url.path,
                      !path.hasPrefix("/"), !path.split(separator:"/").contains(where:{ $0.hasPrefix(".") }),
                      !path.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains) else { return nil }
                return path + (entry["match_type"] as? String == "directory" ? "/" : "")
            }
        }
        return paths.map { path in
            Self(title:path,detail:"",symbol:path.hasSuffix("/") ? "folder" : "doc.text",action:.file(path))
        }
    }
}

/// Search only while the caret is in an active token. No CLI process survives the query.
@MainActor @Observable final class CodexComposer {
    private(set) var token: CodexToken?
    private(set) var rows: [CodexSuggestion] = []
    private(set) var loading = false
    private(set) var problem = ""
    var index = 0
    @ObservationIgnored weak var editor: NSTextView?
    @ObservationIgnored private var lookup: Task<Void,Never>?
    @ObservationIgnored private var cached: (URL, [CodexSkill])?
    @ObservationIgnored private var snapshot = ""
    @ObservationIgnored private var rootID: UUID?

    func dismiss() {
        lookup?.cancel()
        lookup = nil
        token = nil
        snapshot = ""
        rows = []
        loading = false
        problem = ""
        index = 0
    }

    func update(_ text: String, selection: NSRange, folder: Material?, engine:AgentEngine = .codex) {
        guard let next = CodexToken.parse(text,selection:selection) else { dismiss(); return }
        if engine != .codex && next.marker == "$" { dismiss(); return }
        guard next != token || snapshot != text || rootID != folder?.id else { return }
        dismiss()
        rootID = folder?.id
        token = next
        snapshot = text
        let query = next.query
        if next.marker == "@" && folder == nil {
            rows = [.init(title:String(localized:"Choose a workspace…"),detail:"",symbol:"folder.badge.plus",action:.attach)]
            return
        }
        if next.marker == "/" {
            rows = CodexSuggestion.commands.filter { query.isEmpty || $0.title.dropFirst().hasPrefix(query.lowercased()) }
            if engine != .codex {
                rows = rows.filter { ["/mention","/new","/clear","/history","/copy"].contains($0.title) }
                if rows.isEmpty { dismiss() }
                return
            }
            if query.isEmpty || rows.first?.title == "/" + query { return }
        }
        let url = folder?.directory ?? CodexServer.workspace
        func appendSkills(_ skills: [CodexSkill]) {
            let names = Set(rows.map(\.title))
            rows += skills.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
                .filter { !names.contains(String(next.marker) + $0.name) }
                .map { .init(title:String(next.marker) + $0.name, detail:"Codex", symbol:"sparkles", action:.skill($0)) }
        }
        if next.marker != "@", let cached, cached.0 == url { appendSkills(cached.1); return }
        loading = true
        lookup = Task { [weak self] in
            do {
                try await Task.sleep(for:.milliseconds(190))
                if next.marker == "@", let folder {
                    let results = try await CodexSuggestion.files(in:folder,query:query,local:engine != .codex)
                    try Task.checkCancellation()
                    self?.rows = results
                } else {
                    let skills = try await CodexCatalog.loadSkills(directory:url)
                    try Task.checkCancellation()
                    self?.cached = (url,skills)
                    appendSkills(skills)
                }
            } catch {
                if Task.isCancelled { return }
                self?.problem = error.localizedDescription
            }
            self?.loading = false
        }
    }

    func replace(_ replacement: String, vm: InputViewModel) {
        guard let token, snapshot == vm.inputText, let range = Range(token.range, in:snapshot) else { dismiss(); return }
        let newText = snapshot.replacingCharacters(in:range,with:replacement)
        let editor = self.editor
        let useEditor = editor?.string == snapshot && editor?.hasMarkedText() == false
        dismiss()
        if useEditor, let editor {
            editor.insertText(replacement,replacementRange:token.range)
            editor.window?.makeFirstResponder(editor)
        } else { vm.inputText = newText }
    }

    static func reference(_ path: String) -> String {
        if path.contains(where:\.isWhitespace) || path.contains("\"") {
            return "@\"" + path.replacingOccurrences(of:"\\",with:"\\\\").replacingOccurrences(of:"\"",with:"\\\"") + "\" "
        }
        return "@" + path + " "
    }
}

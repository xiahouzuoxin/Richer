import AppKit
import Observation

struct CodexToken: Equatable {
    let marker: Character
    let query: String
    let range: NSRange

    static func parse(_ text: String, selection: NSRange) -> Self? {
        guard selection.length == 0, let end = Range(selection, in:text)?.lowerBound else { return nil }
        let left = text[..<end].suffix(258)
        var start = left.lastIndex(where: \.isWhitespace).map { text.index(after:$0) } ?? left.startIndex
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
        case command(String), file(String), skill(CodexSkill), richer(Skill), plugin(UUID), chat(SessionSummary), attach
    }
    let title: String
    let detail: String
    let symbol: String
    let action: Action
    var id: String { if case .chat(let row) = action { return row.id.uuidString }; return title + "\n" + detail }

    static let commands: [Self] = [
        ("model","Choose model"),("skills","Prompt plugins"),("mention","Attach files or folders"),
        ("review","Review changes"),("plan","Plan mode"),("permissions","Permissions"),("mcp","MCP"),
        ("status","Status"),("new","New task"),("resume","Resume CLI session"),("history","History"),
        ("fork","Fork session"),("compact","Compact context"),("diff","Show changes"),("rename","Rename thread"),
        ("init","Create AGENTS.md"),("goal","Set a goal"),("plugins","Plugins"),("apps","Apps"),
        ("copy","Copy result"),("clear","New task"),("help","Terminal")
    ].map { name, hint in
        Self(title:"/" + name,detail:String(localized:String.LocalizationValue(hint)),symbol:"command",action:.command(name))
    }

    // Only enumerate installed metadata. Discovery and grants belong to Run.
    static func plugins(_ token: CodexToken, skills: [Skill], servers: [MCPServer]) -> [Self] {
        let query = token.query
        func matches(_ name: String) -> Bool {
            query.isEmpty || name.localizedCaseInsensitiveContains(query) ||
                name.replacingOccurrences(of:" ",with:"-").localizedCaseInsensitiveContains(query)
        }
        let marker = String(token.marker)
        var result = [Self]()
        for skill in skills where skill.enabled && (matches(skill.name) || matches(skill.displayName) ||
            (skill.builtin && skill.id.hasPrefix(query.lowercased()))) {
            result.append(Self(title:marker + skill.displayName.replacingOccurrences(of:" ",with:"-"),
                               detail:skill.id == "dictionary" ? String(localized:"Tool plugin") : String(localized:"Prompt plugin"),symbol:skill.symbol,action:.richer(skill)))
        }
        for server in servers where server.available && (matches(server.name) || matches(server.displayName) || (server.plugin.map { $0.inProcess && matches($0.rawValue) } ?? false)) {
            result.append(Self(title:marker + server.displayName.replacingOccurrences(of:" ",with:"-"),
                               detail:String(localized:"Tool plugin"),symbol:server.plugin?.icon ?? "puzzlepiece.extension",
                               action:.plugin(server.id)))
        }
        return result
    }

    static func files(in folder: Material, query: String) async throws -> [Self] {
        guard let url = folder.directory, let source = folder.folder, source.matches(url) else { return [] }
        let names = try await source.run(.init(folder:1,action:query.isEmpty ? "list" : "names",query:query,count:36))
        let paths = names.split(separator:"\n").map(String.init).filter { !$0.hasPrefix("[Partial.") && !$0.hasPrefix("No matches or") }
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
        guard token != nil || lookup != nil else { return }
        lookup?.cancel()
        lookup = nil
        token = nil
        snapshot = ""
        rows = []
        loading = false
        problem = ""
        index = 0
    }

    func update(_ text: String, selection: NSRange, folder: Material?, engine:AgentEngine = .codex,
                skills: @autoclosure () -> [Skill] = [], servers: @autoclosure () -> [MCPServer] = [], browse:Bool = false, chats: (@MainActor (String) async throws -> [CodexSuggestion])? = nil) {
        let parsed = browse ? CodexToken(marker:"/",query:"",range:NSRange(location:selection.location,length:0))
                            : CodexToken.parse(text,selection:selection)
        guard let next = parsed, !(engine == .richer && next.marker == "@" && folder == nil && chats == nil) else { dismiss(); return }
        guard next != token || snapshot != text || rootID != folder?.id else { return }
        dismiss()
        rootID = folder?.id
        token = next
        snapshot = text
        let query = next.query
        if next.marker == "@" && folder == nil && chats == nil {
            rows = [.init(title:String(localized:"Choose a workspace…"),detail:"",symbol:"folder.badge.plus",action:.attach)]
            return
        }
        if next.marker != "@" {
            if next.marker == "$", query.first?.isNumber == true && query.allSatisfy({ $0.isNumber || "., ".contains($0) }) { dismiss(); return }
            rows = CodexSuggestion.plugins(next,skills:skills(),servers:servers())
            if next.marker == "/" && engine != .richer {
                let commands = CodexSuggestion.commands.filter { row in
                    (query.isEmpty || row.title.dropFirst().hasPrefix(query.lowercased())) &&
                    (engine == .codex || ["/mention","/new","/clear","/history","/copy","/resume","/help","/model"].contains(row.title))
                }
                // Preserve exact CLI commands even if a user installed a namesake.
                let exact = "/" + query.lowercased()
                rows = commands.filter { $0.title == exact } + rows + commands.filter { $0.title != exact }
            }
            if next.marker == "/", !browse, "schedule".hasPrefix(query.lowercased()) {
                let schedule = CodexSuggestion(title:"/schedule",detail:String(localized:"Schedule a task"),
                                               symbol:"clock",action:.command("schedule"))
                rows.insert(schedule,at:query.isEmpty ? min(1,rows.count) : 0)
            }
            if next.marker == "/" || engine != .codex {
                if rows.isEmpty { dismiss() }
                return
            }
        }
        let url = folder?.directory ?? CodexServer.workspace
        func appendSkills(_ skills: [CodexSkill]) {
            rows += skills.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
                .map { .init(title:String(next.marker) + $0.name, detail:"Codex", symbol:"sparkles", action:.skill($0)) }
        }
        if next.marker != "@", let cached, cached.0 == url { appendSkills(cached.1); return }
        loading = true
        lookup = Task { [weak self] in
            do {
                try await Task.sleep(for:.milliseconds(190))
                if next.marker == "@" {
                    var results = [CodexSuggestion]()
                    if let chats {
                        do { results = try await chats(query) }
                        catch { try Task.checkCancellation(); self?.problem = error.localizedDescription }
                    }
                    try Task.checkCancellation()
                    self?.rows = results
                    if let folder {
                        let files = try await CodexSuggestion.files(in:folder,query:query)
                        try Task.checkCancellation()
                        self?.rows = Array(files.prefix(3)) + results + files.dropFirst(3)
                    } else if engine != .richer {
                        self?.rows.append(.init(title:String(localized:"Choose a workspace…"),detail:"",symbol:"folder.badge.plus",action:.attach))
                    }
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

    @discardableResult func replace(_ replacement: String, vm: InputViewModel) -> Bool {
        guard let token, snapshot == vm.inputText, let range = Range(token.range, in:snapshot) else { dismiss(); return false }
        let newText = snapshot.replacingCharacters(in:range,with:replacement)
        let editor = self.editor
        let useEditor = editor?.string == snapshot && editor?.hasMarkedText() == false
        dismiss()
        if useEditor, let editor {
            editor.insertText(replacement,replacementRange:token.range)
            editor.window?.makeFirstResponder(editor)
        } else { vm.inputText = newText }
        return true
    }

    static func reference(_ path: String) -> String {
        if path.contains(where:\.isWhitespace) || path.contains("\"") {
            return "@\"" + path.replacingOccurrences(of:"\\",with:"\\\\").replacingOccurrences(of:"\"",with:"\\\"") + "\" "
        }
        return "@" + path + " "
    }
}

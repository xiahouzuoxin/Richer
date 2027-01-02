import AppKit
import Observation

struct CodexToken: Equatable {
    let marker: Character
    let query: String
    let range: NSRange

    static func parse(_ text: String, selection: NSRange) -> Self? {
        guard selection.length == 0, let end = Range(selection, in:text)?.lowerBound else { return nil }
        let left = text[..<end].suffix(258)
        let start = left.lastIndex(where: \.isWhitespace).map { text.index(after:$0) } ?? left.startIndex
        guard start < end, "/@$".contains(text[start]), text[start] != "/" || start == text.startIndex else { return nil }
        let token = text[start..<end]
        guard token.utf8.count <= 256, !token.contains("\""),
              text[start] != "/" || !token.dropFirst().contains("/") else { return nil }
        if text[start] == "@", !InlineMention.canStart(in:text,at:start) { return nil }
        if text[start] == "@", token.dropFirst().contains(where:InlineMention.isSeparator) { return nil }
        let right = text[end...].firstIndex(where:InlineMention.isSeparator) ?? text.endIndex
        return Self(marker:text[start],query:String(token.dropFirst()),range:NSRange(start..<right,in:text))
    }
}

extension AgentEngine {
    var mention: String { "@" + (self == .claudeCode ? "Claude" : title) }

    static func mentioned(in text:String) -> AgentEngine? {
        InlineMention.parse(text).compactMap(\.agent).first
    }
}

// The picker, draft and transcript must agree on which @ belongs to a token.
struct InlineMention {
    let range:NSRange
    let text:String
    var agent:AgentEngine? { AgentEngine.allCases.first { $0.mention.caseInsensitiveCompare(text) == .orderedSame } }

    static func canStart(in text:String, at start:String.Index) -> Bool {
        guard start != text.startIndex else { return true }
        let previous = text[text.index(before:start)]
        return previous.isWhitespace
    }

    static func isSeparator(_ c:Character) -> Bool {
        c.isWhitespace || "，。！？；：、,!?;:（）【】()[]{}".contains(c)
    }

    private static let pattern = try! NSRegularExpression(pattern:#"@(?:"(?:[^"\\]|\\.)*"|[^\s"@，。！？；：、,!?;:（）【】()\[\]{}]+)"#)
    static func parse(_ text:String) -> [Self] {
        guard text.utf8.contains(64) else { return [] }
        return pattern.matches(in:text,range:NSRange(location:0,length:text.utf16.count)).compactMap { match in
            guard let r = Range(match.range,in:text), canStart(in:text,at:r.lowerBound),
                  r.upperBound == text.endIndex || isSeparator(text[r.upperBound]) else { return nil }
            return Self(range:match.range,text:String(text[r]))
        }
    }

    static func redactingChats(_ text:String, names:[String]) -> String {
        guard !names.isEmpty else { return text }
        let tokens = Set(names.map(token))
        var result = text
        for hit in parse(text).reversed() where tokens.contains(hit.text) {
            if let range = Range(hit.range,in:result) { result.replaceSubrange(range,with:"[chat]") }
        }
        return result
    }

    static func token(_ name:String) -> String {
        let plain = "@" + name
        if !name.contains("\""), parse(plain).first?.text == plain, AgentEngine.mentioned(in:plain) == nil { return plain }
        return "@\"" + name.replacingOccurrences(of:"\\",with:"\\\\").replacingOccurrences(of:"\"",with:"\\\"") + "\""
    }

    func removing(from source:String) -> String {
        guard var r = Range(range,in:source) else { return source }
        if r.upperBound < source.endIndex && source[r.upperBound] == " " &&
            (r.lowerBound == source.startIndex || source[source.index(before:r.lowerBound)].isWhitespace) {
            r = r.lowerBound..<source.index(after:r.upperBound)
        }
        return source.replacingCharacters(in:r,with:"").trimmingCharacters(in:.whitespacesAndNewlines)
    }
}

struct CodexSuggestion: Identifiable {
    enum Action {
        case agent(AgentEngine), command(String), file(String), skill(CodexSkill), richer(Skill), plugin(UUID), chat(SessionSummary), attach
    }
    let title: String
    let detail: String
    let symbol: String
    let action: Action
    var id: String {
        switch action {
        case .chat(let row): row.id.uuidString
        case .richer(let skill): "skill." + skill.id
        case .plugin(let id): "tool." + id.uuidString
        default: title + "\n" + detail
        }
    }

    static let commands: [Self] = [
        ("model","Choose model"),("skills","Skills"),("mention","Attach files or folders"),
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
                               detail:skill.id == "dictionary" ? String(localized:"Tool plugin") : String(localized:"Skill"),symbol:skill.symbol,action:.richer(skill)))
        }
        for server in servers where server.available && (matches(server.name) || matches(server.displayName) || (server.plugin.map { $0.inProcess && matches($0.rawValue) } ?? false)) {
            result.append(Self(title:marker + server.displayName.replacingOccurrences(of:" ",with:"-"),
                               detail:String(localized:"Tool plugin"),symbol:server.icon,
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
                skills: @autoclosure () -> [Skill] = [], servers: @autoclosure () -> [MCPServer] = [], browse:Bool = false, agents:Bool = false, chats: (@MainActor (String) async throws -> [CodexSuggestion])? = nil) {
        let parsed = browse ? CodexToken(marker:"/",query:"",range:NSRange(location:selection.location,length:0))
                            : CodexToken.parse(text,selection:selection)
        guard let next = parsed else { dismiss(); return }
        let mentions = agents && next.marker == "@"
        guard next != token || snapshot != text || rootID != folder?.id else { return }
        dismiss()
        rootID = folder?.id
        token = next
        snapshot = text
        let query = next.query
        if mentions {
            for agent in AgentEngine.allCases where agent != engine &&
                agent.mention.dropFirst().lowercased().hasPrefix(query.lowercased()) {
                rows.append(.init(title:agent.mention,detail:String(localized:"This message only"),
                                  symbol:"arrow.up.forward.circle",action:.agent(agent)))
            }
        }
        if next.marker == "@" && folder == nil && chats == nil {
            if engine != .richer {
                rows.append(.init(title:String(localized:"Choose a workspace…"),detail:"",symbol:"folder.badge.plus",action:.attach))
            }
            if rows.isEmpty { dismiss() }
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
        let agentRows = next.marker == "@" ? rows : []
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
                    self?.rows = agentRows + results
                    if let folder {
                        let files = try await CodexSuggestion.files(in:folder,query:query)
                        try Task.checkCancellation()
                        self?.rows = agentRows + Array(files.prefix(3)) + results + files.dropFirst(3)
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
        var replacement = replacement
        if token.marker == "@", replacement.last == " ", snapshot[range.upperBound...].first == " " {
            replacement.removeLast()
        }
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
        InlineMention.token(path) + " "
    }
}

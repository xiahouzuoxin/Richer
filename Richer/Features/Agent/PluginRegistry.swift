import Foundation

// Only the app can register a native implementation or a trusted MCP profile.
// The raw PluginKind values and native UUIDs are persistent permission identities.
struct PluginDefinition {
    enum Source {
        case native(UUID), remote(MCPProfile), browser, shell, shortcut, desktop
    }
    let source: Source
    let title: String
    let icon: String
    let summary: String
}

enum PluginKind: String, Codable, CaseIterable, Identifiable {
    case web, browser, shortcut, cua, commander, shell, capture, captions, dictionary, richer
    var id: Self { self }
    var definition: PluginDefinition {
        switch self {
        case .web: Self.webDefinition
        case .browser: Self.browserDefinition
        case .shortcut: Self.shortcutDefinition
        case .cua: Self.cuaDefinition
        case .commander: Self.commanderDefinition
        case .shell: Self.shellDefinition
        case .capture: Self.captureDefinition
        case .captions: Self.captionsDefinition
        case .dictionary: Self.dictionaryDefinition
        case .richer: Self.richerDefinition
        }
    }
    var title: String { definition.title }
    var icon: String { definition.icon }
    var summary: String { definition.summary }
    var inProcess: Bool { if case .native = definition.source { return true }; return false }
    var isDesktop: Bool { if case .desktop = definition.source { return true }; return false }
    var profile: MCPProfile? {
        if case .remote(let profile) = definition.source { return profile }
        return nil
    }

    static let builtins: [MCPServer] = allCases.compactMap { kind in
        guard case .native(let id) = kind.definition.source else { return nil }
        var server = kind.preset()
        server.id = id
        return server
    }
    static let installable = allCases.filter { !$0.inProcess }

    private static let webDefinition = PluginDefinition(
        source:.remote(.parallel), title:String(localized:"Search & read the web"), icon:"globe",
        summary:String(localized:"Parallel · Search public information and read pages. Queries and URLs go to Parallel."))
    private static let browserDefinition = PluginDefinition(
        source:.browser, title:String(localized:"Browser automation"), icon:"safari",
        summary:String(localized:"Open visible Chrome tabs or interact with one site in a separate private session."))
    private static let shortcutDefinition = PluginDefinition(
        source:.shortcut, title:String(localized:"Apple Shortcuts"), icon:"square.stack.3d.up",
        summary:String(localized:"Choose a shortcut. Its actions may require confirmation."))
    private static let cuaDefinition = PluginDefinition(
        source:.desktop, title:"Cua Driver", icon:"macwindow",
        summary:String(localized:"Open apps, inspect windows and edit controls. Requires Accessibility access."))
    private static let commanderDefinition = PluginDefinition(
        source:.desktop, title:"Desktop Commander MCP", icon:"folder.badge.gearshape",
        summary:String(localized:"Read and edit files in one project. No shell access."))
    private static let shellDefinition = PluginDefinition(
        source:.shell, title:"Local Shell", icon:"terminal",
        summary:String(localized:"Run offline commands. New files are temporary by default. Changes to your files require confirmation."))
    private static let captureDefinition = PluginDefinition(
        source:.native(UUID(uuidString:"15D79260-02E5-4338-90AD-2AD9F6703D00")!), title:String(localized:"Capture"), icon:"camera.viewfinder",
        summary:String(localized:"Capture an image or read text from a display, window or region. Recognize text in attachments."))
    private static let captionsDefinition = PluginDefinition(
        source:.native(UUID(uuidString:"15D79260-02E5-4338-90AD-2AD9F6703D01")!), title:String(localized:"Captions"), icon:"captions.bubble",
        summary:String(localized:"Control live captions, translate speech in segments and share recent text with permission."))
    private static let dictionaryDefinition = PluginDefinition(
        source:.native(UUID(uuidString:"15D79260-02E5-4338-90AD-2AD9F6703D02")!), title:String(localized:"Dictionary"), icon:"book",
        summary:String(localized:"Look up words in the configured dictionary."))
    private static let richerDefinition = PluginDefinition(
        source:.native(UUID(uuidString:"15D79260-02E5-4338-90AD-2AD9F6703D03")!), title:"Richer", icon:"bubble.left.and.text.bubble.right",
        summary:String(localized:"Read saved chats and app information, and manage scheduled tasks. Temporary chats stay private."))
}

extension MCPServer {
    var icon: String { plugin?.icon ?? (local ? "terminal" : "network") }
}

// A snapshot contains metadata only. Live permissions are checked at use time.
struct PluginRegistry: Equatable {
    let skills: [Skill]
    let servers: [MCPServer]

    static func enabledSkills(_ skills:[Skill]) -> [Skill] { skills.filter(\.enabled) }
    var pickerTools: [MCPServer] { servers.filter { $0.plugin != .dictionary } }
    var names: [String] {
        skills.compactMap { $0.enabled && $0.id != "dictionary" ? $0.displayName : nil } + servers.map(\.displayName)
    }

    func tools(selected id:UUID?, materials:[Material]) throws -> [MCPServer] {
        guard let id else { return servers }
        guard let selected = servers.first(where:{ $0.id == id }) else {
            throw TaskIssue(String(localized:"Plugin unavailable. Choose another plugin or Ask."))
        }
        return [selected] + servers.filter { $0.id != id && $0.supportsReferences(materials) }
    }

    func candidates(for items:[Material]) -> [Skill] {
        skills.filter { skill in
            skill.enabled && !skill.isLookup && max(1,items.count) >= skill.minItems &&
                items.allSatisfy { skill.types.contains($0.type) }
        }
    }

    // Each settings view retains only its most recent decode.
    // Sharing a snapshot does not cache grants, native access or running clients.
    final class Cache {
        private var last: (data:Data, rows:[MCPServer]?)?
        func rows(_ data:Data) -> [MCPServer]? {
            if let last, last.data == data { return last.rows }
            let rows = decode(data)
            last = (data,rows)
            return rows
        }
    }

    static func connections(_ data:Data) -> [MCPServer] {
        decode(data)?.filter(\.available) ?? []
    }

    // Preserve malformed settings for recovery, but never expose them for execution.
    static func decode(_ data:Data) -> [MCPServer]? {
        if data.isEmpty { return [] }
        guard let rows = try? JSONDecoder().decode([MCPServer].self,from:data) else { return nil }
        var ids = Set(PluginKind.builtins.map(\.id))
        guard rows.allSatisfy({ $0.plugin?.inProcess != true && ids.insert($0.id).inserted }) else { return nil }
        return rows
    }
}

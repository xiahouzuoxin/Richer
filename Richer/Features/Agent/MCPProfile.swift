import Foundation

// Host-owned policy for a pinned remote MCP endpoint. An imported server
// cannot opt in by copying a display name, URL or tool annotations.
struct MCPProfile {
    typealias Object = MCPClient.Object
    struct Rule {
        var publicURLs: String?
        var maxURLs = 4
        var parallelExcerptBytes: Int?
    }
    let endpoint: String
    let rules: [String:Rule]

    static let parallel = MCPProfile(
        endpoint:"https://mcp.parallel.ai/mcp?tools=web_search,web_fetch",
        rules:["web_search":Rule(parallelExcerptBytes:2200),
               "web_fetch":Rule(publicURLs:"urls",parallelExcerptBytes:16000)])

    func catalog(_ tools:[MCPTool]) -> [MCPTool] {
        tools.filter { rules[$0.name] != nil }
    }

    func requireTools(_ tools:[MCPTool]) throws {
        guard tools.count == rules.count, Set(tools.map(\.name)) == Set(rules.keys) else {
            throw TaskIssue("Required MCP tools unavailable.")
        }
    }

    func validate(_ name:String, _ args:Object) throws {
        guard let rule = rules[name] else { throw ToolFailure("Unknown MCP tool.") }
        if let key = rule.publicURLs {
            guard let urls = args[key] as? [String], !urls.isEmpty, urls.count <= rule.maxURLs else {
                throw ToolFailure("Read between one and \(rule.maxURLs) URLs.")
            }
            for url in urls { _ = try PluginKind.publicHost(url) }
        }
    }

    func result(_ name:String, _ reply:Object) -> Object {
        guard reply["isError"] as? Bool != true, let bytes = rules[name]?.parallelExcerptBytes else { return reply }
        // Avoid passing duplicate markdown, request IDs and large service metadata into the model.
        let rows = (reply["structuredContent"] as? Object)?["results"] as? [Object]
        guard let rows, !rows.isEmpty else { return reply }
        let compact = rows.prefix(8).compactMap { row -> String? in
            guard let url = row["url"] as? String else { return nil }
            let title = row["title"] as? String ?? ""
            let date = row["publish_date"] as? String ?? ""
            let text = row["full_content"] as? String ?? (row["excerpts"] as? [String])?.joined(separator:"\n") ?? ""
            return "\(title) \(date)\n\(url)\n" + AgentContext.excerpt(text,bytes:bytes)
        }
        guard !compact.isEmpty else { return reply }
        return ["content":[["type":"text","text":compact.joined(separator:"\n\n")]]]
    }
}

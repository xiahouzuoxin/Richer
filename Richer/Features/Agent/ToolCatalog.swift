import Foundation

/// Keep large service catalogs addressable without replaying every schema.
/// Pages are local metadata only. They grant no execution rights.
enum ToolCatalog {
    static let limit = 16_384
    static let selector = "inspect_page"

    static func prepare(_ specs: [MCPTool], client: MCPClient, start: Int) throws -> [(MCPClient,MCPTool,FunctionSpec)] {
        var pending: [(MCPClient,MCPTool,FunctionSpec)] = []
        for spec in specs {
            guard start + pending.count < 128 else { break }
            guard spec.schema.utf8.count < 24000 else { continue }
            let suffix = spec.name.replacingOccurrences(of: "[^a-zA-Z0-9_-]", with:"_",options:.regularExpression)
            let name = "t\(start + pending.count)_" + suffix.prefix(55)
            let fn = try FunctionSpec(discovered:String(name),hint:String(spec.hint.prefix(450)),json:spec.schema)
            pending.append((client,spec,fn))
        }
        return pending
    }

    static func summary(start: Int, offered: Int, total: Int) -> String {
        let result = offered == 0 ? "No tools." : "Tools t\(start)_ to t\(start+offered-1)_."
        guard total > offered else { return result }
        return result + " \(total-offered) omitted by catalog or schema limits."
    }

    static func pages(_ specs: [FunctionSpec]) -> [[FunctionSpec]] {
        var pages = [[FunctionSpec]]()
        var page = [FunctionSpec]()
        var bytes = 0
        for spec in specs {
            let cost = spec.name.utf8.count + spec.hint.utf8.count + spec.schema.utf8.count + 64
            if !page.isEmpty && bytes + cost > limit {
                pages.append(page)
                page = []
                bytes = 0
            }
            bytes += cost
            page.append(spec)
        }
        if !page.isEmpty { pages.append(page) }
        return pages
    }

    static func menu(_ pages: [[FunctionSpec]], selected: Int) -> [FunctionSpec] {
        guard pages.count > 1 else { return pages.first ?? [] }
        let current = min(max(0,selected), pages.count - 1)
        let others = pages.indices.filter { $0 != current }
        let choices = others.map(String.init).joined(separator:",")
        let index = others.map { i in
            "\(i): " + pages[i].map(\.name).joined(separator:",")
        }.joined(separator:"\n")
        let spec = FunctionSpec(name:selector, hint:"Load another page before calling its functions:\n" + index,
            schema:#"{"type":"object","properties":{"page":{"type":"integer","enum":[\#(choices)]}},"required":["page"],"additionalProperties":false}"#)
        return pages[current] + [spec]
    }
}

import Foundation

/// Keep large service catalogs addressable without replaying every schema.
/// Pages are local metadata only. They grant no execution rights.
enum ToolCatalog {
    static let limit = 16_384
    static let selector = "inspect_page"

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

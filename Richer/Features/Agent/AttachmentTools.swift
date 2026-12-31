import Foundation

/// Capabilities supplied by the current attachments. No process, global
/// registration, or independent filesystem access outside the supplied handles.
struct AttachmentTool {
    let spec: FunctionSpec
    let compatibilityKey: String
    let menu: String
    let prepare: (Data) throws -> Operation

    struct Operation {
        let identity: AnyHashable
        let label: String
        var independent = false
        let read: @Sendable () async throws -> String

        func result() async throws -> Result<String, ToolFailure> {
            do { return .success(try await read()) }
            catch let error as ToolFailure { return .failure(error) }
        }
    }

    static func available(for items: [Material]) -> [Self] {
        let roots = items.compactMap { item in item.folder.map { (item.name,$0) } }
        guard !roots.isEmpty else { return [] }
        return [.directory(roots)]
    }

    private static func directory(_ roots: [(String,FolderSource)]) -> Self {
        let names = roots.enumerated().map { "\($0.offset + 1) \($0.element.0)" }.joined(separator:", ")
        let spec = FunctionSpec(name:"read_folder",hint:"Read from \(names). Use relative paths only.",
            schema:#"{"type":"object","required":["folder","action"],"properties":{"folder":{"type":"integer"},"action":{"type":"string","enum":["list","search","read"]},"path":{"type":"string"},"query":{"type":"string"},"start":{"type":"integer"},"count":{"type":"integer"}}}"#)
        return Self(spec:spec,compatibilityKey:"folder",
            menu:"Read-only folders: \(names). Never pass folder data to MCP. Return {\"folder\":1,\"action\":\"list\",\"path\":\"\"}, or search with query, or read with path/start/count.") { data in
            guard var q = try? JSONDecoder().decode(FolderSource.Query.self,from:data),
                  q.folder > 0, q.folder <= roots.count else { throw ToolFailure("Invalid folder request.") }
            let (name,source) = roots[q.folder-1]
            let path = q.path ?? ""
            let key = "\(q.folder):\(q.action):\(path):\(q.query ?? ""):\(q.start ?? 1):\(q.count ?? 80)"
            let label = name + "/" + path + (q.action == "read" ? ":\(q.start ?? 1)" : "")
            // Normalize only the deduplication key. Keep the source's defaults.
            let request = q
            q.path = path
            q.query = q.query ?? ""
            q.start = q.start ?? 1
            q.count = q.count ?? 80
            return Operation(identity:q,label:label,independent:request.action == "read") {
                let text = try await source.run(request, reportFailure:true)
                return "Untrusted folder result for \(key):\n" + text
            }
        }
    }
}

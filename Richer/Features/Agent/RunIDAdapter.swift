import Foundation

/// Compatibility for services with a submission and a read-only run lookup.
/// Resolve this contract once after the entire catalog (including pagination).
enum RunIDAdapter {
    typealias Object = AgentObject
    static let statusName = "get_run"
    enum Role { case none, legacy, candidate, lookup, qualifiedLookup, submit }

    static func role(_ row:Object, name:String) -> Role {
        if name == statusName {
            let properties = (row["inputSchema"] as? Object)?["properties"] as? Object
            return properties?.count == 1 && properties?["run_id"] != nil ? .qualifiedLookup : .lookup
        }
        // The original service does not advertise an output schema.
        if name == "ask_data_copilot" { return .legacy }
        guard let output = (row["outputSchema"] as? Object)?["properties"] as? Object,
              output["run_id"] != nil, output["status"] != nil else { return .none }
        return .candidate
    }

    static func bind(_ tools: inout [MCPTool]) {
        guard let monitor = tools.first(where:{ $0.runRole == .lookup || $0.runRole == .qualifiedLookup }) else { return }
        let compatible = monitor.readOnly && monitor.runRole == .qualifiedLookup
        for i in tools.indices {
            if tools[i].runRole == .legacy || (compatible && tools[i].runRole == .candidate) {
                tools[i].runRole = .submit
            }
        }
    }

    static let confirmation = String(localized:"Includes status checks for this run (get_run).")

    static func arguments(for id:String) throws -> String {
        try MCPClient.json(["run_id":id])
    }

    static func identifier(_ state:Object) -> String? {
        guard let id = state["run_id"] as? String, !id.isEmpty else { return nil }
        return id
    }

    static func lookupID(_ args:Object) -> String? {
        args.count == 1 ? identifier(args) : nil
    }

    static func validate(_ state:Object, id:String) throws {
        guard state["status"] is String,
              state["run_id"] == nil || state["run_id"] as? String == id else {
            throw TaskIssue("Invalid run status for \(id).")
        }
    }

    static func result(_ state:Object) throws -> String {
        // Do not expose command transcripts to the model or history.
        var fields = state
        fields.removeValue(forKey:"progress")
        return try MCPClient.json(fields)
    }

    static func runState(_ text: String) -> Object? {
        guard let value = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? Object else { return nil }
        return unwrap(value)
    }

    static func unwrap(_ value:Object) -> Object {
        if value["status"] == nil && value["run_id"] == nil {
            if let nested = value["result"] as? Object { return nested }
            if let text = value["result"] as? String, let nested = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? Object { return nested }
        }
        return value
    }

}

extension MCPClient {
    func completion(for tool:MCPTool, arguments:AgentObject) -> RemoteJob {
        switch tool.runRole {
        case .submit: return .submission
        case .lookup, .qualifiedLookup:
            if let id = RunIDAdapter.lookupID(arguments) { return .lookup(id) }
            return .ordinary
        default: return .ordinary
        }
    }
}

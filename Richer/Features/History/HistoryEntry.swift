import Foundation
import SwiftData

enum HistoryKind: String, Codable {
    case refine
    case translate
    case reply
    case dictionary
    case agent
}

@Model
final class HistoryEntry {
    @Attribute(.unique) var id: UUID
    var timestamp: Date
    var kindRaw: String
    var originalText: String
    var resultText: String
    /// Refine operation identifier; translate uses an ISO language code.
    var modeOrTargetLang: String
    var providerLabel: String
    var modelID: String
    var refineOptionsData: Data?
    var replyContext: String?
    // Optional columns allow lightweight migration of existing one-turn entries.
    var transcript: Data?
    var destinationID: Data?
    var turnCount: Int?
    var displayTitle: String?
    var customTitle: String?
    var pinnedAt: Date?
    var agentKey: String?
    var searchText: String = ""

    func updateSummary(_ turns: [ChatSession.Turn]) {
        let first = turns.first
        let question = first?.question ?? originalText
        let fallback = first?.attachments.first ?? modeOrTargetLang
        displayTitle = String((question.isEmpty ? fallback : question).prefix(100)).components(separatedBy: .newlines).first
        agentKey = turns.last?.agentID ?? AgentEngine.allCases.first(where: { $0.title == providerLabel })?.rawValue ?? "richer"
        var index = (customTitle ?? "") + "\n" + providerLabel
        func append(_ value: String) {
            index.append("\n")
            index.append(value)
        }
        if turns.isEmpty {
            append(originalText)
            append(resultText)
        }
        for turn in turns {
            append(turn.question)
            append(turn.answer)
            append(turn.attachments.joined(separator: " "))
            append(turn.skill)
            append(turn.model)
        }
        searchText = index.lowercased()
    }

    func conversation() throws -> [ChatSession.Turn] {
        if let transcript { return try JSONDecoder().decode([ChatSession.Turn].self, from: transcript) }
        let skillID = kind == .agent ? modeOrTargetLang : kind.rawValue
        return [.init(id: id, question: originalText, attachments: [], skill: skillID == "free" ? "Ask Richer" : skillID,
                      skillID: skillID, model: modelID, target: modeOrTargetLang,
                      notes: replyContext ?? "", answer: resultText)]
    }

    var refineOptions: RefineOptions {
        if let data = refineOptionsData,
           let options = try? JSONDecoder().decode(RefineOptions.self, from: data) { return options }
        return RefineOptions(storedMode: modeOrTargetLang)
    }

    var kind: HistoryKind {
        get { HistoryKind(rawValue: kindRaw) ?? .refine }
        set { kindRaw = newValue.rawValue }
    }

    init(
        id: UUID = UUID(),
        timestamp: Date = .now,
        kind: HistoryKind,
        originalText: String,
        resultText: String,
        modeOrTargetLang: String,
        providerLabel: String,
        modelID: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.kindRaw = kind.rawValue
        self.originalText = originalText
        self.resultText = resultText
        self.modeOrTargetLang = modeOrTargetLang
        self.providerLabel = providerLabel
        self.modelID = modelID
    }
}

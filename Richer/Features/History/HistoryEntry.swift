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
    // Archive-only column for existing stores.
    var replyContext: String?
    // Optional columns allow lightweight migration of existing one-turn entries.
    var transcript: Data?
    @Relationship(deleteRule:.cascade, inverse:\HistoryImage.owner)
    var images: [HistoryImage]?

    var imageData: [String:Data] {
        var data = [String:Data]()
        for image in images ?? [] { data[image.key] = image.bytes }
        return data
    }

    nonisolated static func decode(_ data:Data, images:[String:Data]) throws -> [ChatSession.Turn] {
        var turns = try JSONDecoder().decode([ChatSession.Turn].self, from:data)
        for i in turns.indices {
            let key = turns[i].id.uuidString
            if let inputs = turns[i].inputs {
                turns[i].inputs = inputs.enumerated().compactMap { j, input in
                    if !input.data.isEmpty { return input } // 0.4.0 inline representation
                    guard let bytes = images[key + "/i/\(j)"] else { return nil }
                    return .init(data:bytes, ocrOnly:input.ocrOnly, localPath:input.localPath)
                }
            }
            if let pictures = turns[i].pictures {
                turns[i].pictures = pictures.enumerated().compactMap { j, picture in
                    picture.isEmpty ? images[key + "/o/\(j)"] : picture
                }
            }
        }
        return turns
    }
    var destinationID: Data?
    var turnCount: Int?
    var displayTitle: String?
    var customTitle: String?
    var pinnedAt: Date?
    var agentKey: String?
    var searchText: String = ""

    static func initialTitle(_ first: ChatSession.Turn?, original: String, fallback: String) -> String {
        let text = (first?.question ?? original).prefix(100)
        if let line = text.split(whereSeparator: \.isNewline).first(where: { !$0.allSatisfy(\.isWhitespace) }) {
            return line.trimmingCharacters(in: .whitespaces)
        }
        return String((first?.attachments.first ?? first?.imageNames?.first ?? fallback).prefix(100))
    }

    func updateSummary(_ turns: [ChatSession.Turn], index prepared: String? = nil) {
        displayTitle = Self.initialTitle(turns.first, original:originalText, fallback:modeOrTargetLang)
        agentKey = turns.last?.engine?.rawValue ?? AgentEngine.allCases.first(where: { $0.title == providerLabel })?.rawValue ?? "richer"
        searchText = prepared ?? Self.index(turns, title:customTitle, provider:providerLabel, original:originalText, result:resultText)
    }

    nonisolated static func index(_ turns:[ChatSession.Turn], title:String?, provider:String,
                                  original:String, result:String) -> String {
        var value = (title ?? "") + "\n" + provider
        var capacity = 0
        for turn in turns {
            capacity += turn.question.utf8.count + turn.answer.utf8.count + 48
            if capacity >= 2_000_000 { break }
        }
        value.reserveCapacity(min(2_000_000,capacity))
        func field(_ text:String) {
            value.append("\n")
            value.append(text)
        }
        if turns.isEmpty { field(original); field(result) }
        for turn in turns {
            field(turn.indexedQuestion)
            field(turn.answer)
            field(turn.attachments.isEmpty ? "" : turn.attachments.joined(separator:" "))
            if let names = turn.imageNames { field(names.joined(separator:" ")) }
            field(turn.skillLabel)
            field(turn.model)
            field(turn.engine?.title ?? "")
            field(turn.reportedModel ?? "")
        }
        return value.lowercased()
    }

    func conversation(includeImages:Bool = true) throws -> [ChatSession.Turn] {
        if let transcript { return try Self.decode(transcript, images:includeImages ? imageData : [:]) }
        let skillID = kind == .agent ? modeOrTargetLang : kind.rawValue
        return [.init(id: id, question: originalText, attachments: [], skill: skillID == "free" ? "Ask" : skillID,
                      skillID: skillID, model: modelID, target: modeOrTargetLang,
                      answer: resultText, finishedAt:timestamp)]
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

// Turn IDs are immutable. A text follow-up never rewrites the bytes of old media.
@Model final class HistoryImage {
    var key: String
    @Attribute(.externalStorage) var bytes: Data
    var owner: HistoryEntry?
    init(key:String, bytes:Data) {
        self.key = key
        self.bytes = bytes
    }
}

// No managed objects cross isolation boundaries. Branches share turn IDs,
// so the owning conversation is part of every media lookup.
struct HistoryMedia: Sendable {
    let container:ModelContainer
    let ownerID:UUID

    func bytes(_ key:String) -> Data? {
        let owner = ownerID
        let context = ModelContext(container)
        var query = FetchDescriptor<HistoryImage>(predicate:#Predicate { $0.key == key && $0.owner?.id == owner })
        query.fetchLimit = 1
        return try? context.fetch(query).first?.bytes
    }

    func load(_ key:String) async -> Data? {
        guard !Task.isCancelled else { return nil }
        return bytes(key)
    }
}

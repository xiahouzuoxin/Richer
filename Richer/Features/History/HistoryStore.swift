import CryptoKit
import Foundation
import SwiftData

@MainActor
enum HistoryWriter {
    nonisolated static let retentionChanged = Notification.Name("richer.historyRetentionChanged")
    nonisolated static let retentionKey = "richer.historyRetentionDays"

    static func prune(_ context: ModelContext, days: Int = UserDefaults.standard.integer(forKey: retentionKey),
                      now: Date = .now) throws {
        guard days > 0, let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: now) else { return }
        let expired = #Predicate<HistoryEntry> { $0.timestamp <= cutoff }
        try context.delete(model: HistoryEntry.self, where: expired)
        try context.save()
    }

    // Bind history to the connection without persisting URLs or credential references.
    static func destination(_ provider: ProviderConfig) -> Data {
        let fields = [provider.id.uuidString, provider.kind.rawValue, provider.baseURL, provider.keychainKeyId ?? ""]
        return Data(SHA256.hash(data: Data(fields.joined(separator: "\u{0}").utf8)))
    }

    static func record(
        in context: ModelContext,
        kind: HistoryKind,
        original: String,
        result: String,
        modeOrTargetLang: String,
        provider: ProviderConfig,
        refineOptions: RefineOptions? = nil,
        replyContext: String? = nil, chat: ChatSession? = nil
    ) {
        let turns = chat?.turns ?? []
        let id = chat?.id ?? UUID()
        let entry: HistoryEntry
        if turns.count > 1 {
            // Do not recreate a deleted or expired transcript on the next follow-up.
            let query = FetchDescriptor<HistoryEntry>(predicate: #Predicate { $0.id == id })
            guard let saved = try? context.fetch(query).first else { return }
            entry = saved
            entry.timestamp = .now
            entry.resultText = result
            entry.providerLabel = provider.label
            entry.modelID = provider.defaultModel
            entry.kind = kind
            entry.modeOrTargetLang = modeOrTargetLang
        } else {
            entry = HistoryEntry(
                id: id, kind: kind, originalText: original, resultText: result,
                modeOrTargetLang: modeOrTargetLang, providerLabel: provider.label, modelID: provider.defaultModel
            )
            context.insert(entry)
        }
        if !turns.isEmpty {
            entry.transcript = try? JSONEncoder().encode(turns)
            entry.turnCount = turns.count
            entry.destinationID = destination(provider)
        }
        if let refineOptions {
            entry.refineOptionsData = try? JSONEncoder().encode(refineOptions)
        }
        entry.replyContext = replyContext
        do { try context.save() } catch { NSLog("Richer history save failed: %@", error.localizedDescription) }
    }
}

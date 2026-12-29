import CryptoKit
import Foundation
import SwiftData

@MainActor
enum HistoryWriter {
    nonisolated static let retentionChanged = Notification.Name("richer.historyRetentionChanged")
    nonisolated static let changed = Notification.Name("richer.sessionsChanged")
    nonisolated static let enabledKey = "richer.saveSessions"
    nonisolated static let toolsKey = "richer.saveTools"
    nonisolated static let referencesKey = "richer.saveReferences"
    nonisolated static let retentionKey = "richer.historyRetentionDays"

    static func prune(_ context: ModelContext, days: Int = UserDefaults.standard.integer(forKey: retentionKey),
                      now: Date = .now) throws {
        guard days > 0, let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: now) else { return }
        let expired = #Predicate<HistoryEntry> { $0.timestamp <= cutoff }
        try context.delete(model: HistoryEntry.self, where: expired)
        try context.save()
        NotificationCenter.default.post(name: changed, object: nil)
    }

    // Bind history to the connection without persisting URLs or credential references.
    static func destination(_ provider: ProviderConfig) -> Data {
        let fields = [provider.id.uuidString, provider.kind.rawValue, provider.baseURL, provider.keychainKeyId ?? ""]
        return Data(SHA256.hash(data: Data(fields.joined(separator: "\u{0}").utf8)))
    }

    static var offline = false
    private static var clearing = 0
    static func clear(_ context:ModelContext) throws {
        clearing &+= 1
        try context.delete(model:HistoryImage.self)
        try context.delete(model:HistoryEntry.self)
        try context.save()
        NotificationCenter.default.post(name:changed,object:nil)
    }

    static var savesChats: Bool { UserDefaults.standard.object(forKey:enabledKey) as? Bool != false }
    nonisolated static let floatingTemporaryKey = "richer.floatingTemporary"
    static var floatingTemporary: Bool {
        offline || !savesChats || UserDefaults.standard.object(forKey:floatingTemporaryKey) as? Bool != false
    }
    nonisolated static let imagesKey = "richer.saveChatImages"
    private static var writes: [UUID: (UUID, Task<Bool, Never>)] = [:]

    // Serialize only writers for the same chat (parallel branches can finish together).
    // SwiftData model access stays on its owning actor. No model crosses the boundary.
    @discardableResult static func record(
        in context: ModelContext,
        kind: HistoryKind,
        original: String,
        result: String,
        modeOrTargetLang: String,
        provider: ProviderConfig,
        refineOptions: RefineOptions? = nil,
        replyContext: String? = nil, chat: ChatSession? = nil, promoteTemporary: Bool = false
    ) async -> Bool {
        guard !offline else { return false }
        let id = chat?.id ?? UUID()
        let token = UUID()
        let generation = clearing
        let previous = writes[id]?.1
        let task = Task { @MainActor () -> Bool in
            _ = await previous?.value
            let query = FetchDescriptor<HistoryEntry>(predicate: #Predicate { $0.id == id })
            do {
                let turns = chat?.turns ?? []
                let existing = try context.fetch(query).first
                guard promoteTemporary || turns.count <= 1 || existing != nil else { return false }
                let title = existing?.customTitle
                let paths = UserDefaults.standard.object(forKey: referencesKey) as? Bool != false
                let images = UserDefaults.standard.object(forKey: imagesKey) as? Bool != false
                let snapshot = try await encode(turns, title:title, provider:provider.label, original:original,
                                                result:result, paths:paths, images:images)
                guard generation == clearing, existing == nil || (existing?.isDeleted == false && existing?.modelContext != nil),
                      chat == nil || savesChats else { return false }
                let entry = existing ?? HistoryEntry(id:id, kind:kind, originalText:original,
                    resultText:result, modeOrTargetLang:modeOrTargetLang,
                    providerLabel:provider.label, modelID:provider.defaultModel)
                if existing == nil { context.insert(entry) }
                entry.timestamp = .now
                entry.resultText = result
                entry.providerLabel = provider.label
                entry.modelID = provider.defaultModel
                entry.kind = kind
                entry.modeOrTargetLang = modeOrTargetLang
                var additions = snapshot.media
                for image in entry.images ?? [] {
                    if additions.removeValue(forKey:image.key) == nil { context.delete(image) }
                }
                for (key, bytes) in additions {
                    let image = HistoryImage(key:key, bytes:bytes)
                    context.insert(image)
                    image.owner = entry
                }
                entry.transcript = snapshot.data
                entry.turnCount = turns.count
                entry.destinationID = destination(provider)
                entry.refineOptionsData = try refineOptions.map { try JSONEncoder().encode($0) }
                entry.updateSummary(turns, index: title == entry.customTitle ? snapshot.index : nil)
                entry.replyContext = replyContext
                try context.save()
                NotificationCenter.default.post(name: changed, object: nil)
                return true
            } catch {
                NSLog("[Richer] Could not save conversation: %@", error.localizedDescription)
                return false
            }
        }
        writes[id] = (token, task)
        let stored = await task.value
        if writes[id]?.0 == token { writes[id] = nil }
        return stored
    }

    private nonisolated static func encode(_ turns:[ChatSession.Turn], title:String?, provider:String,
        original:String, result:String, paths:Bool, images:Bool) async throws -> (data:Data?, index:String, media:[String:Data]) {
        var media = [String:Data]()
        let clean = turns.map { turn in
            var saved = turn
            saved.liveExcerpt = nil
            if !images { saved.inputs = nil }
            if !paths {
                saved.fileReferences = nil
                saved.inputs = saved.inputs?.map { .init(data:$0.data, ocrOnly:$0.ocrOnly, localPath:nil) }
            }
            let key = turn.id.uuidString
            saved.inputs = saved.inputs?.enumerated().map { j, input in
                media[key + "/i/\(j)"] = input.data
                return .init(data:Data(), ocrOnly:input.ocrOnly, localPath:input.localPath)
            }
            saved.pictures = turn.pictures?.enumerated().map { j, picture in
                media[key + "/o/\(j)"] = picture
                return Data()
            }
            if let names = turn.imageNames {
                saved.attachments += names
                saved.imageNames = nil
            }
            return saved
        }
        let data = clean.isEmpty ? nil : try JSONEncoder().encode(clean)
        return (data, HistoryEntry.index(clean, title:title, provider:provider, original:original, result:result), media)
    }
}

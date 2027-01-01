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
    // Retain only one digest and identity, never another chat payload.
    private struct Checkpoint: Sendable {
        let revision: UUID
        let digest: SHA256.Digest
        let paths: Bool
        let images: Bool
    }
    private static var checkpoint: Checkpoint?
    private static var clearing = 0
    static func clear(_ context:ModelContext) throws {
        clearing &+= 1
        checkpoint = nil
        try context.delete(model:HistoryImage.self)
        try context.delete(model:HistoryEntry.self)
        try context.save()
        NotificationCenter.default.post(name:changed,object:nil)
    }

    static var savesChats: Bool { UserDefaults.standard.object(forKey:enabledKey) as? Bool != false }
    // Preserve an explicit preference from before the two windows shared this policy.
    nonisolated static let temporaryByDefaultKey = "richer.floatingTemporary"
    static var temporaryByDefault: Bool {
        offline || !savesChats || UserDefaults.standard.object(forKey:temporaryByDefaultKey) as? Bool == true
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
        await enqueue(in:context, kind:kind, original:original, result:result,
                      modeOrTargetLang:modeOrTargetLang, provider:provider, refineOptions:refineOptions,
                      replyContext:replyContext, chat:chat, promoteTemporary:promoteTemporary).value
    }

    // Reserve the writer synchronously before a stopped run can hand off to
    // another submission. The next save must never overtake the first.
    @discardableResult static func enqueue(
        in context: ModelContext,
        kind: HistoryKind,
        original: String,
        result: String,
        modeOrTargetLang: String,
        provider: ProviderConfig,
        refineOptions: RefineOptions? = nil,
        replyContext: String? = nil, chat: ChatSession? = nil, promoteTemporary: Bool = false
    ) -> Task<Bool,Never> {
        guard !offline else { return Task { false } }
        let id = chat?.id ?? UUID()
        let token = UUID()
        let generation = clearing
        let previous = writes[id]?.1
        // A non-blocking stop may outlive its window. SwiftData needs the
        // container, not just the context, to survive through the final save.
        let task = Task { @MainActor [container = context.container] () -> Bool in
            defer {
                withExtendedLifetime(container) {}
                if writes[id]?.0 == token { writes[id] = nil }
            }
            _ = await previous?.value
            let query = FetchDescriptor<HistoryEntry>(predicate: #Predicate { $0.id == id })
            do {
                let turns = chat?.turns ?? []
                let existing = try context.fetch(query).first
                guard promoteTemporary || turns.count <= 1 || existing != nil else { return false }
                let title = existing?.customTitle
                let paths = UserDefaults.standard.object(forKey: referencesKey) as? Bool != false
                let images = UserDefaults.standard.object(forKey: imagesKey) as? Bool != false
                let previousData: Data?
                if let checkpoint, checkpoint.revision == chat?.parentRevision,
                   checkpoint.paths == paths, checkpoint.images == images,
                   existing?.turnCount == turns.count - 1 {
                    previousData = existing?.transcript
                } else { previousData = nil }
                let snapshot = try await encode(turns, previous:previousData, digest:checkpoint?.digest, title:title, provider:provider.label, original:original,
                                                result:result, paths:paths, images:images, source:chat?.archive?.ownerID == chat?.id ? nil : chat?.archive)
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
                    guard let data = additions.removeValue(forKey:image.key) else { context.delete(image); continue }
                    if !data.isEmpty, chat?.reindexed.contains(image.key) == true { image.bytes = data }
                }
                for (key, bytes) in additions where !bytes.isEmpty {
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
                if paths {
                    for turn in turns.suffix(promoteTemporary ? turns.count : 1) where turn.outputDirectory != nil {
                        OutputLink.remember(turn)
                    }
                }
                if let digest = snapshot.digest, let chat {
                    checkpoint = Checkpoint(revision:chat.revision,digest:digest,paths:paths,images:images)
                }
                NotificationCenter.default.post(name: changed, object: nil)
                return true
            } catch {
                NSLog("[Richer] Could not save conversation: %@", error.localizedDescription)
                return false
            }
        }
        writes[id] = (token, task)
        return task
    }

    private nonisolated static func encode(_ turns:[ChatSession.Turn], previous:Data?, digest:SHA256.Digest?, title:String?, provider:String,
        original:String, result:String, paths:Bool, images:Bool, source:HistoryMedia?) async throws -> (data:Data?, index:String, media:[String:Data], digest:SHA256.Digest?) {
        var media = [String:Data]()
        let clean = turns.map { turn in
            var saved = turn
            saved.liveExcerpts = nil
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
        let data: Data?
        let track = clean.count >= 12
        if let previous, let digest, let last = clean.last,
           previous.first == 91, previous.last == 93, previous.count > 2,
           SHA256.hash(data:previous) == digest {
            // Array encoded by this process with identical privacy settings.
            // SwiftData still saves the complete, backwards-compatible JSON.
            var joined = previous
            joined.removeLast()
            joined.append(44)
            joined.append(try JSONEncoder().encode(last))
            joined.append(93)
            data = joined
        } else {
            data = clean.isEmpty ? nil : try JSONEncoder().encode(clean)
        }
        if let source {
            for (key,value) in media where value.isEmpty {
                guard let bytes = source.bytes(key) else { throw TaskIssue("Missing attachment.") }
                media[key] = bytes
            }
        }
        return (data, HistoryEntry.index(clean, title:title, provider:provider, original:original, result:result), media, track ? data.map { SHA256.hash(data:$0) } : nil)
    }
}

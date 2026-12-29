import Foundation
import SwiftData
import CryptoKit

enum HistoryStorage {
    static let locationKey = "richer.historyStoreURL"
    static let pendingKey = "richer.nextHistoryFolder"
    static let schema = Schema([HistoryEntry.self, HistoryImage.self])
    static var defaultURL: URL { ModelConfiguration(schema: schema).url }

    static func open(_ url: URL) throws -> ModelContainer {
        try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
        ])
    }

    // The instance lease is held and no writers have started. Copy logical records
    // rather than moving live SQLite journals or guessing external blob paths.
    static func launch(defaults: UserDefaults = .standard, fallback: URL = defaultURL,
                       failed: (Error) -> Void) throws -> ModelContainer {
        let custom = defaults.url(forKey: locationKey)
        if let custom, !FileManager.default.fileExists(atPath: custom.path) {
            throw CocoaError(.fileNoSuchFile)
        }
        let source = try open(custom ?? fallback)
        guard let folder = defaults.url(forKey: pendingKey) else { return source }
        defaults.removeObject(forKey: pendingKey)
        do {
            let directory = folder.appendingPathComponent("Richer History " + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                     attributes: [.posixPermissions: 0o700])
            var committed = false
            defer { if !committed { try? FileManager.default.removeItem(at: directory) } }
            let url = directory.appendingPathComponent("Richer.store")
            let target = try open(url)
            let writer = ModelContext(target)
            writer.autosaveEnabled = false
            let count = try each(source) { record in
                try record.insert(in: writer)
                try writer.save()
            }
            guard try ModelContext(target).fetchCount(FetchDescriptor<HistoryEntry>()) == count else {
                throw CocoaError(.fileWriteUnknown)
            }
            defaults.set(url, forKey: locationKey)
            committed = true
            return target
        } catch {
            failed(error)
            return source
        }
    }

    private struct Record: Codable {
        let id: UUID
        let timestamp: Date
        let kind: HistoryKind
        let original, result, mode, provider, model: String
        let options, destination, transcript: Data?
        let reply, title: String?
        let pinned: Date?
        let images: [String: Data]

        init(_ row: HistoryEntry) {
            id = row.id
            timestamp = row.timestamp
            kind = row.kind
            original = row.originalText
            result = row.resultText
            mode = row.modeOrTargetLang
            provider = row.providerLabel
            model = row.modelID
            options = row.refineOptionsData
            destination = row.destinationID
            transcript = row.transcript
            reply = row.replyContext
            title = row.customTitle
            pinned = row.pinnedAt
            images = row.imageData
        }

        func insert(in context: ModelContext) throws {
            let row = HistoryEntry(id: id, timestamp: timestamp, kind: kind, originalText: original,
                resultText: result, modeOrTargetLang: mode, providerLabel: provider, modelID: model)
            row.refineOptionsData = options
            row.destinationID = destination
            row.transcript = transcript
            row.replyContext = reply
            row.customTitle = title
            row.pinnedAt = pinned
            let turns = try row.conversation(includeImages: false)
            guard !turns.isEmpty, Set(turns.map(\.id)).count == turns.count else {
                throw CocoaError(.fileReadCorruptFile)
            }
            row.turnCount = turns.count
            row.updateSummary(turns)
            context.insert(row)
            for (key, bytes) in images {
                let image = HistoryImage(key: key, bytes: bytes)
                context.insert(image)
                image.owner = row
            }
        }
    }

    private static func each(_ container: ModelContainer, visit: (Record) throws -> Void) throws -> Int {
        let context = ModelContext(container)
        let ids = try context.fetchIdentifiers(FetchDescriptor<HistoryEntry>())
        for id in ids {
            try autoreleasepool {
                guard let entry = context.model(for: id) as? HistoryEntry else { throw CocoaError(.fileReadUnknown) }
                try visit(Record(entry))
            }
        }
        return ids.count
    }

    // Versioned, length-prefixed property lists keep export memory proportional to
    // one conversation. The digest covers the entire stream, including its length fields.
    private static let header = Data("RicherHistory/1\n".utf8)
    static func export(_ container: ModelContainer, to url: URL) throws -> Int {
        let fm = FileManager.default
        let temp = url.deletingLastPathComponent().appendingPathComponent("." + UUID().uuidString)
        guard fm.createFile(atPath: temp.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteNoPermission)
        }
        defer { try? fm.removeItem(at: temp) }
        let file = try FileHandle(forWritingTo: temp)
        var digest = SHA256()
        func write(_ data: Data) throws {
            digest.update(data: data)
            try file.write(contentsOf: data)
        }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try write(header)
        let count = try each(container) { record in
            let data = try encoder.encode(record)
            try write(withUnsafeBytes(of: UInt64(data.count).bigEndian) { Data($0) })
            try write(data)
        }
        try file.write(contentsOf: Data(digest.finalize()))
        try file.close()
        if fm.fileExists(atPath: url.path) {
            _ = try fm.replaceItemAt(url, withItemAt: temp)
        } else { try fm.moveItem(at: temp, to: url) }
        return count
    }

    static func restore(_ container: ModelContainer, from url: URL) throws -> (added: Int, skipped: Int) {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let size = try file.seekToEnd()
        try file.seek(toOffset: 0)
        let corrupt = CocoaError(.fileReadCorruptFile)
        guard size >= header.count + 32 else { throw corrupt }
        var remaining = size - 32
        var digest = SHA256()
        func read(_ count: UInt64) throws -> Data {
            guard count <= remaining, let n = Int(exactly: count),
                  let data = try file.read(upToCount: n), data.count == n else { throw corrupt }
            remaining -= count
            digest.update(data: data)
            return data
        }
        guard try read(UInt64(header.count)) == header else { throw corrupt }
        let context = ModelContext(container)
        context.autosaveEnabled = false
        var added = 0, skipped = 0
        var seen = Set<UUID>()
        while remaining > 0 {
            try autoreleasepool {
                let length = try read(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
                let record = try PropertyListDecoder().decode(Record.self, from: read(length))
                let id = record.id
                var query = FetchDescriptor<HistoryEntry>(predicate: #Predicate { $0.id == id })
                query.includePendingChanges = false
                if try context.fetchCount(query) > 0 || !seen.insert(id).inserted {
                    skipped += 1
                } else {
                    try record.insert(in: context)
                    added += 1
                }
            }
        }
        guard try file.read(upToCount: 32) == Data(digest.finalize()) else { throw corrupt }
        try context.save()
        return (added, skipped)
    }
}

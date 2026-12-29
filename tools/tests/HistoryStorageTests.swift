import Foundation
import SwiftData
@testable import Richer

@main struct HistoryStorageTests {
    @MainActor static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        precondition(Coordinator.includeSelection(defaults))
        defaults.set(true, forKey: "richer.blank")
        precondition(!Coordinator.includeSelection(defaults))
        precondition(defaults.integer(forKey: HistoryWriter.retentionKey) == 0)
        let previous = ModelConfiguration(schema: HistoryStorage.schema, isStoredInMemoryOnly: false)
        precondition(previous.url == HistoryStorage.defaultURL)
        print("PASS: selection enabled by default, prior opt-out preserved, unlimited history and original store URL")

        let source = root.appendingPathComponent("old.store")
        let original = try HistoryStorage.open(source)
        let context = original.mainContext
        let id = UUID()
        let answer = ChatSession.Turn(id: UUID(), question: "中文", attachments: ["example.pdf"], skill: "Ask",
            skillID: "free", model: "", target: "", notes: "", answer: "result", pictures: [Data()],
            codexThread: "fixture", bindingOwner: id, reportedModel: "resolved", fileReferences: ["/tmp/example.pdf"])
        let data = Data(repeating: 85, count: 2_000_000)
        let row = HistoryEntry(id: id, kind: .agent, originalText: "中文", resultText: "result",
                               modeOrTargetLang: "free", providerLabel: "Codex", modelID: "")
        row.timestamp = Date(timeIntervalSince1970: 100)
        row.pinnedAt = row.timestamp
        row.customTitle = "Pinned"
        row.transcript = try JSONEncoder().encode([answer])
        context.insert(row)
        let image = HistoryImage(key: answer.id.uuidString + "/o/0", bytes: data)
        context.insert(image)
        image.owner = row
        context.insert(HistoryEntry(kind:.translate, originalText:"legacy", resultText:"test",
            modeOrTargetLang:"en", providerLabel:"offline", modelID:"fixture"))
        try context.save()

        func verify(_ container: ModelContainer) throws {
            let rows = try ModelContext(container).fetch(FetchDescriptor<HistoryEntry>())
            let stored = rows.first { $0.id == id }!
            let turn = try stored.conversation().first!
            precondition(rows.count == 2 && turn.pictures == [data] && turn.reportedModel == "resolved")
            precondition(turn.codexThread == "fixture" && turn.fileReferences == ["/tmp/example.pdf"])
            precondition(stored.customTitle == "Pinned" && stored.pinnedAt == row.timestamp && stored.timestamp == row.timestamp)
        }
        let archive = root.appendingPathComponent("test.richerhistory")
        let count = try HistoryStorage.export(original, to: archive)
        precondition(count == 2)
        let dest = try HistoryStorage.open(root.appendingPathComponent("import.store"))
        let corrupt = root.appendingPathComponent("bad.richerhistory")
        var bytes = try Data(contentsOf: archive)
        bytes[bytes.count - 1] ^= 1
        try bytes.write(to: corrupt)
        do { _ = try HistoryStorage.restore(dest, from: corrupt); fatalError("corrupt archive accepted") }
        catch { let n = try dest.mainContext.fetchCount(FetchDescriptor<HistoryEntry>()); precondition(n == 0) }
        let first = try HistoryStorage.restore(dest, from: archive)
        let second = try HistoryStorage.restore(dest, from: archive)
        precondition(first.added == 2 && second.added == 0 && second.skipped == 2)
        try verify(dest)
        print("PASS: archive, external images, pin, agent ID, model, duplicate and corrupted backup rollback")

        defaults.set(root.appendingPathComponent("absent"), forKey: HistoryStorage.pendingKey)
        var failed = false
        let unchanged = try HistoryStorage.launch(defaults: defaults, fallback: source) { _ in failed = true }
        precondition(failed && defaults.url(forKey: HistoryStorage.locationKey) == nil)
        try verify(unchanged)
        defaults.set(root, forKey: HistoryStorage.pendingKey)
        let moved = try HistoryStorage.launch(defaults: defaults, fallback: source) { fatalError($0.localizedDescription) }
        let newURL = defaults.url(forKey: HistoryStorage.locationKey)!
        precondition(newURL != source && defaults.url(forKey: HistoryStorage.pendingKey) == nil)
        try verify(moved)
        try verify(original)
        try verify(HistoryStorage.launch(defaults: defaults, fallback: source) { fatalError($0.localizedDescription) })
        defaults.set(root.appendingPathComponent("missing.store"), forKey: HistoryStorage.locationKey)
        do { _ = try HistoryStorage.launch(defaults: defaults, fallback: source) { _ in }; fatalError("empty store substituted") }
        catch { precondition(!FileManager.default.fileExists(atPath: root.appendingPathComponent("missing.store").path)) }
        print("PASS: change folder, reopen, retained original, unavailable disk and failed migration fallback")
    }
}

import AppKit
import Foundation
import KeyboardShortcuts
import SwiftData

@testable import Richer

/// Only the random suite and in-memory model store are writable in this test.
@main struct LocalStateTests {
    @MainActor static func main() throws {
        guard let id = UUID(uuidString: CommandLine.arguments.last ?? "") else { fatalError() }
        let suite = "Richer.LocalTests." + id.uuidString
        let preferences = UserDefaults(suiteName: suite)!
        let library = SkillLibrary(defaults: preferences)
        let shortcut = KeyboardShortcuts.Shortcut(.k, modifiers: [.option, .shift])
        if CommandLine.arguments.contains("seed") {
            let skill = Skill(name: "Release notes", instruction: "Summarize the changes")
            library.save(skill)
            let cards = [
                ComparisonItem(providerID: id, action: .skill(skill.id)),
                ComparisonItem(providerID: id, action: .refine(.polish), enabled: false),
            ]
            let encoded = try JSONEncoder().encode(cards)
            let rows = try JSONSerialization.jsonObject(with: encoded) as! [[String: Any]]
            let legacy = rows.map { row in row.filter { ["id", "providerID", "action", "enabled"].contains($0.key) } }
            let backup = try JSONSerialization.data(withJSONObject: legacy)
            preferences.set(backup, forKey: "richer.cards.v1")
            let store = ComparisonStore(defaults: preferences)
            precondition(store.items == cards && store.items.allSatisfy { $0.included })
            var edited = cards[0]
            edited.name = "Writer"
            edited.model = "demo"
            store.update(edited)
            precondition(preferences.data(forKey: "richer.cards.v1") == backup)
            print("PASS: legacy migration preserves order, IDs, enabled flags, actions and rollback bytes")
            var profiles = try JSONSerialization.jsonObject(with: JSONEncoder().encode(store.items)) as! [[String: Any]]
            profiles[0]["servers"] = [id.uuidString]
            profiles[0]["autoRead"] = [id.uuidString]
            let original = try JSONSerialization.data(withJSONObject: profiles)
            preferences.set(original, forKey: "richer.agents.v1")
            preferences.removeObject(forKey: "richer.comparisons.v1")
            let migrated = ComparisonStore(defaults: preferences)
            precondition(migrated.items == store.items && preferences.data(forKey: "richer.agents.v1") == original)
            let restored = try JSONSerialization.jsonObject(with: preferences.data(forKey: "richer.comparisons.v1")!) as! [[String: Any]]
            precondition(restored[0]["servers"] == nil && restored[0]["autoRead"] == nil)
            print("PASS: latest comparison items take precedence over older cards without inheriting tool grants")
            preferences.set(try JSONEncoder().encode(shortcut), forKey: "testBinding")
            preferences.synchronize()
            print("PASS: isolated skill, card and shortcut fixture serialization")
        } else {
            defer {
                preferences.removePersistentDomain(forName: suite)
                preferences.synchronize()
            }
            guard let skill = library.list.first(where: { $0.name == "Release notes" }) else { fatalError() }
            let recovered = try JSONDecoder().decode(
                KeyboardShortcuts.Shortcut.self, from: preferences.data(forKey: "testBinding")!)
            let cards = ComparisonStore(defaults: preferences).items
            precondition(
                recovered == shortcut && cards.count == 2 && cards.first?.action.skillID == skill.id
                    && !cards[1].enabled && cards[0].name == "Writer" && cards[0].model == "demo")
            print("PASS: second process loaded skill, card order, disabled flag and shortcut value from isolated suite")
            let container = try ModelContainer(
                for: HistoryEntry.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
            let context = container.mainContext
            for kind in [HistoryKind.translate, .reply, .refine, .dictionary, .agent] {
                context.insert(
                    HistoryEntry(
                        kind: kind, originalText: "test source", resultText: "test answer",
                        modeOrTargetLang: "zh", providerLabel: "fixture", modelID: "fixture"))
            }
            try context.save()
            let entries = try context.fetch(FetchDescriptor<HistoryEntry>())
            precondition(entries.count == 5)
            let now = Date()
            entries[0].timestamp = now.addingTimeInterval(-8 * 86400)
            try context.save()
            try HistoryWriter.prune(context, days: 0, now: now)
            let forever = try context.fetchCount(FetchDescriptor<HistoryEntry>())
            precondition(forever == 5)
            try HistoryWriter.prune(context, days: 7, now: now)
            let remaining = try context.fetch(FetchDescriptor<HistoryEntry>())
            precondition(remaining.count == 4)
            print("PASS: forever preserves all history, seven days removes only expired sessions")
            for entry in remaining { context.delete(entry) }
            try context.save()
            let count = try context.fetchCount(FetchDescriptor<HistoryEntry>())
            precondition(count == 0)
            print("PASS: all five history kinds insert, fetch and delete")
        }
    }
}

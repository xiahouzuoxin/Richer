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
                ActionCard(providerID: id, action: .skill(skill.id)),
                ActionCard(providerID: id, action: .refine(.polish), enabled: false),
            ]
            preferences.set(try JSONEncoder().encode(cards), forKey: "testCards")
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
            let cards = try JSONDecoder().decode([ActionCard].self, from: preferences.data(forKey: "testCards")!)
            precondition(
                recovered == shortcut && cards.count == 2 && cards.first?.action.skillID == skill.id
                    && !cards[1].enabled)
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
            for entry in entries { context.delete(entry) }
            try context.save()
            let count = try context.fetchCount(FetchDescriptor<HistoryEntry>())
            precondition(count == 0)
            print("PASS: all five history kinds insert, fetch and delete")
        }
    }
}

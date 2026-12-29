import Foundation
import SwiftData

@testable import Richer

@main struct RefineTests {
    @MainActor static func main() async throws {
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        let suite = "richer.refine.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let library = SkillLibrary(defaults: defaults)
        let provider = ProviderConfig(id: UUID(), kind: .ollama, label: "Offline", baseURL: "http://localhost:11434",
                                      defaultModel: "test", keychainKeyId: nil)
        let store = ProviderStore(defaults: defaults)
        store.add(provider)
        let vm = InputViewModel(providerStore: store, library: library, toolDefaults: defaults)
        vm.session.override = provider
        vm.select(library.list.first { $0.id == "refine" }!)
        vm.inputText = "Original input 42"
        for tone in RefineTone.allCases {
            for length in RefineLength.allCases {
                let options = RefineOptions(tone: tone, length: length)
                vm.session.options = options
                let rows = try vm.session.makePlan(vm).requests[0].messages
                precondition(rows.count == 2 && rows[1].content == vm.inputText)
                precondition(rows[0].content.contains("Preserve the original language"))
                precondition(rows[0].content.contains("Correct grammar, spelling, and punctuation errors"))
                for part in options.components {
                    precondition(rows[0].content.contains(DefaultPrompts.refineInstruction(for: part)))
                }
                let roundTrip = try decoder.decode(RefineOptions.self, from: encoder.encode(options))
                precondition(roundTrip == options)
            }
        }
        var reply = library.list.first { $0.id == "reply" }!
        reply.instruction = "Be concise."
        library.save(reply)
        let savedReply = SkillLibrary(defaults: defaults).list.first { $0.id == "reply" }!
        vm.select(savedReply)
        vm.inputText = "Can you join tomorrow? {{text}}"
        vm.session.notes = "Politely decline."
        let rows = try vm.session.makePlan(vm).requests[0].messages
        precondition(rows.map(\.content) == [reply.instruction, "Reply notes: Politely decline.", vm.inputText])
        vm.session.notes = ""
        let plain = try vm.session.makePlan(vm).requests[0].messages
        precondition(plain.map(\.content) == [reply.instruction, vm.inputText])
        print("PASS: saved Reply skill, optional notes and literal message stay separate")

        let container = try ModelContainer(for: HistoryEntry.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = container.mainContext
        let options = RefineOptions(tone: .professional, length: .concise)
        await HistoryWriter.record(in: context, kind: .refine, original: "Original", result: "Result",
                             modeOrTargetLang: "polish", provider: provider, refineOptions: options)
        let saved = try context.fetch(FetchDescriptor<HistoryEntry>())
        precondition(saved.count == 1 && saved[0].refineOptions == options)
        await HistoryWriter.record(in: context, kind: .reply, original: "Are you free?", result: "What time?",
                             modeOrTargetLang: "reply", provider: provider,
                             replyContext: "Ask what time")
        let replies = try context.fetch(FetchDescriptor<HistoryEntry>()).filter { $0.kind == .reply }
        precondition(replies.count == 1 && replies[0].replyContext == "Ask what time")
        let legacy = HistoryEntry(kind: .refine, originalText: "Old", resultText: "Old result",
                                  modeOrTargetLang: "casual", providerLabel: "Offline", modelID: "test")
        precondition(legacy.refineOptions == RefineOptions(tone: .casual))
        if CommandLine.arguments.count > 1 {
            let configuration = ModelConfiguration(url: URL(fileURLWithPath: CommandLine.arguments[1]))
            let diskContainer = try ModelContainer(for: HistoryEntry.self, configurations: configuration)
            let entries = try diskContainer.mainContext.fetch(FetchDescriptor<HistoryEntry>())
            precondition(entries.count == 1 && entries[0].originalText == "Legacy input")
            precondition(entries[0].refineOptions == RefineOptions(tone: .professional))
            entries[0].refineOptionsData = try encoder.encode(options)
            try diskContainer.mainContext.save()
            let reopened = try ModelContainer(for: HistoryEntry.self, configurations: configuration)
            let migratedEntries = try reopened.mainContext.fetch(FetchDescriptor<HistoryEntry>())
            precondition(migratedEntries[0].refineOptions == options)
            print("PASS: v1 SwiftData store migrated, original history retained, new options saved and reopened")
        }
        print("PASS: legacy modes, 9 option combinations including expansion with mandatory grammar correction, instruction persistence, structured and legacy history, reply history")
    }
}

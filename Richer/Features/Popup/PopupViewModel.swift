import Foundation
import Observation
import SwiftData

/// The popup and the expanded panel own the same task across the handoff.
@Observable @MainActor
final class PopupViewModel {
    let input: InputViewModel
    var intent: WriteIntent
    var onExpand: (() -> Void)?
    private var transferred = false
    var session: TaskSession { input.session }
    var originalText: String { input.inputText }
    var providerStore: ProviderStore { input.providerStore }
    var selected: ProviderConfig? {
        get { session.provider(providerStore) }
        set { session.override = newValue }
    }
    var refineOptions: RefineOptions {
        get { session.options }
        set { session.options = newValue }
    }
    var replyContext: String {
        get { session.notes }
        set { session.notes = newValue }
    }
    var result: ActionResult {
        if let entry = session.entry { return .dictionary(entry) }
        return .streamingText(session.output)
    }
    var isStreaming: Bool { session.running }
    var errorMessage: String? {
        get { session.error }
        set { session.error = newValue }
    }
    var providerLabelInUse: String { session.lastProvider?.label ?? "" }
    var targetOverride: String? { input.targetOverride }
    var sourceOverride: String? { input.sourceOverride }
    var providerCanWriteWordbook: Bool {
        guard let provider = session.lastProvider, provider.kind.isDictionaryKind else { return false }
        return (try? providerStore.makeDictionaryClient(for: provider))?.canWriteWordbook == true
    }

    init(input: InputViewModel, intent: WriteIntent) {
        self.input = input
        self.intent = intent
    }

    func runIfNeeded(modelContext: ModelContext) {
        guard !originalText.isEmpty, !isStreaming, result.isEmpty, errorMessage == nil else { return }
        run(modelContext: modelContext)
    }

    func run(modelContext: ModelContext) {
        guard let skill = input.library.list.first(where: { $0.id == intent.rawValue }) else { return }
        session.invalidate()
        session.skill = skill
        session.prepare(input, context: modelContext)
    }

    func expand() {
        transferred = true
        if !session.output.isEmpty || isStreaming {
            session.override = selected
            input.inputText = ""
            session.skill = .free
        }
        onExpand?()
    }

    func cancel() {
        if !transferred { session.stop() }
    }

    func selectOptions(_ options: RefineOptions, modelContext: ModelContext) {
        refineOptions = options
        run(modelContext: modelContext)
    }

    func switchTo(_ intent: WriteIntent, modelContext: ModelContext) {
        self.intent = intent
        run(modelContext: modelContext)
    }

    func selectTarget(_ code: String?, modelContext: ModelContext) {
        input.targetOverride = code
        if intent == .translate { run(modelContext: modelContext) }
    }

    func selectSource(_ code: String?, modelContext: ModelContext) {
        input.sourceOverride = code
        if intent == .translate { run(modelContext: modelContext) }
    }

    func addToWordbook() async throws {
        guard let entry = session.entry, let provider = session.lastProvider else { return }
        try await DictionaryService(providerStore: providerStore).addToWordbook(word: entry.word, provider: provider)
    }
}

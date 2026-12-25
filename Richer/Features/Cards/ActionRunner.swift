import Foundation
import SwiftData

@MainActor
struct ActionRunner {
    let providers: ProviderStore
    let prompts: RefinePromptStore
    let translation: TranslateSettings
    let replies: ReplySettings

    func run(_ intent: WriteIntent, text: String, provider: ProviderConfig,
             options: RefineOptions, context: String, source: String?, target: String?,
             history: ModelContext, update: (ActionResult, String?) -> Void) async throws {
        let stream: AsyncThrowingStream<TextDelta, Error>
        let mode: String
        switch intent {
        case .dictionary:
            let entry = try await DictionaryService(providerStore: providers).lookup(text: text, provider: provider)
            try Task.checkCancellation()
            update(.dictionary(entry), nil)
            HistoryWriter.record(in: history, kind: .dictionary, original: entry.word,
                                 result: entry.plainTextSummary, modeOrTargetLang: entry.sourceLabel, provider: provider)
            return
        case .refine:
            mode = "polish"
            stream = try RefineService(providerStore: providers, promptStore: prompts)
                .stream(text: text, options: options, provider: provider)
        case .translate:
            (stream, mode) = try TranslateService(providerStore: providers, settings: translation)
                .stream(text: text, provider: provider, targetOverride: target, sourceOverride: source)
        case .reply:
            mode = "reply"
            stream = try ReplyService(providerStore: providers, settings: replies)
                .stream(message: text, context: context, provider: provider)
        }
        let language = intent == .translate ? mode : nil
        update(.streamingText(""), language)
        let output = try await collectText(stream) { value in
            if !Task.isCancelled { update(.streamingText(value), language) }
        }
        try Task.checkCancellation()
        HistoryWriter.record(in: history, kind: intent, original: text, result: output,
                             modeOrTargetLang: mode, provider: provider,
                             refineOptions: intent == .refine ? options : nil,
                             replyContext: intent == .reply ? context : nil)
    }
}

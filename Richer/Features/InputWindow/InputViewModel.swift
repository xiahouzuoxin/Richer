import AVFoundation
import AppKit
import Observation
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

@Observable
@MainActor
final class InputViewModel {
    let session: TaskSession
    let library: SkillLibrary
    var onCaptions: () -> Void = {}
    var caption: () -> CaptionViewModel? = { nil }
    var previousTask: (() -> Void)?
    var resize: (CGFloat) -> Void = { _ in }
    var hide: () -> Void = {}
    var inputText: String = ""
    var pinned: Bool = false
    var sourceOverride: String? = nil  // nil = auto-detect
    var targetOverride: String? = nil  // nil = auto-select (use primary/secondary fallback)
    var sttLocale: String = InputViewModel.defaultSTTLocale()
    /// `nil` means follow the OS default input; a non-nil value pins AVAudioEngine to
    /// a specific microphone via its `AVCaptureDevice.uniqueID`.
    var sttDeviceUID: String? = nil
    var sttErrorMessage: String?

    let speechRecognizer = SpeechRecognizer()

    /// Text in the input field at the moment STT started. STT writes are placed AFTER
    /// this; the user's pre-existing input is never touched.
    private var sttBasePrefix: String = ""
    /// Current replaceable transcription between the user’s prefix and suffix.
    private var sttCommittedSuffix: String = ""

    let providerStore: ProviderStore
    let refinePromptStore: RefinePromptStore
    let translateSettings: TranslateSettings
    let replySettings: ReplySettings
    let actionCardStore: ActionCardStore

    private(set) var cardViewModels: [UUID: CardViewModel] = [:]

    init(
        providerStore: ProviderStore,
        refinePromptStore: RefinePromptStore,
        translateSettings: TranslateSettings,
        replySettings: ReplySettings,
        actionCardStore: ActionCardStore, library: SkillLibrary, session: TaskSession? = nil
    ) {
        self.session = session ?? TaskSession()
        self.library = library
        self.providerStore = providerStore
        self.refinePromptStore = refinePromptStore
        self.translateSettings = translateSettings
        self.replySettings = replySettings
        self.actionCardStore = actionCardStore
    }

    var isRecording: Bool { speechRecognizer.isRecording }

    // MARK: - STT control

    private var wantsDictation = false

    func stopDictation() {
        wantsDictation = false
        speechRecognizer.stop()
    }

    func toggleDictation() {
        if speechRecognizer.isRecording {
            stopDictation()
            return
        }
        sttErrorMessage = nil
        wantsDictation = true
        startDictationFlow()
    }

    private func startDictationFlow() {
        guard wantsDictation else { return }
        // Permission cascade: microphone first (low cost to check), then speech recognition.
        if !MicrophoneGuard.isTrusted {
            MicrophoneGuard.requestTrust { [weak self] granted in
                Task { @MainActor in
                    guard let self else { return }
                    if granted {
                        self.startDictationFlow()
                    } else {
                        self.sttErrorMessage = SpeechRecognitionError.microphoneDenied.errorDescription
                    }
                }
            }
            return
        }
        if !SpeechRecognitionGuard.isTrusted {
            SpeechRecognitionGuard.requestTrust { [weak self] granted in
                Task { @MainActor in
                    guard let self else { return }
                    if granted {
                        self.startDictationFlow()
                    } else {
                        self.sttErrorMessage = SpeechRecognitionError.speechRecognitionDenied.errorDescription
                    }
                }
            }
            return
        }
        if let view = NSApp.keyWindow?.firstResponder as? RicherInputTextView,
            let position = Range(view.selectedRange(), in: inputText)?.lowerBound
        {
            sttBasePrefix = String(inputText[..<position])
        } else {
            sttBasePrefix = inputText
        }
        sttCommittedSuffix = ""
        speechRecognizer.start(
            locale: sttLocale,
            deviceUID: sttDeviceUID,
            onPartial: { [weak self] partial in
                self?.applySTTResult(partial)
            },
            onFinal: { [weak self] final in
                guard let self else { return }
                self.applySTTResult(final)
                self.sttBasePrefix = ""
                self.sttCommittedSuffix = ""
                if let recognizerError = self.speechRecognizer.lastError {
                    self.sttErrorMessage = recognizerError
                }
            }
        )
        sttErrorMessage = speechRecognizer.lastError
    }

    /// Apply an SFSpeech transcription. The contract:
    ///
    /// 1. **User content is sacred.** The `sttBasePrefix` (what was in the field when
    ///    dictation started) and any text the user typed *after* our last STT write
    ///    are both preserved verbatim across every update.
    /// 2. **SFSpeech may refine its own portion freely.** Partials are not strictly
    ///    monotonic — the recognizer revises earlier guesses as more audio arrives
    ///    ("hi there" → "high there", number normalization, homophone correction).
    ///    Forcing prefix-extension would kill STT the moment the recognizer second-
    ///    guesses itself; instead we always write the latest transcription into the
    ///    STT slot. The user's content around it stays put.
    /// 3. **Never write empty.** Protects against premature `stop()` finalizing with
    ///    no recognized audio.
    /// 4. **Bail on manual edits inside the STT portion.** If the user has clearly
    ///    touched the dictated text (the expected prefix no longer matches), stop
    ///    contributing for this session rather than fight their cursor.
    private func applySTTResult(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let expected = compose(prefix: sttBasePrefix, suffix: sttCommittedSuffix)
        let userTail: String
        if inputText.hasPrefix(expected) {
            userTail = String(inputText.dropFirst(expected.count))
        } else {
            return
        }

        sttCommittedSuffix = trimmed
        let newComposed = compose(prefix: sttBasePrefix, suffix: trimmed)
        inputText = newComposed + userTail
    }

    private func compose(prefix: String, suffix: String) -> String {
        if prefix.isEmpty { return suffix }
        if suffix.isEmpty { return prefix }
        let needsSpace = !prefix.hasSuffix(" ") && !prefix.hasSuffix("\n")
        return prefix + (needsSpace ? " " : "") + suffix
    }

    private static func defaultSTTLocale() -> String {
        let base = Locale.current.language.languageCode?.identifier ?? "en"
        switch base {
        case "zh":
            return (Locale.current.language.script?.identifier == "Hant") ? "zh-TW" : "zh-CN"
        case "ja": return "ja-JP"
        case "ko": return "ko-KR"
        case "es": return "es-ES"
        case "fr": return "fr-FR"
        case "de": return "de-DE"
        case "it": return "it-IT"
        case "ru": return "ru-RU"
        case "pt": return "pt-BR"
        default: return "en-US"
        }
    }

    func rebuildViewModels() {
        var next: [UUID: CardViewModel] = [:]
        for card in enabledCards {
            // Reuse the existing view model only if the card's content hasn't changed.
            // CardViewModel snapshots `card` at init, so any edit (action, provider,
            // refine mode) needs a fresh view model to render correctly.
            guard var skill = library.list.first(where: { $0.id == card.action.skillID }) else { continue }
            skill.providerID = card.providerID
            if let existing = cardViewModels[card.id], existing.card == card, existing.session.skill == skill {
                next[card.id] = existing
            } else {
                next[card.id] = CardViewModel(
                    card: card, store: providerStore, materials: session.materials, skill: skill)
            }
        }
        for (id, old) in cardViewModels where next[id] !== old { old.cancel() }
        cardViewModels = next
    }

    var enabledCards: [ActionCard] {
        actionCardStore.cards.filter { card in
            card.enabled && library.list.contains { $0.id == card.action.skillID && $0.enabled }
        }
    }

    func cancelAll() {
        for vm in cardViewModels.values { vm.cancel() }
    }

    func resetForFreshInput() {
        session.invalidate()
        session.materials.clear()
        session.skill = .free
        session.override = nil
        session.notes = ""
        session.review = false
        stopDictation()
        sttErrorMessage = nil
        sttBasePrefix = ""
        sttCommittedSuffix = ""
        cancelAll()
        inputText = ""
        resetAllResults()
    }

    func resetAllResults() {
        for vm in cardViewModels.values {
            vm.collapse()
            vm.reset()
        }
    }

    var hasTranslateCard: Bool {
        enabledCards.contains { card in
            if case .translate = card.action { return true } else { return false }
        }
    }
}

enum STTLocaleOption: CaseIterable, Identifiable {
    case enUS, zhCN, zhTW, jaJP, koKR, esES, frFR, deDE

    var id: String { code }
    var code: String {
        switch self {
        case .enUS: "en-US"
        case .zhCN: "zh-CN"
        case .zhTW: "zh-TW"
        case .jaJP: "ja-JP"
        case .koKR: "ko-KR"
        case .esES: "es-ES"
        case .frFR: "fr-FR"
        case .deDE: "de-DE"
        }
    }
    var label: String {
        switch self {
        case .enUS: "English"
        case .zhCN: "简体中文"
        case .zhTW: "繁體中文"
        case .jaJP: "日本語"
        case .koKR: "한국어"
        case .esES: "Español"
        case .frFR: "Français"
        case .deDE: "Deutsch"
        }
    }
}

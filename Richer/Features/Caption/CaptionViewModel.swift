import AVFoundation
import Foundation
import Observation

@Observable
@MainActor
final class CaptionViewModel {
    let id = UUID()
    /// Full text the view renders. The view wraps this in a ScrollView and pins the
    /// bottom edge, so visually only the trailing lines are seen — without any
    /// ellipsis indicator.
    private(set) var displayText: String = ""
    var errorMessage: String?

    /// User-tweakable just like the input window's dictation control.
    var sttLocale: String = CaptionViewModel.defaultLocale()
    var sttDeviceUID: String? = nil

    /// Concatenation of all *finalized* phrases seen so far. SFSpeech finalizes after
    /// ~1 minute of speech or after a long pause; we restart immediately to keep
    /// captioning continuous, accumulating finals here. Capped to keep memory bounded.
    private var stableText: String = ""
    /// The currently-streaming partial that hasn't been finalized yet.
    private var currentPartial: String = ""

    private let recognizer = SpeechRecognizer()
    /// Set when the controller is tearing the panel down. Suppresses auto-restart.
    private var isStopping = false
    /// Set when the user clicks the mic button to pause. Suppresses auto-restart so
    /// the user-initiated stop sticks. Reset back to false when the user re-engages.
    /// Without this, the natural-phrase-boundary auto-restart in `onFinal` would
    /// immediately re-arm and the mic button would appear broken.
    private var userPaused = false

    var isRecording: Bool { recognizer.isRecording }

    /// Cap on the stable buffer so a multi-hour session can't OOM. Anything older
    /// rolls off silently (no ellipsis indicator); the user perceives only the
    /// recent lines through the ScrollView's bottom anchor.
    private static let stableCap = 800

    static func appending(_ phrase: String, to previous: String) -> String {
        guard !phrase.isEmpty else { return previous }
        let full = previous.isEmpty ? phrase : previous + " " + phrase
        guard full.count > stableCap else { return full }
        let tail = full.suffix(stableCap)
        // Only trim a nearby word fragment. Chinese may have no spaces until
        // the next utterance, so searching the whole tail can erase all context.
        if let split = tail.prefix(24).firstIndex(where: \.isWhitespace) {
            return String(tail[tail.index(after: split)...])
        }
        return String(tail)
    }

    /// Start dictating immediately on creation — opening the bar is the user's intent.
    init(startImmediately: Bool = true) {
        if startImmediately { startRecording() }
    }

    /// Stop any in-flight task. Called from the controller before tearing the panel down.
    func tearDown() {
        isStopping = true
        recognizer.stop()
    }

    /// Toggle from the mic button. Click to pause / resume mid-session.
    func toggleMic() {
        if recognizer.isRecording {
            userPaused = true
            recognizer.stop()
        } else {
            userPaused = false
            startRecording()
        }
    }

    // MARK: - Internal

    private func startRecording() {
        guard !isStopping, !userPaused else { return }
        errorMessage = nil
        if !MicrophoneGuard.isTrusted {
            MicrophoneGuard.requestTrust { [weak self] granted in
                Task { @MainActor in
                    guard let self else { return }
                    if granted {
                        self.startRecording()
                    } else {
                        self.errorMessage = SpeechRecognitionError.microphoneDenied.errorDescription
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
                        self.startRecording()
                    } else {
                        self.errorMessage = SpeechRecognitionError.speechRecognitionDenied.errorDescription
                    }
                }
            }
            return
        }
        errorMessage = nil
        recognizer.start(
            locale: sttLocale,
            deviceUID: sttDeviceUID,
            onPartial: { [weak self] partial in
                guard let self else { return }
                self.currentPartial = partial
                self.refreshDisplay()
            },
            onFinal: { [weak self] final in
                guard let self else { return }
                // Fold the final into the stable buffer, then auto-restart so captioning
                // keeps flowing past SFSpeech's ~60s phrase boundary. Unless the user
                // explicitly hit the mic button to stop or we're tearing down.
                self.commitPhrase(final)
                if let err = self.recognizer.lastError {
                    self.errorMessage = err
                    return
                }
                if self.isStopping || self.userPaused {
                    // Don't fight a deliberate stop with an immediate re-arm.
                    return
                }
                // Natural phrase boundary — re-arm so captioning flows past SFSpeech's
                // ~60s utterance limit without user intervention.
                self.startRecording()
            }
        )
        errorMessage = recognizer.lastError
    }

    func commitPhrase(_ phrase: String) {
        stableText = Self.appending(phrase, to: stableText)
        currentPartial = ""
        refreshDisplay()
    }

    private func refreshDisplay() {
        if stableText.isEmpty {
            displayText = currentPartial
        } else if currentPartial.isEmpty {
            displayText = stableText
        } else {
            displayText = stableText + " " + currentPartial
        }
    }

    private static func defaultLocale() -> String {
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
}

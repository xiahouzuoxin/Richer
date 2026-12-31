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
    private(set) var displayText: String = "" {
        didSet {
            if oldValue.isEmpty != displayText.isEmpty { hasText = !displayText.isEmpty }
        }
    }
    private(set) var hasText = false
    var errorMessage: String?

    /// User-tweakable just like the input window's dictation control.
    var sttLocale: String = CaptionViewModel.defaultLocale() {
        didSet { if oldValue != sttLocale { resetTranslation() } }
    }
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
    var visibleText:String {
        if translationOnly && !translationText.isEmpty && translationError == nil { return translationText }
        return displayText
    }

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
        resetTranslation()
        recent.removeAll()
        stableText = ""
        currentPartial = ""
        displayText = ""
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
            onTiming: { [weak self] start, end in
                self?.speechRange = start...max(start,end)
            },
            onPartial: { [weak self] partial in
                guard let self else { return }
                self.receive(partial)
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
        speechRange = nil
        previousRange = nil
        delay?.cancel()
        delay = nil
        if !isStopping {
            currentPartial = phrase
            flush()
            if userPaused || recognizer.lastError != nil { worker?.finish() }
        }
        worker?.sealPhrase()
        confirmedTranslation = translationText
        committed = ""
        segmentCount = 0
        stableText = Self.appending(phrase, to: stableText)
        currentPartial = ""
        refreshDisplay()
    }

    // A recognition result is a revision of the current utterance, not a delta.
    // Keep only stable segments. No timer or translation worker while idle.
    @ObservationIgnored private var partialTime = Date.distantPast
    @ObservationIgnored private var delay:Task<Void,Never>?
    @ObservationIgnored private var committed = ""
    @ObservationIgnored private var recent:[(Date,String)] = []
    private(set) var translationTarget:String?
    private(set) var translationText = ""
    private(set) var translationError:String?
    var translationOnly = false
    var sendWithMessage = true

    func snapshot() -> Material? {
        guard sendWithMessage, !displayText.isEmpty else { return nil }
        let text = String(displayText.suffix(Self.stableCap))
        return Material(name:String(localized:"Live captions"), source:.selection(text),
                        text:text, bytes:text.utf8.count, ready:true)
    }
    private(set) var worker: CaptionTranslation?
    var translationStatus:String {
        guard let target = translationTarget else { return "" }
        return " → " + target + " · " + (translationError ?? (translationText.isEmpty ? "requested" : "active"))
    }

    func configure(source:String? = nil,target:String? = nil) {
        let restart = source != nil && source != sttLocale && isRecording
        if restart { toggleMic() }
        if let source { sttLocale = source }
        if let target {
            let next = target == "off" ? nil : target
            if next != translationTarget || translationError != nil {
                resetTranslation()
                translationTarget = next
                if next == nil { translationOnly = false }
            }
        }
        if translationTarget == sttLocale { translationTarget = nil; translationOnly = false }
        if #unavailable(macOS 15) {
            if translationTarget != nil { translationError = String(localized:"Translation requires macOS 15 or later.") }
        }
        if restart { toggleMic() }
    }

    private func resetTranslation() {
        worker?.finish()
        worker = nil
        confirmedTranslation = ""
        translationText = ""
        translationError = nil
    }

    @ObservationIgnored private var speechRange: ClosedRange<TimeInterval>?
    @ObservationIgnored private var previousRange: ClosedRange<TimeInterval>?

    func receive(_ text:String, at now:Date = Date()) {
        guard !isStopping, !text.isEmpty else { return }
        // Speech may start a fresh hypothesis after silence without delivering
        // isFinal. Preserve the preceding utterance before processing that reset.
        let range = speechRange
        speechRange = nil
        if !currentPartial.isEmpty {
            let separate: Bool
            if let range, let previousRange, previousRange.upperBound > 0, range.lowerBound > 0 {
                separate = range.lowerBound > previousRange.upperBound + 0.15
            } else {
                separate = now.timeIntervalSince(partialTime) > 1.5 &&
                    !text.hasPrefix(currentPartial) &&
                    (text.count < currentPartial.count || (previousRange?.upperBound ?? 0) > 0)
            }
            if separate { commitPhrase(currentPartial) }
        }
        previousRange = range
        guard currentPartial != text else { return }
        currentPartial = text
        partialTime = now
        refreshDisplay()
        delay?.cancel()
        let end = text.last.map { ".?!。！？；;".contains($0) } ?? false
        if end || text.utf8.count > committed.utf8.count + 144 || (translationTarget == nil && text.utf8.count > committed.utf8.count + 60) {
            flush()
        } else if translationTarget != nil {
            delay = Task { [weak self] in
                do { try await Task.sleep(for:.milliseconds(850)) } catch { return }
                self?.flush()
            }
        }
    }

    func flush(at date:Date = Date()) {
        let text = currentPartial
        guard text != committed, !text.isEmpty else { return }
        // When the recognizer rewrites a prefix, replace this utterance's
        // segments, rather than concatenating two versions of the same sentence.
        if !text.hasPrefix(committed) {
            if segmentCount > 0 { recent.removeLast(min(segmentCount,recent.count)) }
            segmentCount = 0
            committed = ""
            if translationTarget != nil && translationError == nil {
                worker?.discardPartial()
                translationText = confirmedTranslation
            }
        }
        let value = String(text.dropFirst(committed.count)).trimmingCharacters(in:.whitespacesAndNewlines)
        committed = text
        guard !value.isEmpty else { return }
        recent.append((date,String(value.suffix(3600))))
        segmentCount += 1
        if recent.count > 120 { recent.removeFirst(recent.count - 120) }
        guard let target = translationTarget, translationError == nil,
              value.contains(where: { $0.isLetter || $0.isNumber }) else { return }
        if worker?.finished != false { worker = CaptionTranslation(source:sttLocale,target:target) }
        worker?.enqueue(value)
    }
    @ObservationIgnored private var segmentCount = 0

    func transcript(seconds:Int?,limit:Int,now:Date = Date()) -> String {
        if seconds == nil && limit <= Self.stableCap { return String(displayText.suffix(limit)) }
        let since = now.addingTimeInterval(-Double(seconds ?? 300))
        var result = currentPartial.hasPrefix(committed) ? String(currentPartial.dropFirst(committed.count)) : currentPartial
        if partialTime < since { result = "" }
        var parts = result.isEmpty ? [] : [result]
        var count = result.count
        for (time,line) in recent.reversed() where time >= since {
            if count >= limit { break }
            count += line.count + (parts.isEmpty ? 0 : 1)
            parts.append(line)
        }
        return String(parts.reversed().joined(separator:" ").suffix(limit))
    }

    @ObservationIgnored private var confirmedTranslation = ""
    func accept(_ translated:String,from job:CaptionTranslation) {
        guard worker === job, !isStopping else { return }
        translationText = Self.appending(translated,to:translationText)
        if job.publishingFinal { confirmedTranslation = translationText }
    }

    func complete(_ job:CaptionTranslation,error:String? = nil) {
        guard worker === job else { return }
        job.finish()
        worker = nil
        translationError = error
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

// One consumer per language pair. Coalesce pending phrases if the translator
// lags behind speech. No audio or transcript is persisted here.
@MainActor final class CaptionTranslation: Identifiable {
    let id = UUID()
    let source:String
    let target:String
    private var signal:AsyncStream<Void>.Continuation?
    private var generation = 0
    private var inFlight = ""
    private(set) var finished = false
    private var pending = ""
    private var sealed = ""
    private var revision = 0
    private var flightRevision = 0
    private var flightFinal = false
    var publishingFinal: Bool { flightFinal }

    func sealPhrase() {
        if !pending.isEmpty { sealed = CaptionViewModel.appending(pending,to:sealed); pending = "" }
        if flightRevision == revision { flightFinal = true }
    }

    func discardPartial() {
        revision += 1
        pending = ""
    }
    init(source:String,target:String) { self.source = source; self.target = target }
    func enqueue(_ text:String) {
        guard !finished else { return }
        pending = CaptionViewModel.appending(text,to:pending)
        signal?.yield()
    }
    func finish() { finished = true; signal?.finish() }

    // Moving between windows can cancel SwiftUI's translationTask. A new
    // consumer gets its own wakeup stream and resumes any unfinished phrase.
    func consume(_ translate:(String) async throws -> String, publish:(String) -> Void) async throws {
        try Task.checkCancellation()
        generation += 1
        let ticket = generation
        signal?.finish()
        let signals = AsyncStream<Void>.makeStream(bufferingPolicy:.bufferingNewest(1))
        signal = signals.continuation
        defer { if ticket == generation { signal = nil } }
        if !sealed.isEmpty || !pending.isEmpty || !inFlight.isEmpty { signal?.yield() }
        if finished { signal?.finish() }
        for await _ in signals.stream {
            while !sealed.isEmpty || !pending.isEmpty || !inFlight.isEmpty {
                try Task.checkCancellation()
                guard generation == ticket else { throw CancellationError() }
                if inFlight.isEmpty {
                    flightFinal = !sealed.isEmpty
                    flightRevision = revision
                    if flightFinal { inFlight = sealed; sealed = "" }
                    else { inFlight = pending; pending = "" }
                }
                let output = try await translate(inFlight)
                try Task.checkCancellation()
                guard generation == ticket else { throw CancellationError() }
                if flightFinal || flightRevision == revision { publish(output) }
                inFlight = ""
            }
        }
        guard generation == ticket else { throw CancellationError() }
    }
}

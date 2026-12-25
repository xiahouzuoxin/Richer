import SwiftUI
import SwiftData
import Observation
import AppKit
import AVFoundation

@Observable
@MainActor
final class InputViewModel {
    var inputText: String = ""
    let agent = AgentSession()
    var agentMode = true
    var pinned: Bool = false
    var sourceOverride: String? = nil    // nil = auto-detect
    var targetOverride: String? = nil    // nil = auto-select (use primary/secondary fallback)
    var sttLocale: String = DictationLanguage.preferred
    /// `nil` means follow the OS default input; a non-nil value pins AVAudioEngine to
    /// a specific microphone via its `AVCaptureDevice.uniqueID`.
    var sttDeviceUID: String? = nil
    var sttErrorMessage: String?

    let speechRecognizer = SpeechRecognizer()

    /// Text in the input field at the moment STT started. STT writes are placed AFTER
    /// this; the user's pre-existing input is never touched.
    private var sttBasePrefix: String = ""
    /// The longest STT transcription we've ever committed to `inputText`. We only ever
    /// extend this (new partials must be strict prefix-extensions of what's committed),
    /// so STT can never delete or rewrite characters already visible to the user.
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
        actionCardStore: ActionCardStore
    ) {
        self.providerStore = providerStore
        self.refinePromptStore = refinePromptStore
        self.translateSettings = translateSettings
        self.replySettings = replySettings
        self.actionCardStore = actionCardStore
    }

    var isRecording: Bool { speechRecognizer.isRecording }

    // MARK: - STT control

    func toggleDictation() {
        if speechRecognizer.isRecording {
            speechRecognizer.stop()
            return
        }
        sttErrorMessage = nil
        startDictationFlow()
    }

    private func startDictationFlow() {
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
        sttBasePrefix = inputText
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

    func rebuildViewModels() {
        var next: [UUID: CardViewModel] = [:]
        for card in enabledCards {
            // Reuse the existing view model only if the card's content hasn't changed.
            // CardViewModel snapshots `card` at init, so any edit (action, provider,
            // refine mode) needs a fresh view model to render correctly.
            if let existing = cardViewModels[card.id], existing.card == card {
                next[card.id] = existing
            } else {
                next[card.id] = CardViewModel(
                    card: card,
                    providerStore: providerStore,
                    refinePromptStore: refinePromptStore,
                    translateSettings: translateSettings,
                    replySettings: replySettings
                )
            }
        }
        for (id, vm) in cardViewModels where next[id] !== vm { vm.cancel() }
        cardViewModels = next
    }

    var enabledCards: [ActionCard] {
        actionCardStore.cards.filter { $0.enabled }
    }

    func cancelAll() {
        for vm in cardViewModels.values { vm.cancel() }
    }

    func resetAllResults() {
        for vm in cardViewModels.values where vm.isExpanded || vm.isStreaming || vm.lastRunInputHash != nil {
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

struct InputView: View {
    @Bindable var viewModel: InputViewModel
    @Environment(\.modelContext) private var modelContext
    @Environment(\.openSettings) private var openSettings
    var onClose: () -> Void
    var onPinChanged: (Bool) -> Void
    var onOpenHistory: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            topToolbar
            if viewModel.agentMode {
                Divider()
                AgentView(session: viewModel.agent, draft: $viewModel.inputText)
                inputBlock
            } else {
                inputBlock
                if viewModel.hasTranslateCard {
                    LanguagePickers(source: $viewModel.sourceOverride, target: $viewModel.targetOverride)
                }
                cardsList
            }
        }
        .padding(14)
        .frame(minWidth: 440, minHeight: 350)
        .background(Color(nsColor: .windowBackgroundColor))
        .onChange(of: viewModel.inputText) { _, _ in
            if !viewModel.agentMode { viewModel.resetAllResults() }
        }
        .onChange(of: viewModel.actionCardStore.cards) { _, _ in
            if !viewModel.agentMode { viewModel.rebuildViewModels() }
        }
        .onChange(of: viewModel.agentMode) { _, agent in
            if agent { viewModel.resetAllResults() }
            else { viewModel.rebuildViewModels() }
        }
        .onChange(of: viewModel.providerStore.activeProvider) { _, _ in
            viewModel.agent.clear()
        }
    }

    private var topToolbar: some View {
        HStack(spacing: 4) {
            Picker("Mode", selection: $viewModel.agentMode) {
                Text("Agent").tag(true)
                Text("Cards").tag(false)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            if viewModel.agentMode {
                Button { openSettings() } label: {
                    Text(viewModel.providerStore.activeProvider?.label ?? String(localized: "Add provider"))
                        .font(.caption).lineLimit(1).foregroundStyle(.secondary)
                }.buttonStyle(.plain)
            }
            Spacer()
            iconButton(
                systemName: viewModel.pinned ? "pin.fill" : "pin",
                help: "Keep window on top"
            ) {
                viewModel.pinned.toggle()
                onPinChanged(viewModel.pinned)
            }
            .foregroundStyle(viewModel.pinned ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))

            if viewModel.agentMode {
                iconButton(systemName: "square.and.pencil", help: "New chat") {
                    viewModel.speechRecognizer.stop()
                    viewModel.agent.clear()
                    viewModel.inputText = ""
                }
            } else {
                iconButton(systemName: "arrow.clockwise", help: "Re-run expanded cards") {
                    submit(expandedOnly: true)
                }
            }
            iconButton(systemName: "clock.arrow.circlepath", help: "History") {
                onOpenHistory()
            }
            iconButton(systemName: "switch.2", help: "Settings") {
                openSettings()
            }
            iconButton(systemName: "xmark", help: "Close") {
                onClose()
            }
        }
    }

    /// Microphone label shown in the listening status line. If the user pinned a
    /// specific device in the chevron menu, show its name. Otherwise show whatever
    /// the OS has set as the default input (re-read each render, so the label updates
    /// if the user changes it in System Settings → Sound → Input).
    private var activeMicName: String {
        if let uid = viewModel.sttDeviceUID,
           let picked = AudioDeviceList.availableMicrophones().first(where: { $0.uniqueID == uid }) {
            return picked.name
        }
        return AVCaptureDevice.default(for: .audio)?.localizedName
            ?? String(localized: "system default mic")
    }

    // MARK: - Dictation control (mic toggle + locale chevron)

    private var dictationControl: some View {
        HStack(spacing: 2) {
            iconButton(
                systemName: viewModel.isRecording ? "mic.fill" : "mic",
                help: viewModel.isRecording ? "Stop dictating" : "Dictate"
            ) {
                viewModel.toggleDictation()
            }
            .foregroundStyle(viewModel.isRecording ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))

            DictationMenu(locale: $viewModel.sttLocale, device: $viewModel.sttDeviceUID)
                .disabled(viewModel.isRecording)
        }
    }

    // MARK: - Input block

    private var inputBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            ZStack(alignment: .topLeading) {
                RicherTextEditor(
                    text: $viewModel.inputText,
                    onSubmit: { submit() }
                )
                .frame(minHeight: 50, maxHeight: 100)
                PlaceholderOverlay(text: viewModel.agentMode ? "Ask anything or describe a task…" : "Type or paste text here…", isVisible: viewModel.inputText.isEmpty)
            }
            HStack(spacing: 8) {
                dictationControl

                let speaker = SpeechSynthesizer.shared
                let isReadingInput = speaker.isPlaying(viewModel.inputText)
                iconButton(
                    systemName: isReadingInput ? "speaker.fill" : "speaker.wave.2",
                    help: isReadingInput ? "Stop reading" : "Read aloud"
                ) {
                    speaker.toggle(viewModel.inputText)
                }
                .disabled(viewModel.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .foregroundStyle(isReadingInput ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))

                iconButton(systemName: "doc.on.doc", help: "Copy input") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(viewModel.inputText, forType: .string)
                }
                .disabled(viewModel.inputText.isEmpty)
                Spacer()
                if let err = viewModel.sttErrorMessage {
                    Text(err)
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                        .help(err)
                } else if viewModel.isRecording {
                    Text("Listening… · \(activeMicName)")
                        .font(.caption2)
                        .foregroundStyle(.red)
                        .lineLimit(1)
                        .help(activeMicName)
                }
                if viewModel.agentMode && viewModel.agent.running {
                    Button("Stop") {
                        if viewModel.inputText.isEmpty { viewModel.inputText = viewModel.agent.question }
                        viewModel.agent.stop()
                    }
                } else {
                    if !viewModel.isRecording && viewModel.sttErrorMessage == nil {
                        Text("⇧↵").font(.caption).foregroundStyle(.secondary)
                    }
                    Button { submit() } label: {
                        Image(systemName: "arrow.up").fontWeight(.semibold)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.circle)
                    .help("Enter to run · Shift↵ for newline")
                    .disabled(viewModel.inputText.isEmpty || (viewModel.agentMode && viewModel.agent.proposal != nil))
                }
            }
        }
        .padding(10)
        .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
        )
    }

    // MARK: - Cards list

    private var cardsList: some View {
        Group {
            if viewModel.enabledCards.isEmpty {
                emptyCardsState
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(viewModel.enabledCards) { card in
                            if let cardVM = viewModel.cardViewModels[card.id] {
                                CardRow(
                                    viewModel: cardVM,
                                    onTap: {
                                        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                                            cardVM.toggle(
                                                input: viewModel.inputText,
                                                targetOverride: viewModel.targetOverride,
                                                sourceOverride: viewModel.sourceOverride,
                                                modelContext: modelContext
                                            )
                                        }
                                    },
                                    onRerun: {
                                        cardVM.run(
                                            input: viewModel.inputText,
                                            targetOverride: viewModel.targetOverride,
                                            sourceOverride: viewModel.sourceOverride,
                                            modelContext: modelContext
                                        )
                                    }
                                )
                            }
                        }
                    }
                }
                .frame(maxHeight: 360)
            }
        }
    }

    private var emptyCardsState: some View {
        VStack(spacing: 8) {
            Image(systemName: "rectangle.stack")
                .font(.system(size: 22))
                .foregroundStyle(.secondary)
            if viewModel.providerStore.providers.isEmpty {
                Text("Add a provider in Settings → Providers, then create cards.")
                    .font(.caption)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
            } else {
                Text("Create cards in Settings → Cards to start refining and translating.")
                    .font(.caption)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity)
        .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 12))
    }

    // MARK: - Helpers

    private func iconButton(systemName: String, help: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 26, height: 26)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func submit(expandedOnly: Bool = false) {
        if viewModel.isRecording { viewModel.toggleDictation() }
        let text = viewModel.inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if viewModel.agentMode {
            let session = viewModel.agent
            guard !session.running, session.proposal == nil else { return }
            if session.prepareLocal(text, invalid: String(localized: "Enter text, an HTTPS URL or a shortcut name after the command.")) {
                if session.proposal != nil { viewModel.inputText = "" }
                return
            }
            do {
                let (client, provider) = try viewModel.providerStore.activeClient()
                session.send(text, client: client, model: provider.defaultModel, provider: provider.id)
                viewModel.inputText = ""
            } catch {
                session.error = error.localizedDescription
            }
            return
        }
        let cards = viewModel.cardViewModels.values
        let onlyExpanded = expandedOnly && cards.contains { $0.isExpanded }
        for vm in cards where !onlyExpanded || vm.isExpanded {
            vm.isExpanded = true
            vm.run(input: text, targetOverride: viewModel.targetOverride,
                   sourceOverride: viewModel.sourceOverride, modelContext: modelContext)
        }
    }
}

@MainActor
final class InputWindowController {
    private var panel: InputPanel?
    private(set) var viewModel: InputViewModel?
    private var globalMonitor: Any?
    private var isPinned: Bool = false

    func show(viewModel: InputViewModel, modelContainer: ModelContainer, onOpenHistory: @escaping @MainActor () -> Void) {
        // A regular app (including one with the Dock icon enabled) cannot host
        // this overlay's text-input UI reliably in another app's full-screen Space.
        // Temporarily act as a utility; restore the Dock preference on dismissal.
        NSApp.setActivationPolicy(.accessory)

        if let existing = panel {
            existing.setFrameOrigin(originNearMouse(for: existing.frame.size))
            existing.presentForTextInput()
            installOutsideMonitorIfNeeded()
            return
        }
        let onPinChanged: (Bool) -> Void = { [weak self] pinned in
            guard let self else { return }
            self.isPinned = pinned
            self.panel?.level = InputPanel.presentationLevel
        }
        let view = InputView(
            viewModel: viewModel,
            onClose: { [weak self] in
                Task { @MainActor in self?.close() }
            },
            onPinChanged: onPinChanged,
            onOpenHistory: onOpenHistory
        )
        .modelContainer(modelContainer)

        let hosting = NSHostingView(rootView: view)
        let panel = InputPanel(contentRect: NSRect(x: 0, y: 0, width: 540, height: 460))
        panel.onHide = { [weak self] in self?.minimize() }
        panel.onClose = { [weak self] in self?.close() }
        panel.contentView = hosting
        panel.setFrameOrigin(originNearMouse(for: panel.frame.size))
        self.panel = panel
        self.viewModel = viewModel
        panel.presentForTextInput()
        installOutsideMonitorIfNeeded()
    }

    /// Full close: tear the panel down and let next show() create a fresh one.
    func close() {
        removeOutsideMonitor()
        viewModel?.speechRecognizer.stop()
        viewModel?.agent.clear()
        viewModel?.cancelAll()
        isPinned = false
        panel?.orderOut(nil)
        panel = nil
        viewModel = nil
        restoreActivationPolicy()
    }

    /// Hide without destroying: next show() reuses the panel and preserves all state
    /// (typed text, expanded cards, streamed results).
    func minimize() {
        guard let panel else { return }
        removeOutsideMonitor()
        viewModel?.speechRecognizer.stop()
        panel.orderOut(nil)
        restoreActivationPolicy()
    }

    private func restoreActivationPolicy() {
        let showDockIcon = UserDefaults.standard.bool(forKey: "richer.showDockIcon")
        NSApp.setActivationPolicy(showDockIcon ? .regular : .accessory)
    }

    private func installOutsideMonitorIfNeeded() {
        guard globalMonitor == nil else { return }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.isPinned else { return }
                // Candidate selection belongs to the input session even though
                // the IME's candidate window is owned by another process.
                if let editor = self.panel?.firstResponder as? NSTextView,
                   editor.hasMarkedText() { return }
                self.minimize()
            }
        }
    }

    private func removeOutsideMonitor() {
        if let m = globalMonitor { NSEvent.removeMonitor(m) }
        globalMonitor = nil
    }

    private func originNearMouse(for size: NSSize) -> NSPoint {
        let point = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(point) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else {
            return NSPoint(x: point.x + 16, y: point.y - size.height - 16)
        }

        let gap: CGFloat = 16
        let margin: CGFloat = 10
        var x = point.x + gap
        var y = point.y - size.height - gap

        if x + size.width > visible.maxX {
            x = point.x - size.width - gap
        }
        if y < visible.minY {
            y = point.y + gap
        }
        if x < visible.minX {
            x = visible.minX + margin
        }
        if y + size.height > visible.maxY {
            y = visible.maxY - size.height - margin
        }
        if x + size.width > visible.maxX {
            x = visible.maxX - size.width - margin
        }
        if y < visible.minY {
            y = visible.minY + margin
        }

        return NSPoint(x: x, y: y)
    }
}

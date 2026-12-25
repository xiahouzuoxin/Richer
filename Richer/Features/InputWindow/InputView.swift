import SwiftUI
import SwiftData
import Observation
import AppKit
import AVFoundation

@Observable
@MainActor
final class InputViewModel {
    var inputText: String = ""
    let agent = AgentSession<CardViewModel>()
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

    private(set) var actions: [ActionCard] = []
    var selected = Set<UUID>()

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
        refreshActions()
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

    func refreshActions() {
        selected.removeAll()
        actions = actionCardStore.cards.filter(\.enabled)
        guard actionCardStore.cards.isEmpty else { return }
        if let provider = providerStore.activeProvider, provider.kind.isLLMKind {
            actions = [ActionKind.translate, .refine(.polish), .reply].map {
                ActionCard(providerID: provider.id, action: $0)
            }
        }
        if let dictionary = providerStore.providers.first(where: { $0.kind.isDictionaryKind }) {
            actions.append(ActionCard(providerID: dictionary.id, action: .dictionary))
        }
    }

    func runSelected(_ text: String, in context: ModelContext) {
        let results = actions.filter { selected.contains($0.id) }.map {
            CardViewModel(card: $0, providerStore: providerStore, refinePromptStore: refinePromptStore,
                          translateSettings: translateSettings, replySettings: replySettings)
        }
        agent.addResults(results, for: text)
        for result in results {
            result.run(input: text, targetOverride: targetOverride, sourceOverride: sourceOverride, modelContext: context)
        }
        selected.removeAll()
        inputText = ""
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
            Divider()
            AgentView(session: viewModel.agent, draft: $viewModel.inputText)
            inputBlock
        }
        .padding(14)
        .frame(minWidth: 440, minHeight: 350)
        .background(Color(nsColor: .windowBackgroundColor))
        .onChange(of: viewModel.actionCardStore.cards) { viewModel.refreshActions() }
        .onChange(of: viewModel.providerStore.providers) { viewModel.refreshActions() }
        .onChange(of: viewModel.providerStore.activeProvider) {
            viewModel.agent.clear()
            viewModel.refreshActions()
        }
    }

    private var topToolbar: some View {
        HStack(spacing: 4) {
            Label("Richer", systemImage: "sparkles").font(.headline)
            Button { openSettings() } label: {
                Text(viewModel.providerStore.activeProvider?.label ?? String(localized: "Add provider"))
                    .font(.caption).lineLimit(1).foregroundStyle(.secondary)
            }.buttonStyle(.plain)
            Spacer()
            iconButton(
                systemName: viewModel.pinned ? "pin.fill" : "pin",
                help: "Keep window on top"
            ) {
                viewModel.pinned.toggle()
                onPinChanged(viewModel.pinned)
            }
            .foregroundStyle(viewModel.pinned ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))

            iconButton(systemName: "square.and.pencil", help: "New chat") {
                viewModel.speechRecognizer.stop()
                viewModel.agent.clear()
                viewModel.selected.removeAll()
                viewModel.inputText = ""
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
            if !viewModel.actions.isEmpty {
                quickActions
                if viewModel.actions.contains(where: { viewModel.selected.contains($0.id) && $0.action == .translate }) {
                    LanguagePickers(source: $viewModel.sourceOverride, target: $viewModel.targetOverride)
                }
            }
            ZStack(alignment: .topLeading) {
                RicherTextEditor(
                    text: $viewModel.inputText,
                    onSubmit: { submit() }
                )
                .frame(minHeight: 50, maxHeight: 100)
                PlaceholderOverlay(text: "Ask anything or describe a task…", isVisible: viewModel.inputText.isEmpty)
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
                if viewModel.agent.running {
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
                    .disabled(viewModel.inputText.isEmpty || viewModel.agent.proposal != nil)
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

    private var quickActions: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(viewModel.actions) { action in
                    let provider = viewModel.providerStore.providers.first { $0.id == action.providerID }
                    let label = provider?.label ?? String(localized: "Missing provider")
                    let showProvider = provider?.id != viewModel.providerStore.activeProvider?.id
                    let title = action.action.label + (showProvider ? " · " + label : "")
                    Toggle(isOn: Binding(
                        get: { viewModel.selected.contains(action.id) },
                        set: { on in
                            if on { viewModel.selected.insert(action.id) }
                            else { viewModel.selected.remove(action.id) }
                        }
                    )) {
                        Label(title, systemImage: action.action.symbol)
                    }
                    .toggleStyle(.button)
                    .controlSize(.small)
                    .help(label)
                    .disabled(provider == nil || viewModel.agent.proposal != nil)
                }
            }
            .padding(2)
        }
        .fixedSize(horizontal: false, vertical: true)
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

    private func submit() {
        if viewModel.isRecording { viewModel.toggleDictation() }
        let text = viewModel.inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        let session = viewModel.agent
        guard !text.isEmpty, !session.running, session.proposal == nil else { return }
        if session.prepareLocal(text, invalid: String(localized: "Enter text, an HTTPS URL or a shortcut name after the command.")) {
            if session.proposal != nil {
                viewModel.inputText = ""
                viewModel.selected.removeAll()
            }
        } else if !viewModel.selected.isEmpty {
            viewModel.runSelected(text, in: modelContext)
        } else {
            do {
                let (client, provider) = try viewModel.providerStore.activeClient()
                session.send(text, client: client, model: provider.defaultModel, provider: provider.id)
                viewModel.inputText = ""
            } catch {
                session.error = error.localizedDescription
            }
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

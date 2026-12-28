import AppKit
import Carbon.HIToolbox
import Observation
import SwiftData
import os

enum WriteIntent: String, Sendable, Equatable {
    case refine
    case translate
    case reply
    case dictionary
}

@Observable
@MainActor
final class Coordinator {
    private let events = OSSignposter(subsystem: "com.zuoxin.Richer", category: "Interaction")
    private let popupController = PopupWindowController()
    private var inputController = InputWindowController()
    private let captionController = CaptionWindowController()
    private let hotkeys = HotkeyManager()
    private let selection = SelectionCapture()
    private let regionController = ScreenshotRegionController()
    private let actionBarController = ActionBarController()
    let skills = SkillLibrary()
    private var previous: [InputWindowController] = []
    let providerStore: ProviderStore

    init(providerStore: ProviderStore? = nil) {
        self.providerStore = providerStore ?? ProviderStore()
    }
    let actionCardStore = ActionCardStore()
    var modelContainer: ModelContainer?

    func start() {
        skills.onChange = { [weak self] in self?.registerShortcuts() }
        registerShortcuts()
        // Prepare the native editor after the menu bar is installed. Do not
        // activate the app, touch the pasteboard or start a model request.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.inputController.panel == nil, let container = self.modelContainer else { return }
            self.inputController.prepare(
                viewModel: self.makeInput(), modelContainer: container,
                onOpenHistory: { [weak self] in self?.openHistoryWindow() })
        }
    }

    private func registerShortcuts() {
        for var card in actionCardStore.cards
        where card.enabled && !skills.list.contains(where: { $0.id == card.action.skillID }) {
            card.enabled = false
            actionCardStore.update(card)
        }
        hotkeys.register(
            skills: skills.list, invoke: { [weak self] in self?.invoke($0) },
            screenshot: { [weak self] in self?.handleScreenshotOCR() },
            captions: { [weak self] in self?.openCaptionBar() },
            input: { [weak self] in self?.invoke(.free) })
    }

    func stop() {
        hotkeys.unregister()
        inputController.close()
        previous.forEach { $0.close() }
    }

    func invoke(_ skill: Skill) {
        events.emitEvent("Shortcut")
        if NSApp.keyWindow is InputPanel || (skill.id == "free" && UserDefaults.standard.bool(forKey: "richer.blank")) {
            openInputWindow(skill: skill.id == "free" ? nil : skill)
            return
        }
        Task {
            let source = NSWorkspace.shared.frontmostApplication
            let quick =
                skill.id == "free" && NSWorkspace.shared.frontmostApplication?.bundleIdentifier != "com.apple.finder"
            let fresh = quick && !hasDraft
            if fresh {
                openInputWindow()
            }
            let destination = inputController
            let captured = (try? await selection.capture(from: source, allowCopy: !quick)) ?? []
            guard inputController === destination else { return }
            if !AccessibilityGuard.isTrusted && !IsSecureEventInputEnabled() && captured.isEmpty {
                openInputWindow(skill: skill.id == "free" ? nil : skill)
                inputController.viewModel?.session.error = String(
                    localized: "Allow Accessibility to capture selections, or paste manually.")
                return
            }
            if fresh {
                inputController.viewModel?.session.materials.add(captured)
                return
            }
            if captured.count == 1, case .selection(let text) = captured[0].source, skill.direct,
                skill.id == "dictionary"
            {
                openPopup(with: text, intent: .dictionary, providerID: skill.providerID)
                return
            }
            if !captured.isEmpty || skill.id != "free" { preserveDraft() }
            openInputWindow(skill: captured.isEmpty && skill.id == "free" ? nil : skill)
            guard let vm = inputController.viewModel else { return }
            if captured.count == 1, case .selection(let text) = captured[0].source, skill.id != "free" {
                vm.inputText = text
                if skill.direct, let modelContainer { vm.session.prepare(vm, context: modelContainer.mainContext) }
            } else {
                vm.session.materials.add(captured)
            }
        }
    }

    private var hasDraft: Bool {
        guard let vm = inputController.viewModel else { return false }
        return !vm.inputText.isEmpty || !vm.session.materials.items.isEmpty || !vm.session.output.isEmpty
            || vm.session.running || vm.session.pending != nil || vm.isRecording || !vm.session.notes.isEmpty
    }

    private func preserveDraft() {
        guard hasDraft else { return }
        inputController.minimize()
        previous.append(inputController)
        inputController = InputWindowController()
    }

    func handleScreenshotOCR() {
        Task { @MainActor in
            // Permission gate. CGRequestScreenCaptureAccess() returns immediately and
            // triggers an async system prompt; if it says "not yet trusted" we route
            // the user to System Settings instead of running with no pixels.
            if !ScreenCaptureGuard.isTrusted {
                if PermissionKind.screen.canRequest { await PermissionKind.screen.request() }
                openPopup(
                    with: "",
                    intent: .dictionary,
                    errorMessage: String(
                        localized:
                            "Screen Recording permission required. Open System Settings → Privacy & Security → Screen Recording to enable Richer."
                    )
                )
                return
            }

            guard let rect = await regionController.pickRegion() else {
                return  // user cancelled
            }
            // Action-bar dismiss has its own click-outside monitor, so make sure no
            // stale bar lingers from a previous capture.
            actionBarController.dismiss()

            guard let image = await ScreenshotCapture.capture(rect: rect) else {
                openPopup(
                    with: "",
                    intent: .dictionary,
                    errorMessage: String(localized: "Couldn't capture the selected region. Try again.")
                )
                return
            }

            do {
                let text: String
                do { text = try await OCRService.recognize(image) } catch OCRError.noText { text = "" }
                actionBarController.show(text: text, nearRect: rect) { [weak self] action in
                    guard let self else { return }
                    switch action {
                    case .refine:
                        self.openPopup(with: text, intent: .refine)
                    case .translate:
                        self.openPopup(with: text, intent: .translate)
                    case .reply:
                        self.openPopup(with: text, intent: .reply)
                    case .dictionary:
                        self.openPopup(with: text, intent: .dictionary)
                    case .attach:
                        self.openInputWindow()
                        if let bytes = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) {
                            self.inputController.viewModel?.session.materials.add([
                                Material(name: "Screenshot", source: .image(bytes))
                            ])
                        }
                    case .copy:
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                    }
                }
            } catch {
                openPopup(with: "", intent: .dictionary, errorMessage: error.localizedDescription)
            }
        }
    }

    func openPopup(
        with text: String, intent: WriteIntent, errorMessage: String? = nil, refineOptions: RefineOptions = .polish,
        replyContext: String = "", providerID: UUID? = nil
    ) {
        guard let modelContainer else {
            NSLog("[Richer] openPopup aborted: modelContainer not set")
            return
        }
        if intent != .dictionary, let skill = skills.list.first(where: { $0.id == intent.rawValue }) {
            preserveDraft()
            openInputWindow(skill: skill, prefilledText: text)
            guard let vm = inputController.viewModel else { return }
            vm.session.options = refineOptions
            vm.session.notes = replyContext
            if !text.isEmpty { vm.session.prepare(vm, context: modelContainer.mainContext) }
            return
        }
        let input = makeInput()
        input.inputText = text
        let viewModel = PopupViewModel(input: input, intent: intent)
        viewModel.onExpand = { [weak self, weak input] in
            guard let self, let input else { return }
            self.popupController.dismiss()
            self.preserveDraft()
            self.inputController.close()
            self.openInputWindow(transferred: input)
        }
        viewModel.selected = providerStore.providers.first { $0.id == providerID }
        viewModel.refineOptions = refineOptions
        viewModel.replyContext = replyContext
        if let errorMessage {
            viewModel.errorMessage = errorMessage
        }
        popupController.show(viewModel: viewModel, at: NSEvent.mouseLocation, modelContainer: modelContainer)
    }

    private func makeInput() -> InputViewModel {
        InputViewModel(
            providerStore: providerStore, actionCardStore: actionCardStore,
            library: skills)
    }

    func openInputWindow(skill: Skill? = nil, prefilledText: String? = nil, transferred: InputViewModel? = nil) {
        guard let modelContainer else { return }
        let vm = transferred ?? inputController.viewModel ?? makeInput()
        if let skill { vm.session.skill = skill }
        if let text = prefilledText { vm.inputText += (vm.inputText.isEmpty ? "" : "\n") + text }
        vm.onCaptions = { [weak self] in self?.openCaptionBar() }
        vm.caption = { [weak self] in self?.captionController.viewModel }
        vm.previousTask =
            previous.isEmpty
            ? nil
            : { [weak self] in
                guard let self, let prior = self.previous.popLast() else { return }
                self.inputController.close()
                self.inputController = prior
                self.openInputWindow()
            }
        inputController.show(
            viewModel: vm, modelContainer: modelContainer,
            onOpenHistory: { [weak self] in self?.openHistoryWindow() })
        events.emitEvent("Panel presented")
    }

    func attach(_ items: [Material]) {
        openInputWindow()
        inputController.viewModel?.session.materials.add(items)
    }

    func openCaptionBar() {
        inputController.viewModel?.stopDictation()
        captionController.show(coordinator: self)
    }

    func openHistoryWindow() {
        NSLog("[Richer] openHistoryWindow called")
        guard let modelContainer else {
            NSLog("[Richer] openHistoryWindow aborted: modelContainer not set")
            return
        }
        HistoryWindowController.shared.show(coordinator: self, modelContainer: modelContainer)
    }

    func rerun(entry: HistoryEntry) {
        switch entry.kind {
        case .agent:
            preserveDraft()
            openInputWindow(
                skill: skills.list.first { $0.id == entry.modeOrTargetLang } ?? .free, prefilledText: entry.originalText
            )
        case .refine:
            openPopup(with: entry.originalText, intent: .refine, refineOptions: entry.refineOptions)
        case .translate:
            openPopup(with: entry.originalText, intent: .translate)
        case .reply:
            openPopup(with: entry.originalText, intent: .reply, replyContext: entry.replyContext ?? "")
        case .dictionary:
            openPopup(with: entry.originalText, intent: .dictionary)
        }
    }
}

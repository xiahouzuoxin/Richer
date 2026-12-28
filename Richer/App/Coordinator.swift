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
    private(set) var inputController = InputWindowController()
    private let captionController = CaptionWindowController()
    private let hotkeys = HotkeyManager()
    private let selection = SelectionCapture()
    private let regionController = ScreenshotRegionController()
    private let actionBarController = ActionBarController()
    let skills = SkillLibrary()
    private enum TaskSlot {
        case saved(UUID)
        case draft(InputViewModel)
        case blank
    }
    private var back: [TaskSlot] = []
    private var forward: [TaskSlot] = []
    private var loadedHistory = false
    private var presentation = UUID()
    private var cleanup: Task<Void, Never>?
    private var retentionObserver: NSObjectProtocol?
    let providerStore: ProviderStore

    init(providerStore: ProviderStore? = nil, comparisonStore: ComparisonStore? = nil) {
        self.comparisonStore = comparisonStore ?? ComparisonStore()
        self.providerStore = providerStore ?? ProviderStore()
    }
    let comparisonStore: ComparisonStore
    var modelContainer: ModelContainer?

    private func scheduleCleanup() {
        cleanup?.cancel()
        cleanup = nil
        guard UserDefaults.standard.integer(forKey: HistoryWriter.retentionKey) > 0 else { return }
        cleanup = Task(priority:.background) { [weak self] in
            while !Task.isCancelled {
                if let context = self?.modelContainer?.mainContext { try? HistoryWriter.prune(context) }
                do { try await Task.sleep(for:.seconds(3600),tolerance:.seconds(300)) }
                catch { return }
            }
        }
    }

    func start() {
        scheduleCleanup()
        if retentionObserver == nil {
            retentionObserver = NotificationCenter.default.addObserver(forName:HistoryWriter.retentionChanged,object:nil,queue:.main) { [weak self] _ in
                Task { @MainActor in self?.scheduleCleanup() }
            }
        }
        comparisonStore.onChange = { [weak self] in self?.bindShortcuts() }
        skills.onChange = { [weak self] in self?.registerShortcuts() }
        registerShortcuts()
    }

    private func registerShortcuts() {
        for var card in comparisonStore.items
        where card.enabled && !card.automatic && !skills.list.contains(where: { $0.id == card.action.skillID }) {
            card.enabled = false
            comparisonStore.update(card)
        }
        bindShortcuts()
    }

    private func bindShortcuts() {
        let choices = comparisonStore.available(skills.list).map { $0.choice(skills.list) }
        hotkeys.register(
            skills: skills.list + choices, invoke: { [weak self] in self?.invoke($0) },
            screenshot: { [weak self] in self?.handleScreenshotOCR() },
            captions: { [weak self] in self?.openCaptionBar() },
            input: { [weak self] in self?.invoke(.free) })
    }

    func stop() {
        hotkeys.unregister()
        inputController.close()
        clearNavigation()
        cleanup?.cancel()
        if let retentionObserver { NotificationCenter.default.removeObserver(retentionObserver) }
        retentionObserver = nil
    }

    func openAsk() {
        openInputWindow()
        fillIfEnabled()
    }

    private func fillIfEnabled() {
        guard UserDefaults.standard.bool(forKey: "richer.clipboardOnWake"), !IsSecureEventInputEnabled() else { return }
        inputController.viewModel?.fillFromClipboard(.general)
    }

    func invoke(_ skill: Skill) {
        events.emitEvent("Shortcut")
        if NSApp.keyWindow is InputPanel || (skill.id == "free" && UserDefaults.standard.bool(forKey: "richer.blank")) {
            if skill.id == "free" { openAsk() } else { openInputWindow(skill: skill) }
            return
        }
        Task {
            let source = NSWorkspace.shared.frontmostApplication
            let quick =
                skill.id == "free" && NSWorkspace.shared.frontmostApplication?.bundleIdentifier != "com.apple.finder"
            if quick {
                openInputWindow()
            }
            let destination = presentation
            let captured = (try? await selection.capture(from: source, allowCopy: !quick)) ?? []
            guard presentation == destination else { return }
            if !AccessibilityGuard.isTrusted && !IsSecureEventInputEnabled() && captured.isEmpty {
                if !quick { openInputWindow(skill: skill.id == "free" ? nil : skill) }
                if skill.id == "free" { fillIfEnabled() }
                inputController.viewModel?.session.error = String(
                    localized: "Allow Accessibility to capture selections, or paste manually.")
                return
            }
            if quick {
                if captured.isEmpty { fillIfEnabled() } else { inputController.viewModel?.session.materials.add(captured) }
                return
            }
            if captured.count == 1, case .selection(let text) = captured[0].source, skill.direct,
                skill.id == "dictionary"
            {
                openPopup(with: text, intent: .dictionary, providerID: skill.providerID)
                return
            }
            if captured.isEmpty && skill.id == "free" { openAsk(); return }
            openInputWindow(skill: skill)
            guard let vm = inputController.viewModel else { return }
            if captured.count == 1, case .selection(let text) = captured[0].source, skill.id != "free" {
                vm.inputText = text
                if skill.direct, let modelContainer { vm.session.prepare(vm, context: modelContainer.mainContext) }
            } else {
                vm.session.materials.add(captured)
            }
        }
    }

    // Keep drafts in memory, never their windows. Completed turns are loaded
    // from SwiftData only when selected, so deletion and expiry stay effective.
    private func slot(_ vm: InputViewModel) -> TaskSlot {
        let session = vm.session
        if !vm.inputText.isEmpty || session.running || session.pending != nil || session.retry != nil
            || session.privateTools || !session.materials.items.isEmpty || vm.isRecording || session.skill.id == Skill.parallel.id
            || (session.output.isEmpty && !session.notes.isEmpty) { return .draft(vm) }
        if !session.chat.turns.isEmpty { return .saved(session.chat.id) }
        return session.output.isEmpty ? .blank : .draft(vm)
    }

    private func clearNavigation() {
        for case .draft(let vm) in back + forward {
            vm.cancelAll()
            vm.session.stop()
            vm.session.materials.clear()
            vm.stopDictation()
        }
        back = []
        forward = []
        loadedHistory = false
    }

    private func beginTask() -> InputViewModel {
        presentation = UUID()
        // Rejoining the newest end should never discard a draft on the forward side.
        back += forward.reversed().filter { if case .blank = $0 { return false }; return true }
        forward.removeAll()
        guard let vm = inputController.viewModel else { return makeInput() }
        let current = slot(vm)
        vm.stopDictation()
        switch current {
        case .draft:
            back.append(current)
            return makeInput()
        case .saved(let id):
            back.removeAll { if case .saved(let key) = $0 { return key == id }; return false }
            back.append(current)
        case .blank: break
        }
        vm.resetForFreshInput()
        return vm
    }

    private func loadHistory(excluding current: UUID) {
        guard !loadedHistory, let context = modelContainer?.mainContext else { return }
        var request = FetchDescriptor<HistoryEntry>(sortBy: [SortDescriptor(\.timestamp)])
        request.propertiesToFetch = [\.id]
        guard let entries = try? context.fetch(request) else { return }
        var known: Set<UUID> = [current]
        for entry in back + forward {
            switch entry {
            case .saved(let id): known.insert(id)
            case .draft(let vm): known.insert(vm.session.chat.id)
            case .blank: break
            }
        }
        back.insert(contentsOf: entries.filter { !known.contains($0.id) }.map { .saved($0.id) }, at: 0)
        loadedHistory = true
    }

    private func restoreSlot(_ item: TaskSlot, context: ModelContext) -> InputViewModel? {
        switch item {
        case .blank: return makeInput()
        case .draft(let vm): return vm
        case .saved(let id):
            let request = FetchDescriptor<HistoryEntry>(predicate: #Predicate { $0.id == id })
            guard let entry = try? context.fetch(request).first, let turns = try? entry.conversation() else { return nil }
            let vm = makeInput()
            vm.session.restore(entry, turns: turns, vm: vm)
            return vm
        }
    }

    private func navigate(older: Bool) {
        guard let context = modelContainer?.mainContext, let current = inputController.viewModel else { return }
        loadHistory(excluding: current.session.chat.id)
        while let item = older ? back.popLast() : forward.popLast() {
            guard let target = restoreSlot(item, context: context), target.session.chat.id != current.session.chat.id else { continue }
            let leaving = slot(current)
            current.stopDictation()
            if older { forward.append(leaving) } else { back.append(leaving) }
            presentation = UUID()
            openInputWindow(transferred: target, returning: true)
            return
        }
        configureNavigation(current)
    }

    private func configureNavigation(_ vm: InputViewModel) {
        var hasOlder = !back.isEmpty
        if !hasOlder && !loadedHistory, let context = modelContainer?.mainContext {
            let id = vm.session.chat.id
            var query = FetchDescriptor<HistoryEntry>(predicate: #Predicate { $0.id != id })
            query.fetchLimit = 1
            hasOlder = ((try? context.fetchCount(query)) ?? 0) > 0
        }
        vm.newCodexTask = { [weak self] choice in
            self?.openInputWindow()
            self?.inputController.viewModel?.session.override = choice
        }
        vm.newTask = { [weak self] in self?.openInputWindow() }
        vm.previousTask = hasOlder ? { [weak self] in self?.navigate(older: true) } : nil
        vm.nextTask = forward.isEmpty ? nil : { [weak self] in self?.navigate(older: false) }
        inputController.onCloseTasks = { [weak self] in self?.clearNavigation() }
    }

    private func captureAttachment() {
        guard let vm = inputController.viewModel else { return }
        let token = presentation
        Task {
            if !ScreenCaptureGuard.isTrusted && PermissionKind.screen.canRequest {
                await PermissionKind.screen.request()
            }
            guard token == presentation else { return }
            guard ScreenCaptureGuard.isTrusted else {
                vm.session.error = String(localized: "Enable Screen Recording in Privacy to capture a region.")
                return
            }
            inputController.minimize()
            let rect = await regionController.pickRegion()
            defer { if presentation == token { openInputWindow(returning: true) } }
            guard let rect, presentation == token else { return }
            guard let image = await ScreenshotCapture.capture(rect: rect),
                  let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            else { vm.session.error = String(localized: "Screenshot failed."); return }
            if presentation == token {
                vm.session.materials.add([Material(name: String(localized: "Screenshot"), source: .image(png))])
            }
        }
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
            providerStore: providerStore, comparisonStore: comparisonStore,
            library: skills)
    }

    func openInputWindow(skill: Skill? = nil, prefilledText: String? = nil, transferred: InputViewModel? = nil,
                         returning: Bool = false) {
        guard let modelContainer else { return }
        let base = returning ? inputController.viewModel : beginTask()
        let vm = transferred ?? base ?? makeInput()
        if let skill { vm.select(skill) }
        if !returning && transferred == nil && (skill == nil || skill?.id == "free"),
           let agent = providerStore.configuration(providerStore.defaultAgent) {
            vm.session.override = agent
        }
        if let text = prefilledText { vm.inputText += (vm.inputText.isEmpty ? "" : "\n") + text }
        vm.onScreenshot = { [weak self] in self?.captureAttachment() }
        vm.onCaptions = { [weak self] in self?.openCaptionBar() }
        vm.caption = { [weak self] in self?.captionController.viewModel }
        configureNavigation(vm)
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

    func resume(_ entry: HistoryEntry) throws {
        let turns = try entry.conversation()
        HistoryWindowController.shared.hide()
        openInputWindow()
        guard let vm = inputController.viewModel else { return }
        vm.session.restore(entry, turns: turns, vm: vm)
        // Opening a particular history row positions both arrows around that
        // session. Keep unfinished work reachable beyond the newest record.
        if let context = modelContainer?.mainContext {
            var query = FetchDescriptor<HistoryEntry>(sortBy: [SortDescriptor(\.timestamp)])
            query.propertiesToFetch = [\.id]
            let rows = try context.fetch(query)
            if let index = rows.firstIndex(where: { $0.id == entry.id }) {
                let drafts = back.filter { if case .draft = $0 { return true }; return false }
                let live = Set(drafts.compactMap { slot -> UUID? in
                    if case .draft(let vm) = slot { return vm.session.chat.id }
                    return nil
                })
                back = rows.prefix(index).filter { !live.contains($0.id) }.map { .saved($0.id) }
                forward = Array(drafts.reversed()) + rows.dropFirst(index + 1).reversed()
                    .filter { !live.contains($0.id) }.map { .saved($0.id) }
                loadedHistory = true
            }
        }
        configureNavigation(vm)
    }

    func rerun(entry: HistoryEntry) {
        switch entry.kind {
        case .agent:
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

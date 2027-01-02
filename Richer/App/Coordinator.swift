import AppKit
import Carbon.HIToolbox
import Observation
import SwiftData
import os

enum WriteIntent: String, Sendable, Equatable {
    case refine
    case translate
    case dictionary
}

@Observable
@MainActor
final class Coordinator {
    private let events = OSSignposter(subsystem: "com.zuoxin.Richer", category: "Interaction")
    private let popupController = PopupWindowController()
    private(set) var inputController = InputWindowController()
    let captionController = CaptionWindowController()
    private let hotkeys = HotkeyManager()
    private let selection = SelectionCapture()
    @ObservationIgnored private var captureTask: Task<Void,Never>?
    let regionController = ScreenshotRegionController()
    private let actionBarController = ActionBarController()
    let skills: SkillLibrary
    private enum TaskSlot {
        case saved(UUID)
        case draft(InputViewModel)
        case blank
    }
    private var back: [TaskSlot] = []
    private var forward: [TaskSlot] = []
    private var loadedHistory = false
    private var historyOffset = 0
    private var navigation: Task<Void,Never>?
    @ObservationIgnored private var historyProbe: Task<Void,Never>?
    private var parked: UUID?
    @ObservationIgnored lazy var notices = TaskNotices(owner:self)
    @ObservationIgnored lazy var schedules = ScheduleService(self,defaults:nativeDefaults)
    @ObservationIgnored lazy var telegram = TelegramService(self,defaults:nativeDefaults)
    @ObservationIgnored private var away: [UUID:InputViewModel] = [:]
    @ObservationIgnored private var delivery: [UUID:Int64] = [:]
    @ObservationIgnored private var deadlines: [UUID:Task<Void,Never>] = [:]
    var attentionChanged: (() -> Void)?
    private var cooling: Task<Void,Never>?

    private var presentation = UUID()
    @ObservationIgnored private var restoreRequest = UUID()
    @ObservationIgnored private var pressure: DispatchSourceMemoryPressure?
    private var cleanup: Task<Void, Never>?
    private var retentionObserver: NSObjectProtocol?
    let providerStore: ProviderStore
    static let temporaryLimitKey = "richer.temporaryChatLimit"
    static let temporaryRange = 1...20
    private(set) var temporaryLimit: Int

    func setTemporaryLimit(_ value: Int) {
        guard Self.temporaryRange.contains(value), value != temporaryLimit else { return }
        temporaryLimit = value
        nativeDefaults.set(value,forKey:Self.temporaryLimitKey)
        trimTemporaryChats()
    }

    // No duplicate LRU store. Reopening and background completion both count
    // as use. Only completed chats consume a slot, including the visible one.
    func trimTemporaryChats() {
        guard back.count + forward.count + 1 > temporaryLimit else { return }
        let current = inputController.viewModel
        var candidates = liveSessions.filter(\.eligibleForTemporaryLimit)
        let overflow = candidates.count - temporaryLimit
        guard overflow > 0 else { return }
        candidates.removeAll { $0 === current }
        candidates.sort { $0.temporaryLastUse < $1.temporaryLastUse }
        discardTemporary(Set(candidates.prefix(overflow).map { $0.session.chat.id }))
    }

    let nativeDefaults: UserDefaults
    var resourceAccess: Set<ResourceAccess> {
        didSet {
            ResourceAccess.save(resourceAccess,nativeDefaults)
            if let server = PluginKind.builtins.first(where:{ $0.plugin == .richer }) { PluginActivity.revoke(server.id) }
        }
    }
    var disabledNativeTools: Set<String> {
        didSet {
            nativeDefaults.set(Array(disabledNativeTools),forKey:"richer.disabledNativeTools")
            for server in PluginKind.builtins where disabledNativeTools.contains(server.plugin!.rawValue) {
                PluginActivity.revoke(server.id)
                if server.plugin == .captions && captionController.startedByAgent { captionController.close() }
            }
        }
    }

    init(providerStore: ProviderStore? = nil, defaults:UserDefaults = .standard) {
        let limit = defaults.integer(forKey:Self.temporaryLimitKey)
        temporaryLimit = Self.temporaryRange.contains(limit) ? limit : 5
        nativeDefaults = defaults
        resourceAccess = ResourceAccess.load(defaults)
        disabledNativeTools = Set(defaults.stringArray(forKey:"richer.disabledNativeTools") ?? [])
        skills = SkillLibrary(defaults:defaults)
        self.providerStore = providerStore ?? ProviderStore()
        inputController.coordinator = self
    }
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
        if pressure == nil {
            let source = DispatchSource.makeMemoryPressureSource(eventMask:[.warning,.critical],queue:.main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    NotificationCenter.default.post(name: TranscriptLayout.pressure, object:nil)
                    for vm in self.liveSessions { vm.discardPresentationCache() }
                    self.inputController.retireIfHidden(reuse:false)
                    self.parkSavedSession()
                }
            }
            pressure = source
            source.activate()
        }
        if retentionObserver == nil {
            retentionObserver = NotificationCenter.default.addObserver(forName:HistoryWriter.retentionChanged,object:nil,queue:.main) { [weak self] _ in
                Task { @MainActor in self?.scheduleCleanup() }
            }
        }
        skills.onChange = { [weak self] in self?.registerShortcuts() }
        registerShortcuts()
        if nativeDefaults.bool(forKey:"tg.enabled"), !telegram.needsCredential { telegram.start() }
        if nativeDefaults.data(forKey:"richer.schedules.v1") != nil { schedules.tick(clockChanged:true) }
    }

    private func registerShortcuts() {
        hotkeys.register(
            skills: skills.list, invoke: { [weak self] in self?.invoke($0) },
            screenshot: { [weak self] in self?.handleScreenshotOCR() },
            captions: { [weak self] in self?.openCaptionBar() },
            floating: { [weak self] in self?.invoke(.free) },
            standard: { [weak self] in self?.openStandardWindow() })
    }

    // A sidebar can disappear during the undo delay (collapse, window switch).
    // Resolve against the original store and recheck active work at commit time.
    private(set) var pendingDeletion = Set<UUID>()
    var deletionError: String?
    @ObservationIgnored private var deletionTask: Task<Void, Never>?

    func stageHistoryDeletion(_ ids: Set<UUID>, delay: Duration = .seconds(6)) {
        guard pendingDeletion.isEmpty, !ids.isEmpty, let store = modelContainer else { return }
        pendingDeletion = ids
        deletionTask = Task { [weak self, weak store] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard !Task.isCancelled, let self, self.pendingDeletion == ids else { return }
            defer { self.pendingDeletion.removeAll(); self.deletionTask = nil }
            guard let store, store === self.modelContainer else { return }
            let protected = self.liveSessions.filter { $0.inProgress || $0.isRecording || $0.awaitingApproval }
            let targets = Array(ids.subtracting(protected.map { $0.session.chat.id }))
            guard !targets.isEmpty else { return }
            do {
                let db = ModelContext(store)
                db.autosaveEnabled = false
                for row in try db.fetch(FetchDescriptor<HistoryEntry>(predicate:#Predicate { targets.contains($0.id) })) {
                    db.delete(row)
                }
                try db.save()
                for id in targets { self.viewed(id) }
                NotificationCenter.default.post(name: HistoryWriter.changed, object: nil)
            } catch { self.deletionError = error.localizedDescription }
        }
    }

    func undoHistoryDeletion() {
        deletionTask?.cancel()
        deletionTask = nil
        pendingDeletion.removeAll()
    }

    func stop() {
        undoHistoryDeletion()
        telegram.stop()
        schedules.stop()
        for task in deadlines.values { task.cancel() }
        notices.stop()
        pressure?.cancel()
        pressure = nil
        captureTask?.cancel()
        hotkeys.unregister()
        captionController.close()
        inputController.close()
        cleanup?.cancel()
        if let retentionObserver { NotificationCenter.default.removeObserver(retentionObserver) }
        retentionObserver = nil
    }

    private(set) var completedInBackground: UUID?
    func isViewing(_ id: UUID) -> Bool {
        if inputController.browser.scheduled { return false }
        guard let vm = inputController.viewModel, vm.session.chat.id == id,
              let window = (inputController.window as NSWindow?) ?? inputController.panel else { return false }
        // The nonactivating floating panel can be key while another app is active.
        return window.isKeyWindow && window.isVisible && !window.isMiniaturized &&
            window.occlusionState.contains(.visible)
    }

    func viewed(_ id: UUID) {
        notices.clear(id)
        if completedInBackground == id {
            completedInBackground = nil
            attentionChanged?()
        }
    }

    func returnToChat(_ id: UUID) {
        guard let context = modelContainer?.mainContext else { return }
        if let current = inputController.viewModel, current.session.chat.id == id {
            openInputWindow(transferred:current,returning:true)
        } else if let vm = liveSessions.first(where:{ $0.session.chat.id == id }) {
            select(vm)
        } else {
            Task { [weak self] in
                guard let self else { return }
                do {
                    if let entry = try context.fetch(FetchDescriptor<HistoryEntry>(predicate:#Predicate { $0.id == id })).first {
                        try await self.resume(entry)
                        return
                    }
                } catch {}
                self.viewed(id)
                self.openHistoryWindow()
            }
        }
    }

    func resumeLastTask() {
        if let id = completedInBackground {
            returnToChat(id)
        } else if let vm = inputController.viewModel {
            if case .blank = slot(vm) { navigate(older:true) }
            else { openInputWindow(transferred:vm,returning:true) }
        } else {
            openInputWindow()
            navigate(older:true)
        }
    }

    func openFloatingWindow() {
        inputController.prepareFloating { [weak self] in self?.openAsk() }
    }

    private func openAsk() {
        openInputWindow()
        fillIfEnabled()
    }

    private func fillIfEnabled() {
        guard UserDefaults.standard.bool(forKey: "richer.clipboardOnWake"), !IsSecureEventInputEnabled() else { return }
        inputController.viewModel?.fillFromClipboard(.general)
    }

    func invoke(_ skill: Skill) {
        events.emitEvent("Shortcut")
        let source = NSWorkspace.shared.frontmostApplication
        let ownWindow = (source?.processIdentifier == ProcessInfo.processInfo.processIdentifier || inputController.panel?.isKeyWindow == true) &&
            (NSApp.keyWindow is InputPanel || NSApp.keyWindow is ChatWindow)
        inputController.prepareFloating { [weak self] in
            self?.startShortcut(skill, ownWindow: ownWindow, source:source)
        }
    }

    static func includeSelection(_ defaults: UserDefaults = .standard) -> Bool {
        !defaults.bool(forKey: "richer.blank")
    }

    private func startShortcut(_ skill: Skill, ownWindow: Bool, source:NSRunningApplication?) {
        captureTask?.cancel()
        if ownWindow || (skill.id == "free" && !Self.includeSelection()) {
            if skill.id == "free" { openAsk() } else { openInputWindow(skill: skill) }
            return
        }
        // Prepare the editor in the shortcut callback. Accessibility lookup
        // must never block the first keystroke or overwrite a newer task.
        let passive = skill.id == "free"
        openInputWindow(skill: passive ? nil : skill)
        guard let target = inputController.viewModel else { return }
        let edit = target.editRevision
        let routing = target.session.routing
        let provider = target.session.override
        let revision = target.session.materials.revision
        let destination = presentation
        captureTask = Task {
            @MainActor func current() -> Bool {
                guard !Task.isCancelled, presentation == destination else { return false }
                guard inputController.viewModel === target,
                      target.session.routing == routing, target.session.override == provider,
                      target.acceptsSelection(revision, edit:edit, skillID:skill.id),
                      let panel = inputController.panel, panel.isVisible, panel.attachedSheet == nil else { return false }
                if let editor = panel.firstResponder as? NSTextView {
                    return editor is RicherInputTextView && !editor.hasMarkedText() && editor.string.isEmpty
                }
                return true
            }
            guard current() else { return }
            let result: SelectionCapture.Result?
            let denied: Bool
            do {
                result = try await selection.capture(from:source, intent:passive ? .include : .plugin(direct:skill.direct), current:current)
                denied = false
            } catch {
                result = nil
                denied = (error as? SelectionCaptureError) == .accessibilityDenied
            }
            let captured = result?.materials ?? []
            let directText = result?.directText(for:skill)
            guard current() else { return }
            if denied && !IsSecureEventInputEnabled() {
                if passive { fillIfEnabled() }
                inputController.viewModel?.session.error = String(
                    localized: "Allow Accessibility to capture selections, or paste manually.")
                return
            }
            if passive {
                if captured.isEmpty { fillIfEnabled() } else { inputController.viewModel?.session.materials.add(captured) }
                return
            }
            if let text = directText, skill.id == "dictionary" {
                inputController.minimize()
                openPopup(with: text, intent: .dictionary, providerID: skill.providerID)
                return
            }
            // No selection is a normal invocation. Keep the ready editor and its focus.
            guard !captured.isEmpty else { return }
            let vm = target
            if captured.count == 1, case .selection(let text) = captured[0].source {
                vm.inputText = text
                if let source, directText != nil, skill.id == "refine" || skill.id == "translate" {
                    vm.selectionTarget = SelectionTarget(source,text:text)
                }
                if directText != nil, let modelContainer { vm.session.prepare(vm, context: modelContainer.mainContext, clearDraft: true) }
            } else {
                vm.session.materials.add(captured)
            }
        }
    }

    // Keep drafts in memory, never their windows. Completed turns are loaded
    // from SwiftData only when selected, so deletion and expiry stay effective.
    private func slot(_ vm: InputViewModel) -> TaskSlot {
        let session = vm.session
        let unsent = session.oneTurnAgent != nil || !session.materials.items.isEmpty
        if vm.awaitingApproval || !session.agentInput.pending.isEmpty || session.agentInput.active != nil || (session.error != nil && !session.lastInput.isEmpty) || session.savingTemporary || session.saveFailed || !session.agentInput.unconfirmed.isEmpty || !vm.followUps.isEmpty || !vm.inputText.isEmpty || session.running || session.pending != nil || session.retry != nil
            || (session.temporary && !session.chat.turns.isEmpty) || unsent || vm.isRecording { return .draft(vm) }
        if !session.chat.turns.isEmpty { return .saved(session.chat.id) }
        return session.output.isEmpty ? .blank : .draft(vm)
    }

    private func clearNavigation() {
        choices.removeAll()
        presentation = UUID()
        restoreRequest = UUID()
        for case .draft(let vm) in back + forward {
            vm.session.stop(discard:true)
            vm.session.materials.clear()
            vm.stopDictation()
        }
        back = []
        forward = []
        loadedHistory = false
        historyOffset = 0
        navigation?.cancel()
        historyProbe?.cancel()
        cooling?.cancel()
        parked = nil
    }

    private func beginTask() -> InputViewModel {
        presentation = UUID()
        // Rejoining the newest end should never discard a draft on the forward side.
        back += forward.reversed().filter { if case .blank = $0 { return false }; return true }
        forward.removeAll()
        if let parked { back.append(.saved(parked)); self.parked = nil }
        guard let vm = inputController.viewModel else { return makeInput() }
        let current = slot(vm)
        switch current {
        case .draft:
            vm.stopDictation()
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

    private func reportHistoryError() {
        inputController.viewModel?.session.error = String(localized:"Could not open this chat. Try again from the sidebar.")
    }

    private nonisolated static func ids(_ db: ModelContainer, offset:Int) async throws -> [UUID] {
        let context = ModelContext(db)
        var request = FetchDescriptor<HistoryEntry>(sortBy:[SortDescriptor(\.timestamp, order:.reverse), SortDescriptor(\.id)])
        request.propertiesToFetch = [\.id]
        request.fetchLimit = 32
        request.fetchOffset = offset
        return try context.fetch(request).map(\.id)
    }

    private func navigate(older: Bool) {
        guard let context = modelContainer?.mainContext, let current = inputController.viewModel else { return }
        navigation?.cancel()
        restoreRequest = UUID()
        let token = restoreRequest
        let original = presentation
        func valid() -> Bool { token == restoreRequest && original == presentation && inputController.viewModel === current }
        func move(_ target:InputViewModel) {
            guard valid() else { return }
            let leaving = slot(current)
            current.stopDictation()
            if older { back.removeLast(); forward.append(leaving) }
            else { forward.removeLast(); back.append(leaving) }
            presentation = UUID()
            openInputWindow(transferred: target, returning: true)
        }
        switch older ? back.last : forward.last {
        case .blank:
            let vm = makeInput()
            vm.session.temporary = HistoryWriter.temporaryByDefault
            move(vm)
        case .draft(let vm): move(vm)
        default:
            navigation = Task { [weak self] in
                guard let self else { return }
                defer { if self.restoreRequest == token { self.navigation = nil } }
                do {
                    while valid() && !Task.isCancelled {
                        if older && back.isEmpty && !loadedHistory {
                            let ids = try await Self.ids(context.container, offset:historyOffset)
                            guard valid(), !Task.isCancelled else { return }
                            historyOffset += ids.count
                            loadedHistory = ids.count < 32
                            var known = Set(liveSessions.map { $0.session.chat.id })
                            for case .saved(let id) in forward { known.insert(id) }
                            back = ids.reversed().filter { !known.contains($0) }.map(TaskSlot.saved)
                            continue
                        }
                        guard case .saved(let id) = older ? back.last : forward.last else {
                            configureNavigation(current)
                            return
                        }
                        var query = FetchDescriptor<HistoryEntry>(predicate:#Predicate { $0.id == id })
                        query.fetchLimit = 1
                        guard let entry = try context.fetch(query).first else {
                            if older { back.removeLast() } else { forward.removeLast() }
                            continue
                        }
                        let vm = try await restored(entry)
                        guard valid(), !Task.isCancelled, !entry.isDeleted else { return }
                        move(vm)
                        return
                    }
                } catch { if valid() && !Task.isCancelled { reportHistoryError() } }
            }
        }
    }

    // Release completed, saved sessions even when they finished in the background.
    private func compact(_ vm:InputViewModel) {
        guard case .saved(let id) = slot(vm) else { return }
        for i in back.indices { if case .draft(let v) = back[i], v === vm { back[i] = .saved(id) } }
        for i in forward.indices { if case .draft(let v) = forward[i], v === vm { forward[i] = .saved(id) } }
    }

    func windowRetired() {
        restoreRequest = UUID()
        cooling?.cancel()
        guard let vm = inputController.viewModel else { return }
        vm.discardPresentationCache()
        if vm.session.temporary { trimTemporaryChats() }
        guard case .saved = slot(vm) else { return }
        cooling = Task { [weak self, weak vm] in
            do { try await Task.sleep(for:.seconds(5), tolerance:.seconds(1)) } catch { return }
            guard let self, let vm, self.inputController.viewModel === vm else { return }
            self.parkSavedSession()
        }
    }

    private func parkSavedSession() {
        guard inputController.panel == nil, inputController.window == nil,
              let vm = inputController.viewModel, case .saved(let id) = slot(vm) else { return }
        parked = id
        inputController.browser.current = nil
        inputController.scheduleMemoryRelief()
    }

    private nonisolated static func hasPrevious(_ db:ModelContainer, excluding id:UUID) async -> Bool {
        guard !Task.isCancelled else { return false }
        let context = ModelContext(db)
        context.autosaveEnabled = false
        var query = FetchDescriptor<HistoryEntry>(predicate:#Predicate { $0.id != id })
        query.fetchLimit = 1
        query.propertiesToFetch = [\.id]
        return (try? context.fetch(query).isEmpty) == false
    }

    func bindTaskEvents(_ vm: InputViewModel) {
        vm.session.didFinish = { [weak self, weak vm] completed in
            guard let self, let vm else { return }
            self.awayFinished(vm,completed)
            if completed, let turn = vm.session.chat.turns.last, !self.isViewing(vm.session.chat.id) {
                self.completedInBackground = vm.session.chat.id
                self.notices.post(.init(vm.session.chat.id, .completion, turn.id))
            }
            self.compact(vm)
            if vm.session.temporary {
                vm.temporaryLastUse = .now
                self.trimTemporaryChats()
            }
            if self.inputController.viewModel === vm {
                self.inputController.retireIfHidden()
                if self.inputController.window == nil && self.inputController.panel == nil { self.windowRetired() }
            }
            self.attentionChanged?()
        }
        vm.session.grantChanged = { [weak self, weak vm] in
            guard let self, let vm else { return }
            let id = vm.session.chat.id
            self.grantUpdated(vm)
            if let grant = vm.session.grant {
                self.notices.post(.init(id, .approval, grant.id))
            } else {
                self.notices.clear(id, kind:.approval)
            }
            self.attentionChanged?()
        }
    }

    private func configureNavigation(_ vm: InputViewModel) {
        vm.pluginHost = self
        bindTaskEvents(vm)
        vm.onScreenshot = { [weak self] in self?.captureAttachment() }
        vm.onCaptions = { [weak self] in self?.openCaptionBar() }
        vm.caption = { [weak self] in self?.captionController.viewModel }
        historyProbe?.cancel()
        historyProbe = nil
        let hasOlder = !back.isEmpty
        if !hasOlder && !loadedHistory, let db = modelContainer {
            let id = vm.session.chat.id
            historyProbe = Task(priority:.utility) { [weak self, weak vm] in
                guard await Self.hasPrevious(db, excluding:id), !Task.isCancelled,
                      let self, let vm, self.inputController.viewModel === vm,
                      vm.session.chat.id == id else { return }
                vm.previousTask = { [weak self] in self?.navigate(older:true) }
            }
        }
        vm.branchQuestion = { [weak self,weak vm] id, model, send in
            guard let self, let vm, self.inputController.viewModel === vm,
                  !vm.executing, !vm.isRecording, let db = self.modelContainer,
                  let question = vm.session.chat.turns.first(where:{ $0.id == id }),
                  let prefix = vm.session.chat.branch(before:id) else { return }
            let draft = self.makeInput()
            let skill = vm.library.list.first { $0.enabled && $0.id == question.skillID }
            draft.select(skill ?? .free)
            draft.session.startBranch(prefix,from:vm.session,question:question)
            if let selected = model ?? vm.session.provider(vm.providerStore) {
                draft.chooseModel(selected)
            }
            draft.inputText = question.question
            self.select(draft,updateDetail:vm.standard)
            // Never silently replay tool effects, captured audio, or lost file inputs.
            if send, skill != nil || question.skillID == "free",
               question.canRegenerateText, !draft.session.privateTools,
               draft.session.provider(draft.providerStore)?.kind.isRicherConnection == true {
                draft.session.prepare(draft,context:db.mainContext,clearDraft:true)
            }
        }
        vm.newCodexTask = { [weak self] choice in
            self?.openInputWindow()
            self?.inputController.viewModel?.session.override = choice
        }
        vm.newTemporary = { [weak self] in
            self?.openInputWindow()
            self?.inputController.viewModel?.session.temporary = true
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
            let selection = await regionController.pickRegion()
            defer { if presentation == token { openInputWindow(returning: true) } }
            guard let selection, presentation == token else { return }
            guard let image = await ScreenshotCapture.capture(rect:selection.rect,overlayID:selection.overlayID,maxEdge:2048)
            else { vm.session.error = String(localized: "Screenshot failed."); return }
            if presentation == token {
                vm.session.materials.add([Material(name: String(localized: "Screenshot"), source: .capture(image))])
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

            guard let selection = await regionController.pickRegion() else {
                return  // user cancelled
            }
            // Action-bar dismiss has its own click-outside monitor, so make sure no
            // stale bar lingers from a previous capture.
            actionBarController.dismiss()

            guard let image = await ScreenshotCapture.capture(rect:selection.rect,overlayID:selection.overlayID,maxEdge:2048) else {
                openPopup(
                    with: "",
                    intent: .dictionary,
                    errorMessage: String(localized: "Couldn't capture the selected region. Try again.")
                )
                return
            }

            let rect = selection.rect
            actionBarController.show(image:image, nearRect:rect) { [weak self] action, result in
                guard let self else { return }
                let text = result ?? ""
                switch action {
                case .refine, .translate:
                    self.openPopup(with:text, intent:action == .translate ? .translate : .refine,
                                   fallbackImage:text.isEmpty ? image : nil)
                case .attach:
                    self.openInputWindow()
                    self.inputController.viewModel?.session.materials.add([
                        Material(name:String(localized:"Screenshot"),source:.capture(image),recognized:result)
                    ])
                case .dictionary:
                    self.openPopup(with: text, intent: .dictionary)
                case .copy:
                    let screenshot = NSImage(cgImage:image,size:rect.size)
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.writeObjects([screenshot])
                }
            }
        }
    }

    func openPopup(
        with text: String, intent: WriteIntent, errorMessage: String? = nil, refineOptions: RefineOptions = .polish,
        providerID: UUID? = nil, fallbackImage:CGImage? = nil
    ) {
        guard let modelContainer else {
            NSLog("[Richer] openPopup aborted: modelContainer not set")
            return
        }
        if intent != .dictionary, let skill = skills.list.first(where: { $0.id == intent.rawValue }) {
            openInputWindow(skill: skill, prefilledText: text)
            guard let vm = inputController.viewModel else { return }
            vm.session.options = refineOptions
            if !text.isEmpty {
                vm.session.prepare(vm, context:modelContainer.mainContext, clearDraft:true)
            } else if let fallbackImage {
                let session = vm.session
                guard !Materials.legacyTextOnly, session.imagePolicy(providerStore).vision,
                      let destination = session.provider(providerStore) else {
                    session.error = String(localized:"No text detected. Try another selection.")
                    return
                }
                let item = Material(name:String(localized:"Screenshot"),source:.capture(fallbackImage),recognized:"")
                let files = session.materials
                files.configureImages(vision:true,writing:true)
                files.add([item])
                let token = presentation
                Task { [weak self] in
                    await files.waitForRead(item.id)
                    guard let self, self.presentation == token, self.inputController.viewModel === vm,
                          session.materials === files, files.items.count == 1, files.items.first?.id == item.id,
                          files.items.first?.usable == true, vm.inputText.isEmpty, session.skill == skill,
                          session.provider(self.providerStore)?.sameRequest(as:destination) == true else { return }
                    session.prepare(vm,context:modelContainer.mainContext,clearDraft:true)
                }
            }
            return
        }
        let input = makeInput()
        input.session.temporary = HistoryWriter.temporaryByDefault
        input.inputText = text
        let viewModel = PopupViewModel(input: input, intent: intent)
        viewModel.onExpand = { [weak self, weak input] in
            guard let self, let input else { return }
            self.popupController.dismiss()
            self.openInputWindow(transferred: input)
        }
        viewModel.selected = providerStore.providers.first { $0.id == providerID }
        viewModel.refineOptions = refineOptions
        if let errorMessage {
            viewModel.errorMessage = errorMessage
        }
        popupController.show(viewModel: viewModel, at: NSEvent.mouseLocation, modelContainer: modelContainer)
    }

    private var choices: [ChatSession.ModelChoice] = []

    private func makeInput() -> InputViewModel {
        let vm = InputViewModel(providerStore:providerStore, library:skills)
        vm.session.choiceChanged = { [weak self] choice in
            guard let self else { return }
            self.choices.removeAll { $0.chatID == choice.chatID }
            if self.choices.count >= 32 { self.choices.removeFirst() }
            self.choices.append(choice)
        }
        return vm
    }

    func openInputWindow(skill: Skill? = nil, prefilledText: String? = nil, transferred: InputViewModel? = nil,
                         returning: Bool = false, updateDetail: Bool = false) {
        guard let modelContainer else { return }
        let leavingTemporary = inputController.viewModel?.session.temporary == true
        let base = returning ? inputController.viewModel : beginTask()
        let vm = transferred ?? base ?? makeInput()
        if !returning && transferred == nil {
            vm.session.temporary = HistoryWriter.temporaryByDefault
        }
        if let skill { vm.select(skill) }
        if !returning && transferred == nil && (skill == nil || skill?.id == "free"),
           let agent = providerStore.configuration(providerStore.defaultAgent) {
            vm.session.override = agent
        }
        if let text = prefilledText { vm.inputText += (vm.inputText.isEmpty ? "" : "\n") + text }
        configureNavigation(vm)
        if HistoryWriter.offline { vm.session.temporary = true }
        inputController.show(
            viewModel: vm, modelContainer: modelContainer, updateDetail: updateDetail,
            onOpenHistory: { [weak self] in self?.openHistoryWindow() })
        if vm.session.temporary { vm.temporaryLastUse = .now }
        if leavingTemporary || vm.session.temporary { trimTemporaryChats() }
        if !updateDetail || isViewing(vm.session.chat.id) { viewed(vm.session.chat.id) }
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

    func openHistoryWindow() { openStandardWindow(search: true) }

    func openStandardWindow(search: Bool = false) {
        guard let modelContainer else { return }
        if inputController.window == nil {
            let vm = inputController.viewModel ?? makeInput()
            if inputController.viewModel == nil {
                vm.session.temporary = HistoryWriter.temporaryByDefault
                vm.session.override = providerStore.configuration(providerStore.defaultAgent)
            }
            configureNavigation(vm)
            inputController.prepare(viewModel:vm, modelContainer:modelContainer, openingStandard:true,
                                    onOpenHistory:{ [weak self] in self?.openHistoryWindow() })
        }
        inputController.showStandard(search: search)
        if let id = parked {
            parked = nil
            let token = presentation
            let request = UUID()
            restoreRequest = request
            Task {
                let context = modelContainer.mainContext
                do {
                    if let entry = try context.fetch(FetchDescriptor<HistoryEntry>(predicate:#Predicate { $0.id == id })).first {
                        let vm = try await restored(entry)
                        guard request == restoreRequest, token == presentation, inputController.window != nil, let current = inputController.viewModel, !current.inProgress,
                              current.session.chat.turns.isEmpty, !entry.isDeleted else { return }
                        select(vm, updateDetail:true)
                    }
                } catch { if token == presentation { reportHistoryError() } }
            }
        }
    }

    var liveSessions: [InputViewModel] {
        var seen = Set<UUID>()
        var result = [InputViewModel]()
        if let current = inputController.viewModel {
            seen.insert(current.session.chat.id)
            result.append(current)
        }
        for (id,vm) in away where seen.insert(id).inserted { result.append(vm) }
        for stack in [back,forward] {
            for case .draft(let vm) in stack.reversed() where seen.insert(vm.session.chat.id).inserted {
                result.append(vm)
            }
        }
        return result
    }

    // IDs are captured when the user requests removal. Recheck eligibility at
    // confirmation, and never mutate a stored entry or cancel a running task.
    func discardTemporary(_ ids:Set<UUID>) {
        let targets = liveSessions.filter { ids.contains($0.session.chat.id) && $0.canDiscardTemporary }
        guard !targets.isEmpty else { return }
        let removed = Set(targets.map { $0.session.chat.id })
        for id in removed { notices.clear(id) }
        func matches(_ slot:TaskSlot) -> Bool {
            if case .draft(let vm) = slot { return removed.contains(vm.session.chat.id) }
            return false
        }
        back.removeAll(where:matches)
        forward.removeAll(where:matches)
        choices.removeAll { removed.contains($0.chatID) }
        if let id = completedInBackground, removed.contains(id) {
            completedInBackground = nil
            attentionChanged?()
        }
        let current = inputController.viewModel
        for vm in targets {
            vm.resetForFreshInput()
            if vm === current {
                presentation = UUID()
                restoreRequest = UUID()
                navigation?.cancel()
                vm.session.temporary = HistoryWriter.temporaryByDefault
                vm.session.override = providerStore.configuration(providerStore.defaultAgent)
            }
        }
        if let current { configureNavigation(current) }
        inputController.scheduleMemoryRelief()
    }

    func selectSession(_ id: UUID, context: ModelContext, savedAfter cutoff: Date? = nil) async throws {
        try Task.checkCancellation()
        restoreRequest = UUID()
        let current = inputController.viewModel?.session.chat.id == id
        if current && cutoff == nil { return }
        let live = liveSessions.first { $0.session.chat.id == id }
        if cutoff == nil, let live { select(live,updateDetail:true); return }
        var request = FetchDescriptor<HistoryEntry>(predicate:#Predicate { $0.id == id })
        request.fetchLimit = 1
        guard let entry = try context.fetch(request).first, !entry.isDeleted,
              cutoff.map({ entry.timestamp > $0 }) ?? true else {
            throw ToolFailure(String(localized:"This chat was deleted or has expired."))
        }
        if current { return }
        if let live { select(live,updateDetail:true) }
        else { try await resume(entry,updateDetail:true) }
    }

    func select(_ vm: InputViewModel, updateDetail: Bool = false) {
        let id = vm.session.chat.id
        back += forward.reversed()
        forward.removeAll()
        back.removeAll {
            switch $0 {
            case .saved(let key): return key == id
            case .draft(let draft): return draft.session.chat.id == id
            case .blank: return true
            }
        }
        if let previous = inputController.viewModel {
            previous.stopDictation()
            let old = slot(previous)
            if case .blank = old {} else { back.append(old) }
        }
        presentation = UUID()
        openInputWindow(transferred:vm, returning:true, updateDetail:updateDetail)
    }

    private nonisolated static func decodeTranscript(_ data: Data, images:[String:Data]? = nil) async throws -> [ChatSession.Turn] {
        try Task.checkCancellation()
        if let images { return try HistoryEntry.decode(data, images:images) }
        return try JSONDecoder().decode([ChatSession.Turn].self,from:data)
    }

    private func restored(_ entry:HistoryEntry) async throws -> InputViewModel {
        let turns: [ChatSession.Turn]
        if let data = entry.transcript { turns = try await Self.decodeTranscript(data) }
        else { turns = try entry.conversation() }
        try Task.checkCancellation()
        guard !turns.isEmpty, !entry.isDeleted else { throw TaskIssue("Chat unavailable.") }
        let vm = makeInput()
        vm.session.restore(entry, turns:turns, vm:vm)
        if let choice = choices.last(where:{ $0.chatID == entry.id }) {
            vm.session.restoreChoice(choice,store:providerStore)
        }
        return vm
    }

    func resume(_ entry: HistoryEntry, updateDetail: Bool = false) async throws {
        try Task.checkCancellation()
        // A later selection wins even when the first decode finishes first.
        let request = UUID()
        restoreRequest = request
        let token = presentation
        let vm: InputViewModel
        await Task.yield()
        guard !Task.isCancelled, request == restoreRequest, token == presentation, !entry.isDeleted else { return }
        do { vm = try await restored(entry) }
        catch {
            guard !Task.isCancelled, request == restoreRequest, token == presentation else { return }
            throw error
        }
        guard !Task.isCancelled, request == restoreRequest, token == presentation, !entry.isDeleted else { return }
        select(vm, updateDetail:updateDetail)
    }

    func rerun(entry: HistoryEntry) {
        let token = UUID()
        restoreRequest = token
        let current = presentation
        Task {
            do {
                let turns: [ChatSession.Turn]
                if let data = entry.transcript { turns = try await Self.decodeTranscript(data, images:[:]) }
                else { turns = try entry.conversation() }
                guard restoreRequest == token, current == presentation, !entry.isDeleted,
                      let last = turns.last else { return }
                let skill = skills.list.first { $0.id == last.skillID && $0.enabled } ?? .free
                openInputWindow(skill: skill, prefilledText: last.question)
                guard let vm = inputController.viewModel else { return }
                vm.session.options = entry.refineOptions
                if var provider = providerStore.providers.first(where: { HistoryWriter.destination($0) == entry.destinationID }) {
                    provider.defaultModel = last.model
                    vm.session.override = provider
                } else if let engine = last.engine, engine != .richer {
                    vm.session.override = engine.configuration(model:last.model)
                }
                else { vm.session.error = String(localized:"Check the connection before sending.") }
                if !last.attachments.isEmpty || last.inputs?.isEmpty == false {
                    vm.session.error = String(localized:"Check the connection and reattach any files you need.")
                }
            } catch {
                if restoreRequest == token && current == presentation { reportHistoryError() }
            }
        }
    }
}

extension Coordinator {
    func remoteSession(_ id:UUID) async throws -> InputViewModel {
        if let vm = liveSessions.first(where:{ $0.session.chat.id == id }) { return vm }
        guard let vm = try await scheduleLog(id) else { throw TaskIssue("Chat unavailable.") }
        return vm
    }

    // A deleted log starts fresh. Never resurrect a deleted transcript from a parked window.
    func scheduleLog(_ id:UUID) async throws -> InputViewModel? {
        guard let context = modelContainer?.mainContext else { throw TaskIssue("Enable saved history.") }
        var query = FetchDescriptor<HistoryEntry>(predicate:#Predicate { $0.id == id })
        query.fetchLimit = 1
        guard let entry = try context.fetch(query).first, !entry.isDeleted else { return nil }
        if let vm = liveSessions.first(where:{ $0.session.chat.id == id }) { return vm }
        let vm = try await restored(entry)
        return liveSessions.first(where:{ $0.session.chat.id == id }) ?? vm
    }

    func runAway(_ prompt:String, continuing existing:InputViewModel? = nil, scheduledResults:Int? = nil,
                 destination:String, telegram send:Bool, agent:String = "richer") throws -> UUID {
        guard let context = modelContainer?.mainContext, HistoryWriter.savesChats, !HistoryWriter.offline,
              away.count < 4 else { throw TaskIssue("Enable saved history or wait for a free slot.") }
        let vm = existing ?? makeInput()
        let session = vm.session
        guard !session.running, !session.temporary, !session.savingTemporary, session.pending == nil,
              !vm.awaitingApproval, vm.inputText.isEmpty, vm.followUps.isEmpty, !vm.isRecording,
              session.materials.items.isEmpty, session.skill.id == Skill.free.id,
              !pendingDeletion.contains(session.chat.id) else { throw TaskIssue("Chat busy or unavailable.") }
        vm.pluginHost = self
        if let scheduledResults {
            guard session.routing.pluginID == nil, session.codexOptions.skill == nil,
                  let config = providerStore.awayModel(agent), config.scheduleKey == destination
            else { throw TaskIssue("Review the model or private context on Mac.") }
            if existing != nil, liveSessions.contains(where:{ $0 === vm }) {
                guard session.provider(providerStore)?.scheduleKey == destination else { throw TaskIssue("Chat model changed.") }
            } else { session.override = config }
            session.scheduledResults = scheduledResults
        }
        defer { if !session.running { session.scheduledResults = nil } }
        if scheduledResults == nil, existing == nil, agent != "richer" {
            guard let config = providerStore.awayModel(agent) else { throw TaskIssue("Agent unavailable.") }
            session.override = config
        }
        let plan = try session.makePlan(vm,submitted:prompt)
        // Richer also sets privateSession for prior tool records. Keep that
        // execution flag intact. It does not make a saved chat temporary.
        let savedToolFollowUp = existing != nil && plan.provider.kind.isRicherConnection &&
            session.privateTools && !session.temporary && plan.batches == 0 &&
            !session.needsReattachment && session.requestMaterials.items.isEmpty &&
            UserDefaults.standard.object(forKey:HistoryWriter.toolsKey) as? Bool != false
        guard plan.provider.scheduleKey == destination, !session.requiresReview(plan),
              !plan.privateSession || savedToolFollowUp else {
            throw TaskIssue("Review the model or private context on Mac.")
        }
        bindTaskEvents(vm)
        let id = session.chat.id
        session.run(plan,store:providerStore,context:context)
        guard session.running else { throw TaskIssue("Task could not start.") }
        away[id] = vm
        if send { delivery[id] = telegram.recipient }
        return id
    }

    // Telegram commands and scheduled runs carry an explicit destination.
    func taskDelivery(_ id:UUID) -> Bool? {
        guard away[id] != nil else { return nil }
        return delivery[id] != nil && delivery[id] == telegram.recipient
    }

    func canMonitor(_ session:TaskSession) -> Bool {
        guard nativeDefaults.bool(forKey:"tg.enabled"), !session.temporary,
              telegram.visible(session.chat.id) else { return false }
        return taskDelivery(session.chat.id) ?? true
    }

    private func awayFinished(_ vm:InputViewModel,_ completed:Bool) {
        let session = vm.session
        let id = session.chat.id
        let deliver = taskDelivery(id) == true && canMonitor(session)
        let run:Schedule.Run?
        if away.removeValue(forKey:id) != nil {
            delivery[id] = nil
            let failure = session.saveFailed && !completed ? "Could not save run history." : session.chat.turns.last?.failureReason
            run = schedules.finished(id,success:completed,failure:failure)
        } else { run = nil }
        if deliver {
            let turn = session.chat.turns.last?.id
            telegram.result(id, text:completed ? session.output : "Task stopped or failed. Check Richer on Mac.",
                            pictures:completed ? session.pictures : []) { [weak self] sent in
                if !sent, let run { self?.schedules.deliveryFailed(run,turn:turn) }
            }
        }
    }

    private func grantUpdated(_ vm:InputViewModel) {
        let id = vm.session.chat.id
        deadlines.removeValue(forKey:id)?.cancel()
        if nativeDefaults.bool(forKey:"tg.enabled") { telegram.clearGrant(id) }
        guard let grant = vm.session.grant else { return }
        if canMonitor(vm.session) {
            let grantID = grant.id
            telegram.approvalNotices.notify(id,origin:away[id] == nil ? .local : .remoteOrScheduled) { [weak self, weak vm] in
                guard let self, let session = vm?.session, session.chat.id == id,
                      let current = session.grant, current.id == grantID, self.canMonitor(session) else { return }
                self.telegram.approval(id,current)
            }
        }
        if away[id] != nil {
            deadlines[id] = Task { [weak vm] in
                do { try await Task.sleep(for:.seconds(600)) } catch { return }
                if let session = vm?.session, session.grant?.id == grant.id {
                    session.stop(failure:session.scheduledRun ? "Approval timed out after 10 minutes." : nil)
                }
            }
        }
    }
}

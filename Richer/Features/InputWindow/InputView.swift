import AVFoundation
import AppKit
import Observation
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct InputView: View {
    @Bindable var viewModel: InputViewModel
    @Environment(\.modelContext) private var modelContext
    @Environment(\.openSettings) private var openSettings
    var onClose: () -> Void
    var onPinChanged: (Bool) -> Void
    var onOpenHistory: () -> Void

    @AppStorage("richer.markdown") private var markdown = true
    @State private var initialSkill: Skill?
    @State private var showSkills = false
    @State private var dropping = false
    @State private var importFiles = false
    @State private var batch: CardBatch?
    @State private var pendingDrops = 0
    @State private var highlighted = 0
    @State private var showPalette = false
    @State private var writingOptions = false
    @State private var pausedCaption = false
    private var session: TaskSession { viewModel.session }
    private var parallel: Bool { session.skill.id == "cards" }
    private var choices: [Skill] {
        let query = viewModel.inputText.hasPrefix("/") ? String(viewModel.inputText.dropFirst()) : ""
        return ([Skill.free] + viewModel.library.list.filter(\.enabled) + [.parallel])
            .filter {
                query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)
                    || $0.displayName.localizedCaseInsensitiveContains(query)
            }
    }

    private var hasFiles: Bool { !session.materials.items.isEmpty }
    private var hasResult: Bool { session.running || !session.output.isEmpty || !session.status.isEmpty }
    private var suggestions: [Skill] {
        guard hasFiles, !showPalette, !hasResult, session.skill.id == "free", session.error == nil else { return [] }
        let ids =
            session.materials.items.count > 1
            ? ["compare", "summary", "translate"] : ["summary", "translate", "refine"]
        return ids.compactMap { id in viewModel.library.list.first { $0.id == id && $0.enabled } }
    }
    private var editorHeight: CGFloat {
        return viewModel.inputText.prefix(43).count > 42 || viewModel.inputText.contains("\n") ? 92 : 46
    }
    private var desiredHeight: CGFloat {
        if parallel || hasResult || session.retry != nil || showPalette { return 520 }
        var height = 124 + editorHeight
        if hasFiles { height += 44 }
        if session.materials.notice != nil { height += 38 }
        if session.materials.items.contains(where: { $0.error != nil || ($0.ready && !$0.usable) }) { height += 28 }
        if session.error != nil { height += 42 }
        if !suggestions.isEmpty { height += CGFloat(54 + suggestions.count * 38) }
        return height
    }

    var body: some View {
        @Bindable var session = session
        VStack(alignment: .leading, spacing: 12) {
            topToolbar
            if hasFiles || session.materials.notice != nil {
                MaterialsBar(materials: session.materials)
            }
            if !parallel && (hasResult || session.retry != nil) {
                TaskResultView(session: session, store: viewModel.providerStore)
                Divider()
            }
            inputBlock
            if showPalette || !suggestions.isEmpty { skillList.layoutPriority(-1) }
            if let error = session.error, !hasResult && !parallel && session.retry == nil {
                HStack {
                    Text(error).lineLimit(2).help(error).foregroundStyle(.secondary)
                    if error == String(localized: "Allow Accessibility to capture selections, or paste manually.") {
                        PermissionButton(kind: .accessibility)
                    }
                    Spacer()
                    Button("OK") { session.error = nil }
                }
            }
            if parallel && viewModel.hasTranslateCard { languageRow }
            if parallel {
                if let error = session.error { Text(error).foregroundStyle(.orange) }
                cardsList
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 21).padding(.vertical, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(PanelMaterial().allowsHitTesting(false))
        .ignoresSafeArea(.container, edges: .top)
        .overlay {
            if dropping {
                ZStack {
                    RoundedRectangle(cornerRadius: 12).fill(.regularMaterial)
                    RoundedRectangle(cornerRadius: 12).stroke(.tint, lineWidth: 3)
                    Label("Drop to attach", systemImage: "arrow.down.doc").font(.title3)
                }.allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL, .image], isTargeted: $dropping) { providers in
            receive(providers)
            return true
        }
        .fileImporter(isPresented: $importFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) {
            result in
            do { session.materials.add(Material.files(try result.get())) } catch {
                session.error = error.localizedDescription
            }
        }
        .sheet(isPresented: $showSkills) {
            VStack {
                SkillsView(library: viewModel.library, store: viewModel.providerStore, initial: initialSkill) {
                    pick($0)
                    showSkills = false
                }
                Button("Done") { showSkills = false }.keyboardShortcut(.cancelAction)
            }.padding().frame(width: 720, height: 525)
        }
        .sheet(item: $batch) { group in
            VStack(alignment: .leading, spacing: 12) {
                Text("Review recipients").font(.headline)
                ScrollView {
                    ForEach(group.entries.indices, id: \.self) { index in
                        let plan = group.entries[index].1
                        DisclosureGroup(plan.provider.destination + " · " + plan.skill.name) {
                            Text(plan.requests.flatMap(\.messages).map(\.content).joined(separator: "\n"))
                                .textSelection(.enabled)
                            Text("Requests: \(plan.requests.count) · Images: \(plan.requests[0].images.count)")
                        }.padding(6)
                    }
                }
                HStack {
                    Spacer()
                    Button("Cancel") { batch = nil }.keyboardShortcut(.cancelAction)
                    Button("Send and run") {
                        batch = nil
                        execute(group)
                    }.buttonStyle(.borderedProminent)
                }
            }.padding().frame(width: 550, height: 410)
        }
        .sheet(item: $session.pending) { plan in
            SendReview(plan: plan, session: session) {
                session.run(plan, store: viewModel.providerStore, context: modelContext)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if session.error == String(localized: "Allow Accessibility to capture selections, or paste manually."),
                AccessibilityGuard.isTrusted
            {
                session.error = nil
            }
        }
        .onChange(of: desiredHeight, initial: true) { _, height in
            DispatchQueue.main.async { viewModel.resize(height) }
        }
        .onChange(of: viewModel.inputText) { _, value in
            if parallel { viewModel.resetAllResults() }
            highlighted = 0
            showPalette = value.hasPrefix("/") && !value.contains("\n")
        }
        .onChange(of: session.materials.revision) { _, _ in
            session.pending = nil
            session.retry = nil
            session.error = nil
            viewModel.resetAllResults()
        }
        .onChange(of: session.materials.removal) { _, _ in
            if !session.sourceIDs.isEmpty { session.invalidate() }
        }
        .onChange(of: viewModel.library.list) { _, items in
            if let updated = items.first(where: { $0.id == session.skill.id && $0.enabled }) {
                session.skill = updated
            } else if !parallel {
                session.skill = .free
            }
            viewModel.rebuildViewModels()
        }
        .onChange(of: viewModel.providerStore.providers) { old, new in
            guard let choice = session.override, let before = old.first(where: { $0.id == choice.id }),
                let after = new.first(where: { $0.id == choice.id }),
                before.defaultModel != after.defaultModel && choice.defaultModel == before.defaultModel else { return }
            session.override = after
        }
        .onChange(of: viewModel.actionCardStore.cards) { _, _ in viewModel.rebuildViewModels() }
        .onChange(of: session.running) { wasRunning, running in
            if wasRunning && !running && session.error == nil && !session.output.isEmpty && session.status != "Stopped"
            {
                if viewModel.inputText.trimmingCharacters(in: .whitespacesAndNewlines) == session.lastInput { viewModel.inputText = "" }
                if session.skill.id != "dictionary" {
                    if !session.skill.writing && session.skill.id != "free" {
                        session.override = session.lastProvider
                        session.skill = .free
                    }
                }
            }
        }
    }

    private func receive(_ providers: [NSItemProvider]) {
        let destination = session.chat.id
        pendingDrops += 1
        Task { @MainActor in
            defer { pendingDrops -= 1 }
            for provider in providers {
                let file = provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
                let type = file ? UTType.fileURL.identifier : UTType.image.identifier
                let data: Data? = await withCheckedContinuation { continuation in
                    provider.loadDataRepresentation(forTypeIdentifier: type) { data, _ in
                        continuation.resume(returning: data)
                    }
                }
                guard destination == session.chat.id else { return }
                if let data, file, let url = URL(dataRepresentation: data, relativeTo: nil), url.isFileURL {
                    session.materials.add(Material.files([url]))
                } else if let data, !file {
                    session.materials.add([Material(name: "Image", source: .image(data))])
                } else {
                    session.materials.notice = "Could not read drop. Save it in Finder and try again."
                }
            }
        }
    }

    private func pick(_ skill: Skill) {
        if viewModel.inputText.hasPrefix("/") { viewModel.inputText = "" }
        session.retry = nil
        showPalette = false
        session.skill = skill
        if parallel { viewModel.rebuildViewModels() }
        session.error = nil
    }

    private func submit() {
        guard pendingDrops == 0 else {
            session.error = "Receiving attachments…"
            return
        }
        if viewModel.isRecording {
            viewModel.toggleDictation()
            return
        }
        if showPalette {
            if choices.indices.contains(highlighted) { pick(choices[highlighted]) }
            return
        }
        if parallel { runAllCards() } else { session.prepare(viewModel, context: modelContext) }
    }

    private var skillList: some View {
        let rows = showPalette ? Array(choices.prefix(9)) : suggestions
        return VStack(alignment: .leading, spacing: 6) {
            Divider().padding(.horizontal, -21)
            Text(showPalette ? "Skills" : "Suggested skills").font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary).padding(.top, 5)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, skill in
                            Button {
                                pick(skill)
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: skill.symbol).frame(width: 20).foregroundStyle(.tint)
                                    Text(skill.displayName).fontWeight(.medium)
                                    Text(hint(skill)).foregroundStyle(.secondary).lineLimit(1)
                                    Spacer()
                                    Text("⌘\(index + 1)").foregroundStyle(.secondary)
                                }.padding(.horizontal, 10).frame(height: 38).contentShape(Rectangle())
                            }.buttonStyle(.plain).background(
                                index == (showPalette ? highlighted : 0) ? Color.accentColor.opacity(0.11) : .clear,
                                in: .rect(cornerRadius: 8)
                            ).keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command).id(index)
                        }
                    }
                }.onChange(of: highlighted) { _, value in proxy.scrollTo(value) }
            }
        }
    }

    private func hint(_ skill: Skill) -> String {
        switch skill.id {
        case "compare": String(localized: "Compare differences with sources")
        case "summary": String(localized: "Extract conclusions and next steps")
        case "translate": String(localized: "Translate extracted text")
        default: ""
        }
    }

    private var skillMenu: some View {
        Menu {
            ForEach([Skill.free] + viewModel.library.list.filter(\.enabled) + [.parallel]) { skill in
                Button {
                    pick(skill)
                } label: {
                    Label(skill.displayName, systemImage: skill.symbol)
                }
            }
            Divider()
            Button("Edit skills…") {
                initialSkill = viewModel.library.list.first { $0.id == session.skill.id }
                showSkills = true
            }
        } label: {
            AccentMenuLabel(title: session.skill.displayName, limit: 138)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).padding(.horizontal, 10).frame(height: 30)
        .background(Color.accentColor.opacity(0.1), in: .rect(cornerRadius: 8)).disabled(session.running)
    }

    @ViewBuilder private var connection: some View {
        if !parallel {
            ConnectionMenu(
                store: viewModel.providerStore, selected: session.provider(viewModel.providerStore),
                dictionary: session.skill.id == "dictionary"
            ) { session.override = $0 }
            .disabled(session.running)
        }
    }

    private func saveSkill() {
        initialSkill = Skill(
            name: "", instruction: (session.lastSkill ?? session.skill).instruction, providerID: session.override?.id)
        showSkills = true
    }

    private var topToolbar: some View {
        @Bindable var session = session
        return HStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 32, height: 32)
            Text(hasResult ? session.lastSkill?.displayName ?? "Richer" : "Richer")
                .font(.system(size: 16, weight: .semibold)).lineLimit(1)
            if hasResult {
                Text(session.lastProvider?.label ?? "").foregroundStyle(.secondary).lineLimit(1)
            } else {
                Text("New task").foregroundStyle(.secondary)
            }
            Spacer()
            if hasResult && !session.running {
                Button("Save as skill…", action: saveSkill).buttonStyle(.link)
                if !session.chat.turns.isEmpty {
                    Button { markdown.toggle() } label: {
                        Label(markdown ? "Source" : "Markdown", systemImage: markdown ? "chevron.left.forwardslash.chevron.right" : "textformat")
                    }
                    .buttonStyle(.borderless)
                    .help(markdown ? "Show source" : "Render Markdown")
                }
            }
            if session.skill.writing {
                iconButton(systemName: "slider.horizontal.3", help: "Writing options") { writingOptions = true }
                    .popover(isPresented: $writingOptions) {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(session.skill.displayName).font(.headline)
                            switch session.skill.id {
                            case "translate": languageRow
                            case "refine": RefineOptionsView(options: $session.options, compact: true)
                            default: ReplyContextView(context: $session.notes) { writingOptions = false; submit() }
                            }
                            Button("Edit prompt…") {
                                writingOptions = false
                                initialSkill = session.skill
                                showSkills = true
                            }.buttonStyle(.link)
                        }.padding().frame(width: 390)
                    }.disabled(session.running)
            }
            iconButton(systemName: "clock.arrow.circlepath", help: "History", action: onOpenHistory)
            iconButton(systemName: viewModel.pinned ? "pin.fill" : "pin", help: "Keep window on top") {
                viewModel.pinned.toggle()
                onPinChanged(viewModel.pinned)
            }
            if parallel {
                iconButton(systemName: "arrow.clockwise", help: "Re-run expanded cards") { runExpandedOrAll() }
            }
            Menu {
                if let previous = viewModel.previousTask {
                    Button("Close and return to previous task", action: previous)
                }
                Button("New task") { viewModel.resetForFreshInput() }
                Button("Captions", action: viewModel.onCaptions)
                if !parallel {
                    Button("Preview request…") { session.prepare(viewModel, context: modelContext, preview: true) }
                        .disabled(session.running || viewModel.isRecording || pendingDrops > 0)
                }
                Toggle("Review draft in a second step", isOn: $session.review)
                Button("Save as skill…", action: saveSkill)
                Button("Read aloud") { SpeechSynthesizer.shared.toggle(viewModel.inputText) }
                    .disabled(viewModel.inputText.isEmpty)
                Button("Copy input") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(viewModel.inputText, forType: .string)
                }.disabled(viewModel.inputText.isEmpty)
                Button("Close", action: onClose)
                Button("Settings…") { openSettings() }
            } label: {
                Image(systemName: "ellipsis.circle")
            }.menuStyle(.borderlessButton).fixedSize().menuIndicator(.hidden)

        }
    }

    /// Microphone label shown in the listening status line. If the user pinned a
    /// specific device in the chevron menu, show its name. Otherwise show whatever
    /// the OS has set as the default input (re-read each render, so the label updates
    /// if the user changes it in System Settings → Sound → Input).
    private var activeMicName: String {
        if let uid = viewModel.sttDeviceUID,
            let picked = AudioDeviceList.availableMicrophones().first(where: { $0.uniqueID == uid })
        {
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
                if let caption = viewModel.caption(), caption.isRecording {
                    pausedCaption = true
                } else {
                    viewModel.toggleDictation()
                }
            }
            .confirmationDialog("Captions are listening", isPresented: $pausedCaption) {
                Button("Insert captions") { viewModel.inputText += viewModel.caption()?.displayText ?? "" }
                Button("Pause captions and dictate") {
                    if let caption = viewModel.caption(), caption.isRecording { caption.toggleMic() }
                    viewModel.toggleDictation()
                }
            }
            .foregroundStyle(viewModel.isRecording ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))

            Menu {
                Section("Language") {
                    ForEach(STTLocaleOption.allCases) { option in
                        Button {
                            viewModel.sttLocale = option.code
                        } label: {
                            if viewModel.sttLocale == option.code {
                                Label(option.label, systemImage: "checkmark")
                            } else {
                                Text(option.label)
                            }
                        }
                    }
                }
                Section("Microphone") {
                    Button {
                        viewModel.sttDeviceUID = nil
                    } label: {
                        if viewModel.sttDeviceUID == nil {
                            Label("System default", systemImage: "checkmark")
                        } else {
                            Text("System default")
                        }
                    }
                    ForEach(AudioDeviceList.availableMicrophones()) { device in
                        Button {
                            viewModel.sttDeviceUID = device.uniqueID
                        } label: {
                            if viewModel.sttDeviceUID == device.uniqueID {
                                Label(device.name, systemImage: "checkmark")
                            } else {
                                Text(device.name)
                            }
                        }
                    }
                }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 12, height: 26)
                    .contentShape(.rect)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(viewModel.isRecording)
            .help("Dictation language & microphone")
        }
    }

    // MARK: - Input block

    private var inputBlock: some View {
        VStack(spacing: 12) {
            ZStack(alignment: .topLeading) {
                RicherTextEditor(
                    text: $viewModel.inputText,
                    placeholder: String(localized: "Ask Richer or type / for skills"),
                    onSubmit: submit,
                    onPaste: { board in
                        let items = Material.pasteboard(board)
                        session.materials.add(items)
                        return !items.isEmpty
                    },
                    onEscape: {
                        if showPalette {
                            showPalette = false
                        } else if session.running {
                            session.stop()
                        } else {
                            viewModel.hide()
                        }
                    },
                    onDown: {
                        highlighted = showPalette ? (highlighted + 1) % max(1, min(choices.count, 9)) : 0
                        showPalette = true
                    },
                    onUp: {
                        guard showPalette else { return false }
                        highlighted = max(0, highlighted - 1)
                        return true
                    }
                )
                .frame(height: editorHeight)
                PlaceholderOverlay(
                    text: !session.chat.turns.isEmpty
                        ? String(localized: "Ask a follow-up") : String(localized: "Ask Richer or type / for skills"),
                    isVisible: viewModel.inputText.isEmpty)
            }.layoutPriority(1)
            HStack(spacing: 12) {
                attachButton
                skillMenu
                connection
                dictationControl
                Spacer(minLength: 0)
                if let err = viewModel.sttErrorMessage {
                    if err == SpeechRecognitionError.microphoneDenied.errorDescription {
                        PermissionButton(kind: .microphone)
                    } else if err == SpeechRecognitionError.speechRecognitionDenied.errorDescription {
                        PermissionButton(kind: .speech)
                    }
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
                if session.running {
                    Button("Stop") { session.stop() }
                } else {
                    Button(action: submit) {
                        HStack {
                            Text(viewModel.isRecording ? "Finish" : "Run")
                            Image(systemName: "return")
                        }.font(.body.weight(.medium)).padding(.horizontal, 14).frame(height: 31)
                            .foregroundStyle(.white).background(Color.accentColor, in: Capsule())
                    }.buttonStyle(.plain).disabled(pendingDrops > 0)
                }
            }
        }
    }

    private var attachButton: some View {
        iconButton(systemName: "plus", help: "Attach files") { importFiles = true }
            .frame(width: 30, height: 30)
            .background(Color.primary.opacity(0.065), in: Circle())
    }

    // MARK: - Language row

    private var languageRow: some View {
        return HStack(spacing: 10) {
            sourcePicker
            Image(systemName: "arrow.left.arrow.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            targetPicker
        }
        .padding(8)
        .background(.thinMaterial, in: .rect(cornerRadius: 8))
    }

    private var sourcePicker: some View {
        Picker(
            "",
            selection: Binding(
                get: { viewModel.sourceOverride ?? "auto" },
                set: { viewModel.sourceOverride = $0 == "auto" ? nil : $0 }
            )
        ) {
            Text("Auto-detect").tag("auto")
            ForEach(LanguageOptions.codes, id: \.self) { code in
                Text(LanguageDetector.displayName(for: code)).tag(code)
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var targetPicker: some View {
        Picker(
            "",
            selection: Binding(
                get: { viewModel.targetOverride ?? "auto" },
                set: { viewModel.targetOverride = $0 == "auto" ? nil : $0 }
            )
        ) {
            Text("Auto (en ↔ zh)").tag("auto")
            ForEach(LanguageOptions.codes, id: \.self) { code in
                Text(LanguageDetector.displayName(for: code)).tag(code)
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .frame(maxWidth: .infinity, alignment: .trailing)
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
                                        if cardVM.isExpanded {
                                            cardVM.collapse()
                                        } else if cardVM.isStreaming || !cardVM.result.isEmpty {
                                            cardVM.isExpanded = true
                                        } else {
                                            runCards([cardVM])
                                        }
                                    },
                                    onRerun: { runCards([cardVM]) }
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
        .background(.thinMaterial, in: .rect(cornerRadius: 10))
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

    private var cards: [CardViewModel] {
        viewModel.enabledCards.compactMap { viewModel.cardViewModels[$0.id] }
    }

    private func runExpandedOrAll() {
        let expanded = cards.filter(\.isExpanded)
        runCards(expanded.isEmpty ? cards : expanded)
    }

    private func runAllCards() { runCards(cards) }

    private func runCards(_ cards: [CardViewModel]) {
        guard pendingDrops == 0 else { return }
        session.error = nil
        var entries: [(CardViewModel, TaskPlan)] = []
        for card in cards {
            do {
                let plan = try card.session.makePlan(viewModel)
                entries.append((card, plan))
            } catch {
                card.session.error = error.localizedDescription
                card.isExpanded = true
            }
        }
        guard !entries.isEmpty else { return }
        let group = CardBatch(entries: entries)
        if entries.contains(where: { $0.0.session.requiresReview($0.1) }) {
            batch = group
        } else {
            execute(group)
        }
    }

    private func execute(_ group: CardBatch) {
        for (card, plan) in group.entries where viewModel.cardViewModels[card.card.id] === card {
            card.isExpanded = true
            card.cancel()
            if plan.skill.id == "translate" { card.resolvedTargetLanguage = plan.target }
            card.session.run(plan, store: viewModel.providerStore, context: modelContext)
        }
    }
}

enum LanguageOptions {
    static let codes: [String] = [
        "en", "zh", "ja", "ko", "es", "fr", "de", "pt", "ru", "it",
    ]
}

// One system backdrop for the entire panel. AppKit adapts the material to
// appearance and accessibility settings without any per-frame drawing.
private struct PanelMaterial: NSViewRepresentable {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    func makeNSView(context: Context) -> NSVisualEffectView {
        let effect = NSVisualEffectView()
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        return effect
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = reduceTransparency ? .windowBackground : .popover
    }
}

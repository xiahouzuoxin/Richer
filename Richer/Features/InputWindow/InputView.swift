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

    @State private var initialSkill: Skill?
    @State private var showSkills = false
    @State private var dropping = false
    @State private var importFiles = false
    @State private var batch: CardBatch?
    @State private var pendingDrops = 0
    @State private var highlighted = 0
    @State private var showPalette = false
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

    private var desiredHeight: CGFloat {
        if parallel || session.running || !session.output.isEmpty || session.error != nil || showPalette { return 520 }
        return 212 + (session.materials.items.isEmpty ? 0 : 50) + (session.skill.id == "free" ? 0 : 55)
    }

    var body: some View {
        @Bindable var session = session
        VStack(alignment: .leading, spacing: 9) {
            topToolbar
            if !session.materials.items.isEmpty || session.materials.notice != nil {
                MaterialsBar(materials: session.materials)
            }
            inputBlock
            if showPalette {
                ScrollView {
                    VStack {
                        ForEach(Array(choices.prefix(9).enumerated()), id: \.element.id) { index, skill in
                            Button {
                                pick(skill)
                            } label: {
                                HStack {
                                    Label(skill.displayName, systemImage: skill.symbol)
                                    Spacer()
                                    Text("⌘\(index + 1)").foregroundStyle(.secondary)
                                }.contentShape(Rectangle()).padding(5)
                            }.buttonStyle(.plain).background(
                                index == highlighted ? Color.accentColor.opacity(0.15) : Color.clear,
                                in: .rect(cornerRadius: 6)
                            ).keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                        }
                    }
                }.frame(maxHeight: 200)
            }
            if session.skill.id == "translate" || (parallel && viewModel.hasTranslateCard) { languageRow }
            if session.skill.id == "refine" { RefineOptionsView(options: $session.options, compact: true) }
            if session.skill.id == "reply" { ReplyContextView(context: $session.notes, onGenerate: submit) }
            if parallel {
                if let error = session.error { Text(error).foregroundStyle(.orange) }
                cardsList
            } else if session.running || !session.output.isEmpty || session.error != nil || !session.status.isEmpty {
                TaskResultView(session: session, store: viewModel.providerStore)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.bottom, 12).padding(.top, 12)
        .frame(minWidth: 560, minHeight: 190, alignment: .top)
        .background(.regularMaterial)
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
        .onChange(of: session.materials.removal) { _, _ in session.invalidate() }
        .onChange(of: viewModel.library.list) { _, items in
            if let updated = items.first(where: { $0.id == session.skill.id && $0.enabled }) {
                session.skill = updated
            } else if !parallel {
                session.skill = .free
            }
            viewModel.rebuildViewModels()
        }
        .onChange(of: viewModel.actionCardStore.cards) { _, _ in viewModel.rebuildViewModels() }
        .onChange(of: session.running) { wasRunning, running in
            if wasRunning && !running && session.error == nil && !session.output.isEmpty && session.status != "Stopped"
            {
                if viewModel.inputText == session.lastInput { viewModel.inputText = "" }
                if session.skill.id != "dictionary" {
                    session.override = session.lastProvider
                    session.skill = .free
                }
            }
        }
    }

    private func receive(_ providers: [NSItemProvider]) {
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

    private var topToolbar: some View {
        @Bindable var session = session
        return HStack(spacing: 10) {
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
                    initialSkill = nil
                    showSkills = true
                }
            } label: {
                Label(session.skill.displayName, systemImage: session.skill.symbol)
            }
            .menuStyle(.borderlessButton).fixedSize().disabled(session.running)
            if !parallel {
                ConnectionMenu(
                    store: viewModel.providerStore, selected: session.provider(viewModel.providerStore),
                    dictionary: session.skill.id == "dictionary"
                ) { session.override = $0 }
                .disabled(session.running)
            }
            Spacer()
            iconButton(systemName: viewModel.pinned ? "pin.fill" : "pin", help: "Keep window on top") {
                viewModel.pinned.toggle()
                onPinChanged(viewModel.pinned)
            }
            if parallel {
                iconButton(systemName: "arrow.clockwise", help: "Re-run expanded cards") { runExpandedOrAll() }
            }
            iconButton(systemName: "clock.arrow.circlepath", help: "History", action: onOpenHistory)
            Menu {
                if let previous = viewModel.previousTask {
                    Button("Close and return to previous task", action: previous)
                }
                Button("New task") { viewModel.resetForFreshInput() }
                Button("Captions", action: viewModel.onCaptions)
                Toggle("Review draft in a second step", isOn: $session.review)
                Button("Save as skill…") {
                    initialSkill = Skill(
                        name: "", instruction: session.skill.instruction, providerID: session.override?.id)
                    showSkills = true
                }
                Button("Settings…") { openSettings() }
            } label: {
                Image(systemName: "ellipsis.circle")
            }.menuStyle(.borderlessButton).fixedSize().menuIndicator(.hidden)
            iconButton(systemName: "xmark", help: "Close", action: onClose)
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
        VStack(alignment: .leading, spacing: 4) {
            ZStack(alignment: .topLeading) {
                RicherTextEditor(
                    text: $viewModel.inputText,
                    placeholder: String(localized: "Ask Richer, drop files or type / for skills…"),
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
                .frame(minHeight: 50, maxHeight: 100)
                PlaceholderOverlay(
                    text: String(localized: "Ask Richer, drop files or type / for skills…"),
                    isVisible: viewModel.inputText.isEmpty)
            }
            HStack(spacing: 8) {
                iconButton(systemName: "plus", help: "Attach files") { importFiles = true }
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
                if session.running {
                    Button("Stop") { session.stop() }
                } else {
                    Button(action: submit) {
                        Label(
                            viewModel.isRecording ? "Finish" : "Run",
                            systemImage: viewModel.isRecording ? "stop.fill" : "arrow.up.circle.fill"
                        )
                        .font(.body.weight(.medium))
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .foregroundStyle(.white).background(Color.accentColor, in: Capsule())
                    }.buttonStyle(.plain).disabled(pendingDrops > 0)
                }
            }
        }
        .padding(10)
        .background(.thinMaterial, in: .rect(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
        )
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
        if entries.contains(where: { $0.1.batches > 0 || $0.1.privateSession && !$0.1.provider.isLocal }) {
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

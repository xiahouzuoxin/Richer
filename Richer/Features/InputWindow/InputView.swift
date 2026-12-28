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

    @AppStorage(ChatText.sizeKey) private var size = ChatText.defaultSize
    @AppStorage("richer.markdown") private var markdown = true
    @State private var initialSkill: Skill?
    @State private var showComparison = false
    @State private var showMCP = false
    @State private var showCodex = false
    @State private var composer = CodexComposer()
    @State private var terminal: CodexTerminalRequest?
    private var workspace: Material? { session.materials.items.first { $0.directory != nil } }
    private var completing: Bool { nativeCodex && composer.token != nil }
    private var nativeCodex: Bool { !parallel && session.skill.id != "dictionary" && session.override?.kind == .codex }
    @State private var showSkills = false
    @State private var dropping = false
    @State private var batch: ComparisonBatch?
    @State private var pendingDrops = 0
    @State private var highlighted = 0
    @State private var showPalette = false
    @State private var writingOptions = false
    @State private var pausedCaption = false
    private var session: TaskSession { viewModel.session }
    private var parallel: Bool { session.skill.id == Skill.parallel.id }
    private var choices: [Skill] {
        let query = viewModel.inputText.hasPrefix("/") ? String(viewModel.inputText.dropFirst()) : ""
        return ((nativeCodex ? [Skill.free] : [Skill.free, .automatic]) + viewModel.library.list.filter(\.enabled) + [.parallel])
            .filter {
                query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)
                    || $0.displayName.localizedCaseInsensitiveContains(query)
            }
    }

    private var hasFiles: Bool { !session.materials.items.isEmpty }
    private var hasResult: Bool { session.running || !session.output.isEmpty || !session.status.isEmpty }
    private var suggestions: [Skill] {
        guard !nativeCodex, !session.routing.automatic, hasFiles, !showPalette, !hasResult, session.skill.id == "free", session.error == nil else { return [] }
        let ids = ["translate", "refine", "reply"]
        return ids.compactMap { id in viewModel.library.list.first { $0.id == id && $0.enabled } }
    }
    private var editorHeight: CGFloat {
        return viewModel.inputText.prefix(43).count > 42 || viewModel.inputText.contains("\n") ? 92 : 46
    }
    private var desiredHeight: CGFloat {
        if completing {
            let count = composer.loading ? 7 : max(1,min(8,composer.rows.count))
            return min(520, 182 + editorHeight + (hasFiles ? 44 : 0) + CGFloat(count * 38))
        }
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
                MaterialsBar(materials: session.materials, codex:nativeCodex ? session.codexOptions : nil)
            }
            if !parallel && !completing && (hasResult || session.retry != nil) {
                TaskResultView(session: session, store: viewModel.providerStore)
                Divider()
            }
            inputBlock
            if completing { codexList.layoutPriority(-1) }
            else if showPalette || !suggestions.isEmpty { skillList.layoutPriority(-1) }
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
            if parallel && viewModel.hasTranslation { languageRow }
            if parallel {
                if let error = session.error { Text(error).foregroundStyle(.orange) }
                comparisonList
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 21).padding(.vertical, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(RicherSurface())
        .ignoresSafeArea(.container, edges: .top)
        .overlay {
            if dropping {
                ZStack {
                    RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .windowBackgroundColor))
                    RoundedRectangle(cornerRadius: 12).stroke(.tint, lineWidth: 3)
                    Label("Drop to attach", systemImage: "arrow.down.doc").font(.title3)
                }.allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL, .image], isTargeted: $dropping) { providers in
            receive(providers)
            return true
        }
        .sheet(item:$terminal) { CodexTerminal(request:$0) }
        .onDisappear { composer.dismiss() }
        .onChange(of:nativeCodex, initial:true) { _, enabled in
            showPalette = !enabled && viewModel.inputText.hasPrefix("/")
            refreshCompletion()
        }
        .onChange(of:workspace?.id) { _, _ in refreshCompletion() }
        .sheet(isPresented: $showComparison) {
            ComparisonSettingsView(store: viewModel.comparisonStore, library: viewModel.library, providerStore: viewModel.providerStore)
        }
        .sheet(isPresented: $showMCP) { MCPTools(vm: viewModel) }
        .sheet(isPresented: $showSkills) {
            VStack {
                SkillsView(library: viewModel.library, store: viewModel.providerStore, comparisons: viewModel.comparisonStore, initial: initialSkill) {
                    pick($0)
                    showSkills = false
                }
                Button("Done") { showSkills = false }.keyboardShortcut(.cancelAction)
            }.padding().frame(width: 720, height: 525).richerSurface()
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
            }.padding().frame(width: 550, height: 410).richerSurface()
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
            if nativeCodex { refreshCompletion() }
            showPalette = !nativeCodex && value.hasPrefix("/") && !value.contains("\n")
        }
        .onChange(of: session.materials.revision) { _, _ in
            if session.grant != nil || (session.running && nativeCodex) { session.stop() }
            if let id = session.codexOptions.writableFolder, !session.materials.items.contains(where: { $0.id == id }) {
                session.codexOptions.writableFolder = nil
            }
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
        .onChange(of: viewModel.comparisonStore.items) { _, _ in viewModel.rebuildViewModels() }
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
        if parallel { viewModel.cancelAll() }
        viewModel.select(skill)
        session.codexOptions.skill = nil
        if parallel { viewModel.rebuildViewModels() }
        session.error = nil
    }

    private func refreshCompletion() {
        guard nativeCodex, !session.running else { composer.dismiss(); return }
        let text = viewModel.inputText
        let editor = composer.editor
        guard editor?.hasMarkedText() != true else { return }
        let range = editor?.string == text ? editor?.selectedRange() : nil
        composer.update(text,selection:range ?? NSRange(location:text.utf16.count,length:0),folder:workspace)
    }

    private func openCLI(_ command: String) {
        composer.dismiss()
        do { terminal = try CodexTerminalRequest(session:session,command:command) }
        catch { session.error = error.localizedDescription }
    }

    private func chooseWorkspace() {
        guard let window = NSApp.keyWindow else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        let task = session.chat.id
        panel.beginSheetModal(for:window) { result in
            if result == .OK && task == session.chat.id && nativeCodex {
                session.materials.add(Material.files(panel.urls))
            }
        }
    }

    private func command(_ name: String, draft: String) {
        composer.dismiss()
        if draft != "/" + name && name != "review" {
            openCLI(draft)
            return
        }
        switch name {
        case "model","skills","permissions","mcp","status":
            viewModel.inputText = ""
            showCodex = true
        case "new","clear":
            if let choice = session.override { viewModel.newCodexTask?(choice) }
        case "history":
            viewModel.inputText = ""
            onOpenHistory()
        case "mention":
            viewModel.inputText = "@"
        case "copy":
            viewModel.inputText = ""
            if !session.output.isEmpty {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(session.output,forType:.string)
            }
        case "review":
            viewModel.inputText = draft
            if workspace == nil { chooseWorkspace() }
            else { session.prepare(viewModel,context:modelContext) }
        case "cli":
            viewModel.inputText = ""
            openCLI("")
        default:
            openCLI(draft)
        }
    }

    private func accept(_ row: CodexSuggestion) {
        switch row.action {
        case .attach: chooseWorkspace()
        case .file(let path): composer.replace(CodexComposer.reference(path),vm:viewModel)
        case .skill(let skill):
            session.skill = .free
            session.routing = TaskRouting()
            session.codexOptions.skill = skill
            composer.replace("",vm:viewModel)
        case .command(let name):
            let draft = viewModel.inputText
            let suffix = composer.token.map { (draft as NSString).substring(from:NSMaxRange($0.range)) } ?? ""
            command(name,draft:"/" + name + suffix)
        }
    }

    private func complete() -> Bool {
        guard completing else { return false }
        if composer.rows.indices.contains(composer.index) { accept(composer.rows[composer.index]); return true }
        return composer.loading
    }

    private var codexList: some View {
        VStack(alignment:.leading,spacing:6) {
            Divider()
            HStack {
                Text(verbatim:"Codex").font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                Spacer()
                if composer.loading { ProgressView().controlSize(.small) }
                Button("Codex CLI") { openCLI(viewModel.inputText) }.buttonStyle(.link)
            }
            if !composer.loading && composer.rows.isEmpty {
                Text(composer.problem.isEmpty ? String(localized:"No matches") : composer.problem)
                    .foregroundStyle(.secondary).lineLimit(2)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing:2) {
                        ForEach(Array(composer.rows.enumerated()),id:\.offset) { offset, row in
                            Button { accept(row) } label: {
                                HStack {
                                    Image(systemName:row.symbol).frame(width:20).foregroundStyle(.tint)
                                    Text(verbatim:row.title).lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                    Text(verbatim:row.detail).foregroundStyle(.secondary).lineLimit(1)
                                }.padding(8).contentShape(Rectangle())
                                    .background(Color.accentColor.opacity(offset == composer.index ? 0.13 : 0),in:.rect(cornerRadius:7))
                            }.buttonStyle(.plain).id(offset)
                        }
                    }
                }.onChange(of:composer.index) { _, value in proxy.scrollTo(value) }
            }
        }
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
        if nativeCodex {
            if complete() { return }
            let draft = viewModel.inputText
            if draft.hasPrefix("/"), let word = draft.split(whereSeparator:\.isWhitespace).first,
               !word.dropFirst().contains("/") {
                command(String(word.dropFirst()),draft:draft)
                return
            }
            composer.dismiss()
        }
        if showPalette {
            if choices.indices.contains(highlighted) { pick(choices[highlighted]) }
            return
        }
        if parallel { runComparison() } else { session.prepare(viewModel, context: modelContext) }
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
        case "translate": String(localized: "Translate extracted text")
        case "refine": String(localized: "Improve the wording")
        case "reply": String(localized: "Draft a response")
        default: ""
        }
    }

    private var skillMenu: some View {
        Menu {
            Button { pick(.free) } label: { Label(Skill.free.displayName, systemImage: Skill.free.symbol) }
            if nativeCodex {
                Button { showCodex = true } label: { Label("Codex skills…", systemImage:"terminal") }
            } else {
                Button { pick(.automatic) } label: { Label(Skill.automatic.displayName, systemImage: Skill.automatic.symbol) }
            }
            Section("Skills") {
                ForEach(viewModel.library.list.filter(\.enabled)) { skill in
                    Button { pick(skill) } label: { Label(skill.displayName, systemImage: skill.symbol) }
                }
            }
            Divider()
            Button { pick(.parallel) } label: { Label(Skill.parallel.displayName, systemImage: Skill.parallel.symbol) }
            Button("Configure comparison…") { showComparison = true }
            Divider()
            Button("Edit skills…") {
                initialSkill = viewModel.library.list.first { $0.id == session.skill.id }
                showSkills = true
            }
        } label: {
            AccentMenuLabel(title: nativeCodex ? session.codexOptions.skill?.name ?? session.skill.displayName : session.routing.automatic ? Skill.automatic.displayName : session.skill.displayName, limit: 138)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).padding(.horizontal, 10).frame(height: 30)
        .background(Color.accentColor.opacity(0.1), in: .rect(cornerRadius: 8)).disabled(session.running)
    }

    @ViewBuilder private var connection: some View {
        if !parallel {
            ConnectionMenu(
                store: viewModel.providerStore, selected: session.provider(viewModel.providerStore),
                dictionary: session.skill.id == "dictionary", codexSession: session, canSetCodexDefault: true
            ) { choice in
                if choice.kind != session.override?.kind { session.codexOptions = CodexOptions() }
                if choice.kind == .codex { session.routing = TaskRouting() }
                session.override = choice
            }
            .disabled(session.running)
        }
    }

    private func saveSkill() {
        initialSkill = Skill(
            name: "", instruction: (session.lastSkill ?? session.skill).instruction, providerID: nativeCodex ? nil : session.override?.id)
        showSkills = true
    }

    private var topToolbar: some View {
        @Bindable var session = session
        return HStack(spacing: 8) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 32, height: 32)
            Text(hasResult ? session.lastSkill?.displayName ?? "Richer" : "Richer")
                .font(.system(size: 16, weight: .semibold)).lineLimit(1)
            if hasResult {
                Text(session.lastProvider?.label ?? "").foregroundStyle(.secondary).lineLimit(1)
            } else {
                Text("New task").foregroundStyle(.secondary)
            }
            Spacer()
            if nativeCodex {
                iconButton(systemName: session.codexOptions.writableFolder == nil ? "terminal" : "pencil.circle.fill",
                           help: "Codex settings", active:true, enabled: !session.running) { showCodex = true }
                    .popover(isPresented:$showCodex) { CodexSettings(session:session) }
            } else if !session.routing.servers.isEmpty {
                iconButton(systemName: "wrench.and.screwdriver.fill", help: "MCP Tools", active: true, enabled: !session.running) { showMCP = true }
            }
            if hasResult && !session.running && !session.chat.turns.isEmpty {
                iconButton(systemName: markdown ? "chevron.left.forwardslash.chevron.right" : "text.alignleft",
                           help: markdown ? "Show source" : "Automatic", active: !markdown) { markdown.toggle() }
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
            if parallel {
                iconButton(systemName: "arrow.clockwise", help: "Re-run expanded comparisons") { runExpandedOrAll() }
            }
            HStack(spacing: 4) {
                iconButton(systemName: "square.and.pencil", help: "New task") {
                    if let newTask = viewModel.newTask { newTask() } else { viewModel.resetForFreshInput() }
                }
                iconButton(systemName: "chevron.left", help: "Previous task", enabled: viewModel.previousTask != nil) {
                    viewModel.previousTask?()
                }
                iconButton(systemName: "chevron.right", help: "Next task", enabled: viewModel.nextTask != nil) {
                    viewModel.nextTask?()
                }
            }.disabled(pendingDrops > 0 || viewModel.isRecording)
            iconButton(systemName: viewModel.pinned ? "pin.fill" : "pin", help: "Keep window on top", active: viewModel.pinned) {
                viewModel.pinned.toggle()
                onPinChanged(viewModel.pinned)
            }
            Menu {
                Button(action: onOpenHistory) { Label("History", systemImage: "clock.arrow.circlepath") }
                if nativeCodex {
                    Button("Codex CLI") { openCLI("") }.disabled(session.running)
                    Button("Codex settings") { showCodex = true }.disabled(session.running)
                } else {
                    Button("MCP Tools") { showMCP = true }.disabled(session.running || parallel || session.skill.id == "dictionary")
                }
                Button("Captions", action: viewModel.onCaptions)
                Button("Save as skill…", action: saveSkill)
                if !viewModel.inputText.isEmpty {
                    Divider()
                    Button("Read aloud") { SpeechSynthesizer.shared.toggle(viewModel.inputText) }
                    Button("Copy input") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(viewModel.inputText, forType: .string)
                    }
                }
                Divider()
                Button("Settings…") { openSettings() }
                Button("Close", action: onClose)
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
                    fontSize: CGFloat(size),
                    onSubmit: submit,
                    onPaste: { board in
                        let items = Material.pasteboard(board)
                        session.materials.add(items)
                        return !items.isEmpty
                    },
                    onEscape: {
                        if completing { composer.dismiss() }
                        else if showPalette {
                            showPalette = false
                        } else if session.running {
                            session.stop()
                        } else {
                            viewModel.hide()
                        }
                    },
                    onDown: nativeCodex && !completing ? nil : {
                        if nativeCodex {
                            composer.index = (composer.index + 1) % max(1,composer.rows.count)
                            return
                        }
                        highlighted = showPalette ? (highlighted + 1) % max(1, min(choices.count, 9)) : 0
                        showPalette = true
                    },
                    onCompletion: complete,
                    onCaret: nativeCodex ? { editor in
                        composer.editor = editor
                        refreshCompletion()
                    } : nil,
                    wantsNavigation: completing,
                    onUp: {
                        if completing {
                            composer.index = max(0,composer.index - 1)
                            return true
                        }
                        guard showPalette else { return false }
                        highlighted = max(0, highlighted - 1)
                        return true
                    }
                )
                .frame(height: editorHeight)
                PlaceholderOverlay(
                    text: nativeCodex ? String(localized:"Ask Codex · / commands · @ files · $ skills") : !session.chat.turns.isEmpty
                        ? String(localized: "Ask a follow-up") : String(localized: "Ask Richer or type / for skills"),
                    isVisible: viewModel.inputText.isEmpty, fontSize: CGFloat(size))
            }.layoutPriority(1)
            HStack(spacing: 12) {
                attachButton
                iconButton(systemName: "camera.viewfinder", help: "Attach screenshot", action: viewModel.onScreenshot)
                    .disabled(session.running)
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
        iconButton(systemName: "plus", help: "Attach files or folders") {
            guard let window = NSApp.keyWindow else { return }
            let panel = NSOpenPanel()
            panel.canChooseFiles = true
            panel.canChooseDirectories = true
            panel.allowsMultipleSelection = true
            let task = session.chat.id
            panel.beginSheetModal(for: window) { result in
                if result == .OK && task == session.chat.id { session.materials.add(Material.files(panel.urls)) }
            }
        }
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
        .background(Color.primary.opacity(0.05), in: .rect(cornerRadius: 8))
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

    // MARK: - Comparisons

    private var comparisonList: some View {
        Group {
            if viewModel.comparisonItems.isEmpty {
                emptyComparison
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(viewModel.comparisonItems) { card in
                            if let cardVM = viewModel.comparisons[card.id] {
                                ComparisonRow(
                                    viewModel: cardVM,
                                    onTap: {
                                        if cardVM.isExpanded {
                                            cardVM.collapse()
                                        } else if cardVM.isStreaming || !cardVM.result.isEmpty {
                                            cardVM.isExpanded = true
                                        } else {
                                            runComparisons([cardVM])
                                        }
                                    },
                                    onRerun: { runComparisons([cardVM]) }
                                )
                            }
                        }
                    }
                }
                .frame(maxHeight: 360)
            }
        }
    }

    private var emptyComparison: some View {
        VStack(spacing: 8) {
            Image(systemName: "rectangle.stack")
                .font(.system(size: 22))
                .foregroundStyle(.secondary)
            if viewModel.providerStore.providers.isEmpty {
                Text("Add a provider in the Providers tab first.")
                    .font(.caption)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
            } else {
                Button("Configure comparison…") { showComparison = true }
                    .font(.caption)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity)
        .background(Color.primary.opacity(0.05), in: .rect(cornerRadius: 10))
    }

    // MARK: - Helpers

    private func iconButton(systemName: String, help: LocalizedStringKey, active: Bool = false, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(active ? Color.blue : Color.secondary)
                .frame(width: 26, height: 26)
                .background(active ? Color.blue.opacity(0.13) : .clear, in: .rect(cornerRadius: 7))
                .contentShape(.rect)
        }
        .buttonStyle(.plain).disabled(!enabled).opacity(enabled ? 1 : 0.35)
        .accessibilityLabel(help).help(help)
    }

    private var cards: [ComparisonModel] {
        viewModel.comparisonItems.compactMap { viewModel.comparisons[$0.id] }
    }

    private func runExpandedOrAll() {
        let expanded = cards.filter(\.isExpanded)
        runComparisons(expanded.isEmpty ? cards : expanded)
    }

    private func runComparison() { runComparisons(cards) }

    private func runComparisons(_ cards: [ComparisonModel]) {
        guard pendingDrops == 0 else { return }
        session.error = nil
        var entries: [(ComparisonModel, TaskPlan)] = []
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
        let group = ComparisonBatch(entries: entries)
        if entries.contains(where: { $0.0.session.requiresReview($0.1) }) {
            batch = group
        } else {
            execute(group)
        }
    }

    private func execute(_ group: ComparisonBatch) {
        for (card, plan) in group.entries where viewModel.comparisons[card.card.id] === card {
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

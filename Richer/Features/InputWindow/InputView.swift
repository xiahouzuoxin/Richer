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
    var onPinChanged: (Bool) -> Void
    var onOpenHistory: () -> Void

    @AppStorage(ChatText.sizeKey) private var size = ChatText.defaultSize
    @AppStorage("richer.markdown") private var markdown = true
    @State private var confirmDiscard = false
    @State private var showCodex = false
    @State private var composer = CodexComposer()
    private var workspace: Material? { session.materials.items.first { $0.directory != nil } }
    private var completing: Bool { nativeAgent && composer.token != nil }
    private var engine: AgentEngine? {
        !parallel && session.skill.id != "dictionary" ? session.override?.kind.engine : nil
    }
    private var nativeAgent: Bool { engine != nil }
    @State private var dropping = false
    @State private var batch: RunBatch?
    @State private var pendingDrops = 0
    @State private var highlighted = 0
    @State private var showPalette = false
    private var nextSkill: Skill? {
        get { viewModel.nextSkill }
        nonmutating set { viewModel.nextSkill = newValue }
    }
    @State private var writingOptions = false
    @State private var pausedCaption = false
    private var session: TaskSession { viewModel.session }
    private var parallel: Bool { viewModel.parallel }
    private var choices: [Skill] {
        let query = viewModel.inputText.hasPrefix("/") ? String(viewModel.inputText.dropFirst()) : ""
        return ((nativeAgent ? [Skill.free] : [Skill.free, .automatic]) + viewModel.library.list.filter(\.enabled))
            .filter {
                query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)
                    || $0.displayName.localizedCaseInsensitiveContains(query)
            }
    }

    private var hasFiles: Bool { !session.materials.items.isEmpty }
    private var hasResult: Bool { session.running || !session.output.isEmpty || !session.status.isEmpty }
    private var editorHeight: CGFloat {
        return viewModel.inputText.prefix(43).count > 42 || viewModel.inputText.contains("\n") ? 92 : 46
    }
    private var desiredHeight: CGFloat {
        if completing {
            let count = composer.loading ? 7 : max(1,min(8,composer.rows.count))
            return min(520, 182 + editorHeight + (hasFiles ? 44 : 0) + CGFloat(count * 38))
        }
        if !viewModel.lanes.isEmpty || hasResult || session.retry != nil || showPalette { return 520 }
        var height = 124 + editorHeight
        if hasFiles { height += 44 }
        if session.materials.notice != nil { height += 38 }
        if session.materials.items.contains(where: { $0.error != nil || ($0.ready && !$0.usable) }) { height += 28 }
        if session.error != nil { height += 42 }
        return height
    }

    var body: some View {
        @Bindable var session = session
        VStack(alignment: .leading, spacing: 12) {
            topToolbar
            if !viewModel.lanes.isEmpty && !showPalette {
                parallelResults
                    .environment(\.chatTextSize,size)
                    .environment(\.automaticAnswer,markdown)
                if !viewModel.standard { Divider() }
            } else if (viewModel.standard || !completing) && (hasResult || session.retry != nil) {
                TaskResultView(session: session, store: viewModel.providerStore)
                    .environment(\.chatTextSize,size)
                    .environment(\.automaticAnswer,markdown)
                if !viewModel.standard { Divider() }
            } else if viewModel.standard {
                Spacer(minLength: 0)
            }
            if viewModel.standard {
                completions.frame(maxHeight: 215)
            }
            VStack(alignment:.leading, spacing: 10) {
                if !session.agentInput.unconfirmed.isEmpty || !session.agentInput.pending.isEmpty { agentMessages }
                if !viewModel.followUps.isEmpty { followUpQueue }
                inputBlock
                attachments
                if !viewModel.standard { completions.layoutPriority(-1) }
                if let error = session.error, (!hasResult || parallel) && session.retry == nil {
                    HStack {
                        Text(error).lineLimit(2).help(error).foregroundStyle(.secondary)
                        if error == String(localized: "Allow Accessibility to capture selections, or paste manually.") {
                            PermissionButton(kind: .accessibility)
                        }
                        Spacer()
                        Button("OK") { session.error = nil }
                    }
                }
                actionRow
            }
            .padding(viewModel.standard ? 14 : 0)
            .background {
                if viewModel.standard {
                    RoundedRectangle(cornerRadius:20, style:.continuous)
                        .fill(Color(nsColor:.textBackgroundColor).opacity(0.65))
                        .strokeBorder(.separator, lineWidth:0.5)
                }
            }
            .frame(maxWidth:viewModel.standard ? 960 : .infinity)
            .frame(maxWidth:.infinity)
            .layoutPriority(1)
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
        .onDisappear { composer.dismiss() }
        .confirmationDialog("Discard this temporary chat?", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("Discard temporary chat", role: .destructive) {
                guard session.temporary, !viewModel.executing, !session.savingTemporary else { return }
                viewModel.resetForFreshInput()
                session.temporary = true
            }
        }
        .onChange(of:engine, initial:true) { _, current in
            composer.dismiss()
            showPalette = current == nil && viewModel.inputText.hasPrefix("/")
            refreshCompletion()
        }
        .onChange(of:workspace?.id) { _, _ in refreshCompletion() }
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
                if session.running { viewModel.consumeDraft(plan) }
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
            highlighted = 0
            if nativeAgent { refreshCompletion() }
            showPalette = !nativeAgent && value.hasPrefix("/") && !value.contains("\n")
        }
        .onChange(of: session.materials.revision) { _, _ in
            guard session.activeRevision != session.materials.revision else { return }
            if !session.running, let id = session.codexOptions.writableFolder, !session.materials.items.contains(where: { $0.id == id }) {
                session.codexOptions.writableFolder = nil
            }
            session.pending = nil
            session.retry = nil
            session.error = nil
            if parallel && !viewModel.parallelBusy { viewModel.clearLanes() }
        }
        .onChange(of: viewModel.library.list) { _, items in
            if let updated = items.first(where: { $0.id == session.skill.id && $0.enabled }) {
                session.skill = updated
            } else {
                session.skill = .free
            }
            viewModel.extraSkills = viewModel.extraSkills.compactMap { chosen in
                chosen.id == "free" ? chosen : items.first { $0.enabled && $0.id == chosen.id }
            }
            viewModel.clearLanes()
        }
        .onChange(of: viewModel.providerStore.providers) { old, new in
            if !viewModel.parallelBusy {
                viewModel.extraModels.removeAll { model in
                    model.kind.engine == nil && !new.contains { $0.id == model.id }
                }
                if !parallel && !viewModel.lanes.isEmpty { viewModel.clearLanes() }
            }
            guard !viewModel.multipleModels, let choice = session.override, let before = old.first(where: { $0.id == choice.id }),
                let after = new.first(where: { $0.id == choice.id }),
                before.defaultModel != after.defaultModel && choice.defaultModel == before.defaultModel else { return }
            session.override = after
        }
        .onChange(of: session.running) { wasRunning, running in
            guard wasRunning && !running && !parallel else { return }
            defer { nextSkill = nil }
            if session.error == nil && !session.output.isEmpty && session.status != "Stopped"
            {
                if let nextSkill {
                    applySkill(nextSkill)
                } else if session.skill.id != "dictionary" {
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
        guard !viewModel.parallelBusy else { return }
        if viewModel.inputText.hasPrefix("/") { viewModel.inputText = "" }
        showPalette = false
        if session.running {
            nextSkill = skill
            return
        }
        applySkill(skill)
    }

    private func applySkill(_ skill: Skill) {
        session.retry = nil
        viewModel.toggleSkill(skill)
        session.codexOptions.skill = nil
        session.error = nil
    }

    private var placeholder:String {
        if session.running || viewModel.parallelBusy { return String(localized: "Ask a follow-up") }
        if session.usesLatestAnswer && !session.running { return String(localized: "Use the latest answer") }
        if engine == .codex { return String(localized:"Ask Codex · / commands · @ files · $ skills") }
        if let engine { return engine.title + String(localized:" · / commands · @ files") }
        return session.chat.turns.isEmpty ? String(localized:"Ask or type / for skills") : String(localized:"Ask a follow-up")
    }

    private func refreshCompletion() {
        guard nativeAgent, !session.running else { composer.dismiss(); return }
        let text = viewModel.inputText
        let editor = composer.editor
        guard editor?.hasMarkedText() != true else { return }
        let range = editor?.string == text ? editor?.selectedRange() : nil
        composer.update(text,selection:range ?? NSRange(location:text.utf16.count,length:0),folder:workspace,engine:engine ?? .codex,skills:viewModel.library.list)
    }

    private func openCLI(_ command: String) {
        guard let engine else { return }
        composer.dismiss()
        do { try AgentTerminal.open(engine,session:session,command:command) }
        catch { session.error = error.localizedDescription }
    }

    private func chooseWorkspace() {
        guard let window = NSApp.keyWindow else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        let task = session.chat.id
        panel.beginSheetModal(for:window) { result in
            if result == .OK && task == session.chat.id && nativeAgent {
                session.materials.add(Material.files(panel.urls))
            }
        }
    }

    private func command(_ name: String, draft: String) {
        composer.dismiss()
        if engine != .codex && draft != "/" + name && !["cli","help","resume","model","skills","permissions","status"].contains(name) {
            session.prepare(viewModel,context:modelContext,clearDraft:true)
            return
        }
        if draft != "/" + name && name != "review" {
            openCLI(draft)
            return
        }
        switch name {
        case "mcp":
            viewModel.inputText = ""
            SettingsNavigator.shared.show(.init(pane:.mcp),using:openSettings)
        case "model","skills","permissions","status":
            guard engine == .codex else { openCLI(draft); return }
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
            else { session.prepare(viewModel,context:modelContext,clearDraft:true) }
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
        case .richer(let skill):
            composer.replace("",vm:viewModel)
            viewModel.select(skill)
            session.codexOptions.skill = nil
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
                Text(verbatim:engine?.title ?? "").font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                Spacer()
                if composer.loading { ProgressView().controlSize(.small) }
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


    private var canSubmit: Bool {
        if pendingDrops > 0 || session.savingTemporary { return false }
        if viewModel.isRecording || completing || showPalette { return true }
        if viewModel.inputText.contains(where: { !$0.isWhitespace }) { return true }
        guard !session.running, !viewModel.parallelBusy else { return false }
        return session.usesLatestAnswer || (hasFiles && (session.skill.id != "free" || session.routing.automatic)) ||
            (parallel && !session.chat.turns.isEmpty)
    }

    private func submit() {
        guard canSubmit else { return }
        if viewModel.isRecording {
            viewModel.toggleDictation()
            return
        }
        if session.running || viewModel.parallelBusy {
            if showPalette, choices.indices.contains(highlighted) { pick(choices[highlighted]); return }
            viewModel.enqueue(modelContext)
            return
        }
        if nativeAgent {
            if complete() { return }
            let draft = viewModel.inputText
            if draft.hasPrefix("/"), draft != "/", let word = draft.split(whereSeparator:\.isWhitespace).first,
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
        if parallel { runParallel() } else { session.prepare(viewModel, context: modelContext, clearDraft: true) }
    }

    private var skillList: some View {
        let rows = choices.prefix(9)
        return VStack(alignment: .leading, spacing: 6) {
            Divider().padding(.horizontal, -21)
            Text("Skills").font(.subheadline.weight(.medium))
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
                                index == highlighted ? Color.accentColor.opacity(0.11) : .clear,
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

    @State private var choosingSkill = false
    private func skillChoice(_ skill: Skill) -> some View {
        let checked = viewModel.selectedSkills.contains { $0.id == skill.id }
        return Button {
            if !viewModel.multipleSkills { choosingSkill = false }
            pick(skill)
        } label: {
            HStack {
                Label(skill.displayName, systemImage: skill.symbol)
                Spacer()
                if checked { Image(systemName: "checkmark").foregroundStyle(.tint) }
            }.padding(7).contentShape(Rectangle())
                .background(Color.accentColor.opacity(checked ? 0.1 : 0), in: .rect(cornerRadius: 7))
        }.buttonStyle(.plain).accessibilityAddTraits(checked ? .isSelected : [])
    }

    private var skillTitle: String {
        if let nextSkill { return "→ " + nextSkill.displayName }
        if !viewModel.extraSkills.isEmpty { return String(localized: "\(viewModel.extraSkills.count + 1) Skills") }
        if session.routing.automatic { return Skill.automatic.displayName }
        return session.codexOptions.skill?.name ?? session.skill.displayName
    }

    private var skillMenu: some View {
        Button { choosingSkill = true } label: {
            AccentMenuLabel(title: skillTitle, limit: 138)
                .padding(.horizontal, 10).frame(height: 30)
                .background(Color.accentColor.opacity(0.1), in: .rect(cornerRadius: 8))
        }.buttonStyle(.plain)
        .disabled(viewModel.parallelBusy || (session.running && parallel))
        .windowPopover(isPresented: $choosingSkill, arrowEdge: .bottom) { skillPicker }
    }

    var skillPicker: some View {
        let skills = viewModel.library.list.filter { $0.enabled && (!viewModel.multipleSkills || $0.id != "dictionary") }
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Toggle("Select multiple skills", isOn: Binding(
                    get: { viewModel.multipleSkills },
                    set: { enabled in
                        viewModel.multipleSkills = enabled
                        if !enabled { viewModel.extraSkills.removeAll(); viewModel.clearLanes() }
                    }
                )).toggleStyle(.checkbox).disabled(session.running)
                Spacer()
                if viewModel.multipleSkills { Button("Done") { choosingSkill = false } }
            }
            Divider()
            skillChoice(.free)
            if engine == .codex && !session.running && !viewModel.multipleSkills {
                Button { choosingSkill = false; showCodex = true } label: {
                    Label("Codex skills…", systemImage:"terminal")
                }.buttonStyle(.link)
            }
            if !viewModel.multipleSkills { skillChoice(.automatic) }
            if !skills.isEmpty {
                ScrollView {
                    LazyVStack(spacing: 3) { ForEach(skills) { skillChoice($0) } }
                }.frame(height: min(238, CGFloat(skills.count) * 35))
            }
            Divider()
            Button("Edit skills…") {
                choosingSkill = false
                let initial = viewModel.library.list.first { $0.id == session.skill.id }
                SettingsNavigator.shared.show(.init(pane:.skills,skill:initial),using:openSettings)
            }.buttonStyle(.link)
        }.padding(14).frame(width: 282)
    }

    private var connection: some View {
        ConnectionMenu(
            store: viewModel.providerStore, selected: session.provider(viewModel.providerStore),
            dictionary: session.skill.id == "dictionary", codexSession: session, canSetCodexDefault: true,
            selection: viewModel, select: viewModel.chooseModel
        )
        .disabled(session.running || viewModel.parallelBusy)
        .windowPopover(isPresented:$showCodex) { CodexSettings(session: session) }
    }

    private func saveSkill() {
        let initial = Skill(
            name: "", instruction: (session.lastSkill ?? session.skill).instruction, providerID: nativeAgent ? nil : session.override?.id)
        SettingsNavigator.shared.show(.init(pane:.skills,skill:initial),using:openSettings)
    }

    private var topToolbar: some View {
        @Bindable var session = session
        return HStack(spacing: 8) {
            if viewModel.standard {
                iconButton(systemName: "sidebar.left", help: "Toggle sidebar", action: viewModel.toggleSidebar)
            } else {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 32, height: 32)
            }
            Text(hasResult && !parallel ? session.lastSkill?.displayName ?? "Richer" : "Richer")
                .font(.system(size: 16, weight: .semibold)).lineLimit(1)
            if HistoryWriter.offline {
                Label("History unavailable. Temporary chat", systemImage:"exclamationmark.triangle")
                    .font(.caption).help("Quit and reopen Richer to retry opening history.")
            } else if session.temporary {
                if session.chat.turns.isEmpty {
                    Label("Temporary chat", systemImage: "eye.slash").font(.caption).foregroundStyle(.secondary)
                } else {
                    Button {
                        Task { @MainActor in
                            await session.saveTemporary(in: modelContext)
                            if !session.temporary {
                                for lane in viewModel.lanes { lane.session.temporary = false }
                            }
                        }
                    } label: {
                        Label("Save chat", systemImage: "tray.and.arrow.down")
                            .font(.callout).lineLimit(1)
                    }
                    .buttonStyle(.bordered).controlSize(.small).buttonBorderShape(.capsule)
                    .disabled(viewModel.executing || session.savingTemporary)
                    .help("Save this temporary chat to history")
                }
            } else if !viewModel.lanes.isEmpty {
                Text(verbatim: skillTitle + " · ×\(viewModel.runCount)").foregroundStyle(.secondary).lineLimit(1)
            } else if hasResult {
                Text(session.lastProvider?.label ?? "").foregroundStyle(.secondary).lineLimit(1)
            } else {
                Text("New task").foregroundStyle(.secondary)
            }
            Spacer()
            if hasResult && !session.running && !session.chat.turns.isEmpty {
                iconButton(systemName: markdown ? "chevron.left.forwardslash.chevron.right" : "text.alignleft",
                           help: markdown ? "Show source" : "Automatic", active: !markdown) { markdown.toggle() }
            }
            if viewModel.selectedSkills.contains(where: \.writing) {
                iconButton(systemName: "slider.horizontal.3", help: "Writing options") { writingOptions = true }
                    .windowPopover(isPresented: $writingOptions) {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(viewModel.selectedSkills.filter(\.writing)) { skill in
                                HStack {
                                    Text(skill.displayName).font(.headline)
                                    Spacer()
                                    Button("Edit prompt…") {
                                        writingOptions = false
                                        SettingsNavigator.shared.show(.init(pane:.skills,skill:skill),using:openSettings)
                                    }.buttonStyle(.link)
                                }
                                switch skill.id {
                                case "translate": languageRow
                                case "refine": RefineOptionsView(options: $session.options, compact: true)
                                default: ReplyContextView(context: $session.notes) { writingOptions = false; submit() }
                                }
                            }
                        }.padding().frame(width: 390)
                    }.disabled(session.running)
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
            iconButton(systemName: viewModel.standard ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                       help: viewModel.standard ? "Switch to floating window" : "Open standard window",
                       enabled: pendingDrops == 0, action: viewModel.switchWindow)
            if !viewModel.standard {
                iconButton(systemName: viewModel.pinned ? "pin.fill" : "pin",
                           help: viewModel.pinned ? "Unpin" : "Keep window on top", active: viewModel.pinned) {
                    viewModel.pinned.toggle()
                    onPinChanged(viewModel.pinned)
                }
            }
            ActionButton { close in
                if session.temporary && !session.chat.turns.isEmpty {
                    Button(role: .destructive) { close(); confirmDiscard = true } label: {
                        Label("Discard temporary chat", systemImage: "trash")
                    }.disabled(viewModel.executing || session.savingTemporary || viewModel.isRecording || pendingDrops > 0)
                    Divider()
                }
                if !session.running && !viewModel.parallelBusy && session.chat.turns.isEmpty &&
                    session.pending == nil && session.retry == nil && session.lastInput.isEmpty && viewModel.lanes.isEmpty {
                    Button { close(); session.temporary.toggle() } label: {
                        HStack {
                            Label("Temporary chat", systemImage:"eye.slash")
                            Spacer()
                            if session.temporary { Image(systemName:"checkmark") }
                        }
                    }.accessibilityAddTraits(session.temporary ? .isSelected : [])
                } else {
                    Button { close(); viewModel.newTemporary() } label: { Label("New temporary chat", systemImage: "eye.slash") }
                }
                Button { close(); viewModel.onCaptions() } label: { Label("Captions", systemImage:"captions.bubble") }
                Button { close(); saveSkill() } label: { Label("Save as skill…",systemImage:"sparkles") }
                if !viewModel.inputText.isEmpty {
                    Divider()
                    Button { close(); SpeechSynthesizer.shared.toggle(viewModel.inputText) } label: {
                        Label("Read aloud",systemImage:"speaker.wave.2")
                    }
                    Button {
                        close()
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(viewModel.inputText, forType: .string)
                    } label: { Label("Copy input",systemImage:"doc.on.doc") }
                }
                Divider()
                Button { close(); SettingsNavigator.shared.show(nil,using:openSettings) } label: {
                    Label("Settings…",systemImage:"gearshape")
                }
            }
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

            WindowMenu {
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

    @ViewBuilder private var attachments: some View {
            if hasFiles || session.materials.notice != nil {
                MaterialsBar(materials: session.materials, codex:engine == .codex ? session.codexOptions : nil, agent:engine)
            }
    }

    @ViewBuilder private var completions: some View {
            if completing { codexList }
            else if showPalette { skillList }
    }

    private var inputBlock: some View {
        let expandable = !viewModel.standard && viewModel.lanes.isEmpty && !hasResult && !showPalette && !completing && session.retry == nil
        return ZStack(alignment: .topLeading) {
            RicherTextEditor(
                text: $viewModel.inputText,
                fontSize: CGFloat(size),
                placeholder: placeholder,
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
                    } else if !viewModel.standard && !session.running && !viewModel.parallelBusy {
                        viewModel.hide()
                    }
                },
                onDown: nativeAgent && !completing ? nil : {
                    if nativeAgent {
                        composer.index = (composer.index + 1) % max(1,composer.rows.count)
                        return
                    }
                    highlighted = showPalette ? (highlighted + 1) % max(1, min(choices.count, 9)) : 0
                    showPalette = true
                },
                onCompletion: complete,
                onCaret: nativeAgent ? { editor in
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
            .frame(minHeight: editorHeight, maxHeight: expandable ? .infinity : editorHeight)
        }.layoutPriority(1)
    }

    @ViewBuilder private var agentMessages: some View {
        let inbox = session.agentInput
        if let item = inbox.unconfirmed.first {
            HStack {
                Label("Delivery unconfirmed",systemImage:"exclamationmark.circle")
                Text(verbatim:String(item.text.prefix(60))).lineLimit(1)
                Spacer(minLength:0)
                Button("Move to input") {
                    viewModel.inputText = item.text
                    inbox.dismiss(item.id)
                }.disabled(viewModel.hasDraft)
                Button("Remove") { inbox.dismiss(item.id) }
            }.font(.callout)
        } else if let item = inbox.pending.first {
            HStack {
                Label("Sent to agent",systemImage:"arrow.up.circle")
                Text(verbatim:String(item.text.prefix(60))).lineLimit(1)
            }.font(.callout).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var followUpQueue: some View {
        if let first = viewModel.followUps.first {
            HStack(spacing: 6) {
                Image(systemName:session.running || viewModel.parallelBusy ? "text.line.first.and.arrowtriangle.forward" : "pause.circle")
                Text(viewModel.queuePaused || (!session.running && !viewModel.parallelBusy) ? "Queue paused" : "Queued")
                Text(verbatim:String(viewModel.followUps.count)).monospacedDigit()
                Text(verbatim:String(first.text.prefix(90))).lineLimit(1).foregroundStyle(.secondary)
                Spacer(minLength:0)
                WindowMenu {
                    ForEach(viewModel.followUps) { item in
                        Section(String(item.text.prefix(60))) {
                            Button("Move to input") { viewModel.removeFollowUp(item.id,edit:true) }
                                .disabled(viewModel.hasDraft)
                            Button("Remove") { viewModel.removeFollowUp(item.id) }
                        }
                    }
                } label: { Image(systemName:"ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Queued")
            }.font(.callout)
        }
    }

    private var actionRow: some View {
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
            if session.running || viewModel.parallelBusy {
                iconButton(systemName:"stop.circle", help:"Stop") {
                    if viewModel.parallelBusy { viewModel.cancelAll() } else { session.stop() }
                }
                iconButton(systemName:"arrow.up.circle.fill", help:session.agentInput.active == nil ? "Queue follow-up" : "Send to agent",
                           enabled:canSubmit, action:submit)
            } else {
                Button(action: submit) {
                    HStack {
                        Text(viewModel.isRecording ? "Finish" : "Run")
                        if parallel && !viewModel.isRecording { Text(verbatim: "×\(viewModel.runCount)").monospacedDigit() }
                        Image(systemName: "return")
                    }.font(.body.weight(.medium)).padding(.horizontal, 14).frame(height: 31)
                        .foregroundStyle(.white).background(Color.accentColor, in: Capsule())
                }.buttonStyle(.plain).disabled(!canSubmit).opacity(canSubmit ? 1 : 0.48)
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

    private var parallelResults: some View {
        ScrollView {
            LazyVStack(spacing: 10) {
                if let question = viewModel.lanes.first(where: { $0.request != nil })?.request?.input, !question.isEmpty {
                    Text(verbatim: question).font(.system(size: CGFloat(size))).textSelection(.enabled)
                        .padding(10).background(Color.accentColor.opacity(0.1), in: .rect(cornerRadius: 10))
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                ForEach(viewModel.lanes) { lane in
                    LaneRow(lane: lane, stop: { viewModel.stop(lane, context: modelContext) },
                            rerun: {
                                if let plan = lane.request { review(RunBatch(entries: [(lane, plan)])) }
                            }, follow: {
                                viewModel.continueWith(lane)
                            }, busy: viewModel.parallelBusy)
                }
            }
        }.frame(maxHeight: .infinity)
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

    private func runParallel() {
        session.error = nil
        if session.expandDocumentIfNeeded(viewModel, proceed: { runParallel() }) { return }
        if let group = viewModel.prepareLanes() { review(group) }
    }

    private func review(_ group: RunBatch) {
        if group.entries.contains(where: { $0.0.session.requiresReview($0.1) }) {
            batch = group
        } else { execute(group) }
    }

    private func execute(_ group: RunBatch) {
        viewModel.execute(group, context: modelContext)
    }
}

enum LanguageOptions {
    static let codes: [String] = [
        "en", "zh", "ja", "ko", "es", "fr", "de", "pt", "ru", "it",
    ]
}

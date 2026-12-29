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
    @AppStorage("richer.compact") private var compact = false
    @State private var confirmDiscard = false
    @State private var showCodex = false
    @State private var composer = CodexComposer()
    private var workspace: Material? { session.materials.items.first { $0.directory != nil } }
    private var completing: Bool { composer.token != nil }
    private var engine: AgentEngine? {
        session.skill.id != "dictionary" ? session.override?.kind.engine : nil
    }
    private var nativeAgent: Bool { engine != nil }
    @State private var dropping = false
    @State private var pendingDrops = 0
    private var nextSkill: Skill? {
        get { viewModel.nextSkill }
        nonmutating set { viewModel.nextSkill = newValue }
    }
    @State private var writingOptions = false
    @State private var pausedCaption = false
    private var session: TaskSession { viewModel.session }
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
        if hasResult || session.retry != nil { return 520 }
        var height = (compact ? 110 : 124) + editorHeight
        if hasFiles { height += 44 }
        if session.materials.notice != nil { height += 38 }
        if session.materials.items.contains(where: { $0.error != nil || ($0.ready && !$0.usable) }) { height += 28 }
        if session.error != nil { height += 42 }
        return height
    }

    var body: some View {
        @Bindable var session = session
        VStack(alignment: .leading, spacing: compact ? 4 : 7) {
            topToolbar
            if (viewModel.standard || !completing) && (hasResult || session.retry != nil) {
                TaskResultView(session: session, store: viewModel.providerStore)
                    .environment(\.chatTextSize,size)
                    .environment(\.compactTranscript,compact)
                    .environment(\.automaticAnswer,markdown)
                if !viewModel.standard { Divider() }
            } else if viewModel.standard {
                Spacer(minLength: 0)
            }
            if viewModel.standard {
                completions.frame(maxHeight: 215)
            }
            VStack(alignment:.leading, spacing: compact ? 6 : 10) {
                if !session.agentInput.unconfirmed.isEmpty || !session.agentInput.pending.isEmpty { agentMessages }
                if !viewModel.followUps.isEmpty { followUpQueue }
                inputBlock
                attachments
                if !viewModel.standard { completions.layoutPriority(-1) }
                if let error = session.error, !hasResult && session.retry == nil {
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
            .padding(viewModel.standard ? (compact ? 10 : 14) : 0)
            .background {
                if viewModel.standard {
                    RoundedRectangle(cornerRadius:20, style:.continuous)
                        .fill(Color(nsColor:.textBackgroundColor).opacity(0.65))
                        .strokeBorder(Color.primary.opacity(0.15), lineWidth:0.5)
                }
            }
            .frame(maxWidth:viewModel.standard ? 960 : .infinity)
            .frame(maxWidth:.infinity)
            .layoutPriority(1)
        }
        .padding(.horizontal,compact ? 15 : 21).padding(.top,compact ? 6 : 8).padding(.bottom,compact ? 10 : 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .richerTheme()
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
        .onChange(of:engine, initial:true) { _, _ in
            composer.dismiss()
            refreshCompletion()
        }
        .onChange(of:workspace?.id) { _, _ in refreshCompletion() }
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
        .onChange(of: viewModel.standard ? nil : desiredHeight, initial: true) { _, height in
            guard let height else { return }
            DispatchQueue.main.async { viewModel.resize(height) }
        }
        .onChange(of: viewModel.inputText) { _, _ in refreshCompletion() }
        .onChange(of: session.materials.revision) { _, _ in
            guard session.activeRevision != session.materials.revision else { return }
            if !session.running, let id = session.codexOptions.writableFolder, !session.materials.items.contains(where: { $0.id == id }) {
                session.codexOptions.writableFolder = nil
            }
            session.pending = nil
            session.retry = nil
            session.error = nil
        }
        .onChange(of: viewModel.library.list) { _, items in
            if completing { composer.dismiss(); refreshCompletion() }
            let active = viewModel.selectedSkills.compactMap { chosen in
                items.first { $0.enabled && $0.id == chosen.id }
            }
            session.skill = active.first ?? .free
            session.routing.extraSkills = Array(active.dropFirst())
        }
        .onChange(of: viewModel.providerStore.providers) { old, new in
            guard let choice = session.override, let before = old.first(where: { $0.id == choice.id }),
                let after = new.first(where: { $0.id == choice.id }),
                before.defaultModel != after.defaultModel && choice.defaultModel == before.defaultModel else { return }
            session.override = after
        }
        .onChange(of: session.running) { wasRunning, running in
            guard wasRunning && !running else { return }
            defer { nextSkill = nil }
            if session.error == nil && !session.output.isEmpty && session.status != "Stopped"
            {
                if let nextSkill {
                    applySkill(nextSkill)
                } else if session.skill.id != "dictionary" {
                    if !session.skill.writing && session.skill.id != "free" && session.routing == TaskRouting() {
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
        composer.dismiss()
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
        if session.running { return String(localized: "Ask a follow-up") }
        if session.usesLatestAnswer && !session.running { return String(localized: "Use the latest answer") }
        if engine == .codex { return String(localized:"Ask Codex · / commands · @ files · $ plugins") }
        if let engine { return engine.title + String(localized:" · / commands · @ files · $ plugins") }
        return session.chat.turns.isEmpty ? String(localized:"Ask or type / or $ for plugins") : String(localized:"Ask a follow-up")
    }

    private func refreshCompletion(browse: Bool = false) {
        guard !session.running || !nativeAgent else { composer.dismiss(); return }
        let text = viewModel.inputText
        guard browse || !text.isEmpty else { composer.dismiss(); return }
        let editor = composer.editor
        guard editor?.hasMarkedText() != true else { return }
        let range = editor?.string == text ? editor?.selectedRange() : nil
        // Most typing needs no catalog or JSON decoding.
        if !browse && !nativeAgent && !text.hasPrefix("/") && !text.utf8.contains(36) { composer.dismiss(); return }
        composer.update(text,selection:range ?? NSRange(location:text.utf16.count,length:0),
                        folder:workspace,engine:engine ?? .richer,
                        skills:(nativeAgent ? [] : [.free]) + viewModel.pickerSkills,
                        servers:session.running ? [] : viewModel.pickerTools,browse:browse)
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
            SettingsNavigator.shared.show(.init(pane:.plugins),using:openSettings)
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
            guard skill == .free || viewModel.library.list.contains(skill) else {
                composer.dismiss()
                return
            }
            composer.replace("",vm:viewModel)
            pick(skill)
        case .plugin(let id):
            guard !session.running, viewModel.mcpServers.contains(where:{ $0.id == id }) else {
                composer.dismiss()
                return
            }
            composer.replace("",vm:viewModel)
            viewModel.selectPlugin(id)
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

    private var pluginList: some View {
        VStack(alignment:.leading,spacing:6) {
            Divider()
            HStack {
                Text(verbatim:composer.token?.marker == "@" ? engine?.title ?? "" : String(localized:"Plugins")).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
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
        if viewModel.isRecording || completing { return true }
        if viewModel.inputText.contains(where: { !$0.isWhitespace }) { return true }
        guard !session.running else { return false }
        return session.usesLatestAnswer || hasFiles
    }

    private func submit() {
        guard canSubmit else { return }
        if viewModel.isRecording {
            viewModel.toggleDictation()
            return
        }
        if complete() { return }
        if session.running {
            viewModel.enqueue(modelContext)
            return
        }
        if nativeAgent {
            let draft = viewModel.inputText
            if draft.hasPrefix("/"), draft != "/", let word = draft.split(whereSeparator:\.isWhitespace).first,
               !word.dropFirst().contains("/") {
                command(String(word.dropFirst()),draft:draft)
                return
            }
            composer.dismiss()
        }
        session.prepare(viewModel, context: modelContext, clearDraft: true)
    }

    @State private var choosingSkill = false
    private func skillChoice(_ skill: Skill) -> some View {
        let checked = (skill.id != "free" || session.routing.pluginIDs.isEmpty) && viewModel.selectedSkills.contains { $0.id == skill.id }
        return Button {
            if !viewModel.multiplePlugins { choosingSkill = false }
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
        let ids = session.routing.pluginIDs
        let count = ids.count + (session.skill.id == "free" ? 0 : viewModel.selectedSkills.count)
        if count > 1 { return String(localized: "\(count) Plugins") }
        if let id = ids.first {
            return viewModel.mcpServers.first { $0.id == id }?.displayName ?? String(localized:"Plugin unavailable")
        }
        return session.codexOptions.skill?.name ?? session.skill.displayName
    }

    private var skillMenu: some View {
        Button { choosingSkill = true } label: {
            PickerCaption(title: skillTitle, limit: 138)
                .padding(.horizontal, 7).frame(height: 30)
                .background(Color.primary.opacity(0.045), in: .rect(cornerRadius: 8))
        }.buttonStyle(.plain)
        .windowPopover(isPresented: $choosingSkill, arrowEdge: .bottom) { skillPicker }
    }

    var skillPicker: some View {
        let skills = viewModel.pickerSkills
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Toggle("Select multiple plugins", isOn: Binding(
                    get: { viewModel.multiplePlugins },
                    set: viewModel.setMultiSelection
                )).toggleStyle(.checkbox).disabled(session.running)
                Spacer()
                if viewModel.multiplePlugins { Button("Done") { choosingSkill = false } }
            }
            Divider()
            skillChoice(.free)
            if engine == .codex && !session.running && !viewModel.multiplePlugins {
                Button { choosingSkill = false; showCodex = true } label: {
                    Label("Codex plugins…", systemImage:"terminal")
                }.buttonStyle(.link)
            }
            let tools = session.running ? [] : viewModel.pickerTools
            if !skills.isEmpty || !tools.isEmpty {
                ScrollView {
                    LazyVStack(spacing:3) {
                        ForEach(skills) { skillChoice($0) }
                        if !tools.isEmpty { Divider() }
                        ForEach(tools) { tool in
                            let checked = session.routing.pluginIDs.contains(tool.id)
                            Button {
                                if !viewModel.multiplePlugins { choosingSkill = false }
                                composer.dismiss()
                                viewModel.selectPlugin(tool.id)
                            } label: {
                                HStack {
                                    Label { Text(verbatim:tool.displayName).lineLimit(1) }
                                        icon: { Image(systemName:tool.plugin?.icon ?? "puzzlepiece.extension") }
                                    Spacer()
                                    if checked { Image(systemName:"checkmark").foregroundStyle(.tint) }
                                }.padding(7).contentShape(Rectangle())
                                    .background(Color.accentColor.opacity(checked ? 0.1 : 0), in: .rect(cornerRadius: 7))
                            }.buttonStyle(.plain).accessibilityAddTraits(checked ? .isSelected : [])
                        }
                    }
                }.frame(height:min(238,CGFloat(skills.count + tools.count)*35))
            }
            Divider()
            Button("Manage plugins…") {
                choosingSkill = false
                SettingsNavigator.shared.show(.init(pane:.plugins),using:openSettings)
            }.buttonStyle(.link)
        }.padding(14).frame(width: 282)
    }

    private var connection: some View {
        ConnectionMenu(
            store: viewModel.providerStore, selected: session.provider(viewModel.providerStore),
            dictionary: session.skill.id == "dictionary", codexSession: session, canSetCodexDefault: true,
            select: viewModel.chooseModel
        )
        .disabled(session.running)
        .windowPopover(isPresented:$showCodex) { CodexSettings(session: session) }
    }

    private func saveSkill() {
        let initial = Skill(
            name: "", instruction: (session.lastSkill ?? session.skill).instruction, providerID: nativeAgent ? nil : session.override?.id)
        SettingsNavigator.shared.show(.init(pane:.plugins,skill:initial),using:openSettings)
    }

    private var topToolbar: some View {
        @Bindable var session = session
        return HStack(spacing: 8) {
            if viewModel.standard {
                iconButton(systemName: "sidebar.left", help: "Toggle sidebar", action: viewModel.toggleSidebar)
            }
            Text(hasResult ? session.lastSkill?.displayName ?? "Richer" : "Richer")
                .font(.system(size: 14, weight: .semibold)).lineLimit(1)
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
                        }
                    } label: {
                        Label("Save chat", systemImage: "tray.and.arrow.down")
                            .font(.callout).lineLimit(1)
                    }
                    .buttonStyle(.bordered).controlSize(.small).buttonBorderShape(.capsule)
                    .disabled(viewModel.executing || session.savingTemporary)
                    .help("Save this temporary chat to history")
                }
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
                                        SettingsNavigator.shared.show(.init(pane:.plugins,skill:skill),using:openSettings)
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
            }.fixedSize().disabled(pendingDrops > 0 || viewModel.isRecording)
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
            ActionButton(actions:chatActions).fixedSize()
        }
    }

    // Evaluate availability only when a menu opens. Both entry points share commands.
    private func chatActions(search:Bool) -> [ChatAction] {
        var items = [ChatAction]()
        if search {
            if pendingDrops == 0 && !viewModel.isRecording {
                items.append(.init(String(localized:"New task"),"square.and.pencil") {
                    if let newTask = viewModel.newTask { newTask() } else { viewModel.resetForFreshInput() }
                })
                if let previous = viewModel.previousTask { items.append(.init(String(localized:"Previous task"),"chevron.left",perform:previous)) }
                if let next = viewModel.nextTask { items.append(.init(String(localized:"Next task"),"chevron.right",perform:next)) }
            }
            items.append(.init(String(localized:"Attach files or folders"),"paperclip",perform:attachFiles))
            items.append(.init(String(localized:"Attach screenshot"),"camera.viewfinder",enabled:!session.running,perform:viewModel.onScreenshot))
            items.append(.init(String(localized:"Manage plugins…"),"puzzlepiece.extension") {
                SettingsNavigator.shared.show(.init(pane:.plugins),using:openSettings)
            })
            if hasResult && !session.running && !session.chat.turns.isEmpty {
                items.append(.init(markdown ? String(localized:"Show source") : String(localized:"Automatic"),"text.alignleft") { markdown.toggle() })
            }
            items.append(.init(viewModel.standard ? String(localized:"Switch to floating window") : String(localized:"Open standard window"),
                               "arrow.up.left.and.arrow.down.right",enabled:pendingDrops == 0,perform:viewModel.switchWindow))
        }
        if !session.running && session.chat.turns.isEmpty && session.pending == nil && session.retry == nil && session.lastInput.isEmpty {
            items.append(.init(String(localized:"Temporary chat"),session.temporary ? "checkmark.circle.fill" : "eye.slash") { session.temporary.toggle() })
        } else {
            items.append(.init(String(localized:"New temporary chat"),"eye.slash",perform:viewModel.newTemporary))
        }
        items.append(.init(String(localized:"Captions"),"captions.bubble",perform:viewModel.onCaptions))
        items.append(.init(String(localized:"Save as plugin…"),"sparkles",perform:saveSkill))
        if !viewModel.inputText.isEmpty {
            items.append(.init(String(localized:"Read aloud"),"speaker.wave.2") { SpeechSynthesizer.shared.toggle(viewModel.inputText) })
            items.append(.init(String(localized:"Copy input"),"doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(viewModel.inputText,forType:.string)
            })
        }
        items.append(.init(String(localized:"Settings…"),"gearshape") { SettingsNavigator.shared.show(nil,using:openSettings) })
        if session.temporary && !session.chat.turns.isEmpty {
            items.append(.init(String(localized:"Discard temporary chat"),"trash",
                enabled:!viewModel.executing && !session.savingTemporary && !viewModel.isRecording && pendingDrops == 0,destructive:true) {
                confirmDiscard = true
            })
        }
        return items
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
            if completing { pluginList }
    }

    private var inputBlock: some View {
        let expandable = !viewModel.standard && !hasResult && !completing && session.retry == nil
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
                    else if !viewModel.standard && !session.running {
                        viewModel.hide()
                    }
                },
                onDown: nativeAgent && !completing ? nil : {
                    if completing { composer.index = (composer.index + 1) % max(1,composer.rows.count) }
                    else { refreshCompletion(browse:true) }
                },
                onCompletion: complete,
                onCaret: { editor in
                    composer.editor = editor
                    refreshCompletion()
                },
                wantsNavigation: completing,
                onUp: {
                    guard completing else { return false }
                    composer.index = max(0,composer.index - 1)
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
                Image(systemName:session.running ? "text.line.first.and.arrowtriangle.forward" : "pause.circle")
                Text(viewModel.queuePaused || (!session.running) ? "Queue paused" : "Queued")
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
        HStack(spacing: compact ? 7 : 10) {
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
                iconButton(systemName:"stop.circle", help:"Stop") {
                    session.stop()
                }
            }
            let sendLabel: LocalizedStringKey = viewModel.isRecording ? "Finish" :
                session.running ? (session.agentInput.active == nil ? "Queue follow-up" : "Send to agent") : "Run"
            Button(action: submit) {
                Image(systemName:viewModel.isRecording ? "checkmark" : "arrow.up")
                    .font(.system(size:16,weight:.semibold)).frame(width:31,height:31)
                    .foregroundStyle(canSubmit ? Color.white : .secondary)
                    .background(canSubmit ? Color.accentColor : Color.primary.opacity(0.085), in:Circle())
            }.buttonStyle(.plain).disabled(!canSubmit).help(sendLabel).accessibilityLabel(sendLabel)
        }
    }

    private var attachButton: some View {
        iconButton(systemName:"plus",help:"Attach files or folders",action:attachFiles)
            .frame(width:30,height:30).background(Color.primary.opacity(0.055),in:Circle())
    }

    private func attachFiles() {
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

    // MARK: - Helpers

    private func iconButton(systemName: String, help: LocalizedStringKey, active: Bool = false, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(active ? Color.accentColor : Color.secondary)
                .frame(width: 26, height: 26)
                .background(active ? Color.accentColor.opacity(0.13) : .clear, in: .rect(cornerRadius: 7))
                .contentShape(.rect)
        }
        .buttonStyle(.plain).disabled(!enabled).opacity(enabled ? 1 : 0.35)
        .accessibilityLabel(help).help(help)
    }

}

enum LanguageOptions {
    static let codes: [String] = [
        "en", "zh", "ja", "ko", "es", "fr", "de", "pt", "ru", "it",
    ]
}

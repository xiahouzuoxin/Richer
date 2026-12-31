import AVFoundation
import AppKit
import Observation
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct InputView: View {
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("richer.accent") private var accentChoice = AccentChoice.automatic
    @AppStorage(RicherPalette.key) private var palette = RicherPalette.porcelain
    @Bindable var viewModel: InputViewModel
    @Environment(\.modelContext) private var modelContext
    @Environment(\.openSettings) private var openSettings
    var onPinChanged: (Bool) -> Void
    var onOpenHistory: () -> Void

    @AppStorage(InterfaceSize.key) private var interface = InterfaceSize.standard
    @AppStorage(ChatText.sizeKey) private var customSize: Int?
    private var size: Int { interface.chatSize(customSize) }
    @AppStorage("richer.markdown") private var markdown = true
    @AppStorage(AppAppearance.compactKey) private var compact = AppAppearance.compactByDefault
    @AppStorage("richer.dismissSetup") private var dismissSetup = false
    @State private var confirmDiscard = false
    @State private var showCodex = false
    @State private var scheduleSource:String?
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
    private var hasResult: Bool { session.running || !session.status.isEmpty || !session.output.isEmpty || !session.chat.turns.isEmpty }
    @State private var expandedDraft = false
    private var editorHeight: CGFloat {
        if !expandedDraft && viewModel.inputText.utf8.count >= 4096 { return 76 }
        let draft = viewModel.inputText
        if draft.utf8.count <= 42 && !draft.utf8.contains(10) {
            return viewModel.standard ? max(32,ceil(CGFloat(size) * 1.3) + 10) : 46
        }
        if draft.utf8.count > 900 { return 130 }
        let lines = draft.prefix(180).lazy.filter(\.isNewline).prefix(4).count
        if lines >= 3 || draft.utf8.count > 400 { return 130 }
        return lines > 0 || draft.prefix(43).count > 42 ? 92 : 46
    }
    private var dockedCaptions:CaptionWindowController? {
        guard let bar = viewModel.pluginHost?.captionController, bar.embedded else { return nil }
        return bar
    }

    private var floatingCaptions: CaptionViewModel? {
        guard dockedCaptions == nil else { return nil }
        return viewModel.caption()
    }

    private func floatingCaptionRow(_ model: CaptionViewModel, _ host: Coordinator) -> some View {
        HStack(spacing: 10) {
            WindowMenu {
                Button("Dock in chat") { host.captionController.dock() }
                Button("Show captions") { host.captionController.reveal() }
                Button(model.isRecording ? "Pause captions" : "Resume captions") {
                    if !model.isRecording { viewModel.stopDictation() }
                    model.toggleMic()
                }
                Button("Insert captions") { viewModel.insertCaptions() }.disabled(!model.hasText)
                Divider()
                Button("End captions") { host.captionController.close() }
            } label: {
                Label("Live captions",systemImage:model.isRecording ? "waveform" : "pause.circle")
                    .foregroundStyle(model.isRecording ? Color.red : Color.secondary)
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Captions")
            if (viewModel.nextSkill ?? session.skill).id != "dictionary" {
                CaptionSharing(model:model)
            }
            Spacer()
        }
        .interfaceFont(.caption)
        .frame(height:20)
        .padding(.horizontal,viewModel.standard ? 12 : 0)
    }

    private struct PanelRequest: Equatable {
        let chat: UUID
        let height: CGFloat
    }

    private var desiredHeight: CGFloat {
        let extra:CGFloat = dockedCaptions == nil ? (floatingCaptions == nil ? 0 : 26) : CaptionWindowController.height + (compact ? 4 : 7)
        if completing {
            let count = composer.loading ? 7 : max(1,min(8,composer.rows.count))
            return min(520 + extra, 182 + extra + editorHeight + (hasFiles ? 44 : 0) + CGFloat(count * 38))
        }
        if hasResult || session.retry != nil { return 520 + extra }
        var height = (compact ? 110 : 124) + editorHeight + extra
        if !dismissSetup && session.provider(viewModel.providerStore) == nil { height += 30 }
        if hasFiles { height += 44 }
        if session.materials.notice != nil { height += 38 }
        if session.materials.items.contains(where: { $0.error != nil || ($0.ready && !$0.usable) }) { height += 28 }
        if session.error != nil { height += 42 }
        if session.needsReattachment && !hasFiles { height += 24 }
        return height
    }

    var body: some View {
        Group {
            if viewModel.standard, let host = viewModel.pluginHost, host.inputController.browser.scheduled {
                ScheduledTasks(owner:host).richerTheme().ignoresSafeArea(.container,edges:.top)
            } else { chatContent }
        }
        .onChange(of: session.running) { wasRunning, running in
            guard wasRunning && !running else { return }
            defer { nextSkill = nil }
            if session.error == nil && !session.output.isEmpty && session.status != "Stopped"
            {
                if let nextSkill {
                    viewModel.select(nextSkill)
                } else if session.skill.id != "dictionary" {
                    if !session.skill.writing && session.skill.id != "free" && session.routing == TaskRouting() {
                        session.override = session.lastProvider
                        session.skill = .free
                    }
                }
            }
        }
    }

    @ViewBuilder private var chatContent: some View {
        @Bindable var session = session
        VStack(alignment: .leading, spacing: compact ? 4 : 7) {
            topToolbar.frame(height: viewModel.standard ? Self.toolbarHeight : nil)
            if (viewModel.standard || !completing) && (hasResult || session.retry != nil) {
                TaskResultView(session: session, store: viewModel.providerStore)
                    .environment(viewModel)
                    .environment(\.chatTextSize,size)
                    .environment(\.compactTranscript,compact)
                    .environment(\.automaticAnswer,markdown)
                if !viewModel.standard && floatingCaptions == nil { Divider() }
            } else if viewModel.standard {
                if !completing && !hasFiles && session.pending == nil && session.error == nil &&
                    !session.needsReattachment && !viewModel.isRecording && dockedCaptions == nil && floatingCaptions == nil {
                    ChatStart(vm:viewModel, selected:skillTitle, schedule:{
                        scheduleSource = nil
                        var item = Schedule(prompt:viewModel.inputText,telegram:viewModel.pluginHost?.telegram.defaultScheduleDelivery == true)
                        item.agent = (engine ?? .richer).rawValue
                        viewModel.requestedSchedule = item
                    },
                              browse:{ refreshCompletion(browse:true) })
                } else { Spacer(minLength:0) }
            }
            if let model = floatingCaptions, let host = viewModel.pluginHost {
                floatingCaptionRow(model,host)
                if !viewModel.standard { Divider() }
            }
            if let bar = dockedCaptions, let captions = bar.viewModel {
                bar.surface(captions).frame(maxWidth:viewModel.standard ? 960 : .infinity)
                    .frame(maxWidth:.infinity).frame(height:CaptionWindowController.height).layoutPriority(1)
            }
            if viewModel.standard {
                completions.frame(maxHeight: 215)
            }
            VStack(alignment:.leading, spacing: compact ? 6 : 10) {
                if let destination = session.sharingDestination(viewModel.providerStore) {
                    Label("Sending will share chat context with \(destination).",systemImage:"arrow.up.forward")
                        .interfaceFont(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).help(destination)
                }
                if !session.agentInput.unconfirmed.isEmpty || !session.agentInput.pending.isEmpty { agentMessages }
                if !viewModel.followUps.isEmpty { followUpQueue }
                if !dismissSetup && !hasResult && session.provider(viewModel.providerStore) == nil {
                    HStack {
                        Label("Choose a model below or connect a local agent.",systemImage:"sparkles")
                        Spacer()
                        Button { dismissSetup = true } label: { Image(systemName:"xmark") }.help("Dismiss")
                    }.interfaceFont(.callout).foregroundStyle(.secondary)
                }
                if !hasResult && session.retry == nil && session.needsReattachment && session.materials.items.isEmpty {
                    Label("Reattach files to use their original contents.",systemImage:"paperclip")
                        .interfaceFont(.caption).foregroundStyle(.secondary)
                }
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
                        .fill(palette.editor)
                        .strokeBorder(Color.primary.opacity(0.15), lineWidth:0.5)
                }
            }
            .frame(maxWidth:viewModel.standard ? 960 : .infinity)
            .frame(maxWidth:.infinity)
            .layoutPriority(1)
        }
        .padding(.horizontal,compact ? 15 : 21).padding(.top,viewModel.standard ? viewModel.toolbarInset : (compact ? 6 : 8))
        .padding(.bottom,compact ? 10 : 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .richerTheme(palette,accent:accentChoice,interface:interface)
        .ignoresSafeArea(.container, edges: .top)
        .overlay {
            if dropping {
                ZStack {
                    RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .windowBackgroundColor))
                    RoundedRectangle(cornerRadius: 12).stroke(.tint, lineWidth: 3)
                    Label("Drop to attach", systemImage: "arrow.down.doc").interfaceFont(.title3)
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
                if let host = viewModel.pluginHost { host.discardTemporary([session.chat.id]) }
                else { viewModel.resetForFreshInput(); session.temporary = HistoryWriter.temporaryByDefault }
            }
        }
        .onChange(of:engine, initial:true) { _, _ in
            composer.dismiss()
            refreshCompletion()
        }
        .onChange(of:workspace?.id) { _, _ in refreshCompletion() }
        .sheet(item:$viewModel.requestedSchedule,onDismiss:{ scheduleSource = nil }) { draft in
            if let owner = viewModel.pluginHost {
                ScheduleEditor(owner:owner,item:draft,interpret:scheduleSource.flatMap(Schedule.command)?.isEmpty == false && engine == nil &&
                    session.provider(owner.providerStore)?.scheduleKey == owner.providerStore.activeProvider?.scheduleKey) {
                    if let scheduleSource, viewModel.inputText == scheduleSource { viewModel.editDraft("") }
                }
            }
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
        .onChange(of: viewModel.standard ? nil : PanelRequest(chat:session.chat.id,height:desiredHeight), initial:true) { _, request in
            guard let request else { return }
            DispatchQueue.main.async { [weak viewModel] in
                guard let viewModel, !viewModel.standard, viewModel.session.chat.id == request.chat else { return }
                viewModel.resize(request.height)
            }
        }
        .onChange(of: viewModel.inputText) { _, draft in
            if draft.utf8.count < 4096 { expandedDraft = false }
            refreshCompletion()
        }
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
            session.skill = items.first { $0.enabled && $0.id == session.skill.id } ?? .free
        }
        .onChange(of: viewModel.providerStore.providers) { old, new in
            guard let choice = session.override, let before = old.first(where: { $0.id == choice.id }),
                let after = new.first(where: { $0.id == choice.id }),
                before.defaultModel != after.defaultModel && choice.defaultModel == before.defaultModel else { return }
            session.override = after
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
        viewModel.select(skill)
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
        // Avoid bridging the editor string and consulting the input method for ordinary typing.
        if !browse && !nativeAgent && !text.hasPrefix("/") && !text.utf8.contains(36) && !text.utf8.contains(64) { composer.dismiss(); return }
        let editor = composer.editor
        guard editor?.hasMarkedText() != true else { return }
        let range = editor?.string == text ? editor?.selectedRange() : nil
        composer.update(text,selection:range ?? NSRange(location:text.utf16.count,length:0),
                        folder:workspace,engine:engine ?? .richer,
                        skills:(nativeAgent ? [] : [.free]) + viewModel.pickerSkills,
                        servers:session.running ? [] : viewModel.pickerTools,browse:browse,
                        chats:text.utf8.contains(64) && viewModel.pluginHost?.canReferenceChats == true ? viewModel.matchingChats : nil)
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
            session.prepare(viewModel,context:modelContext,clearDraft:true,snapshot:viewModel.liveAttachment())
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
            else { session.prepare(viewModel,context:modelContext,clearDraft:true,snapshot:viewModel.liveAttachment()) }
        case "cli":
            viewModel.inputText = ""
            openCLI("")
        default:
            openCLI(draft)
        }
    }

    private func accept(_ row: CodexSuggestion) {
        switch row.action {
        case .chat(let chat):
            if composer.replace("",vm:viewModel) { viewModel.addReference(chat) }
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
        case .command("schedule"):
            composer.replace("/schedule ",vm:viewModel)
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
                Text(verbatim:composer.token?.marker == "@" ? engine?.title ?? "" : String(localized:"Plugins")).interfaceFont(.subheadline).fontWeight(.medium).foregroundStyle(.secondary)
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
        if session.skill.id != "dictionary", let captions = viewModel.caption(),
           captions.sendWithMessage && captions.hasText { return true }
        return session.usesLatestAnswer || hasFiles
    }

    private func beginSchedule(_ draft:String) {
        composer.dismiss()
        guard let request = Schedule.command(draft) else { return }
        scheduleSource = viewModel.inputText
        var item = Schedule(prompt:request.isEmpty ? session.chat.turns.last?.question ?? "" : request,telegram:viewModel.pluginHost?.telegram.defaultScheduleDelivery == true)
        item.agent = (engine ?? .richer).rawValue
        viewModel.requestedSchedule = item
    }

    private func submit() {
        guard canSubmit else { return }
        if viewModel.isRecording {
            viewModel.toggleDictation()
            return
        }
        if Schedule.command(viewModel.inputText) != nil {
            beginSchedule(viewModel.inputText)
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
        session.prepare(viewModel, context: modelContext, clearDraft: true, snapshot:viewModel.liveAttachment())
    }

    @State private var choosingSkill = false
    @State private var managingAttachments = false
    private func skillChoice(_ skill: Skill) -> some View {
        let checked = session.routing.pluginID == nil && session.codexOptions.skill == nil && session.skill.id == skill.id
        return Button {
            choosingSkill = false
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
        if let id = session.routing.pluginID {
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
            skillChoice(.free)
            if engine == .codex && !session.running {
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
                            let checked = session.routing.pluginID == tool.id
                            Button {
                                choosingSkill = false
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
            dictionary: session.skill.id == "dictionary", session: session, showsAgents: true,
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

    static let toolbarHeight: CGFloat = 26

    private var topToolbar: some View {
        @Bindable var session = session
        return HStack(spacing: 8) {
            if viewModel.standard && viewModel.sidebarHidden {
                // Keep the native stoplights and their hit regions clear.
                Color.clear.frame(width:68,height:1).allowsHitTesting(false)
                Self.iconButton(systemName:"square.and.pencil",help:"New task") {
                    if let newTask = viewModel.newTask { newTask() } else { viewModel.resetForFreshInput() }
                }.disabled(pendingDrops > 0 || viewModel.isRecording)
                Self.iconButton(systemName: "sidebar.left", help: "Toggle sidebar", action: viewModel.toggleSidebar)
            }
            Text(hasResult ? session.lastSkill?.displayName ?? "Richer" : "Richer")
                .font(interface.toolbarTitle).lineLimit(1)
            if session.skill.writing {
                Self.iconButton(systemName: "slider.horizontal.3", help: "Writing options") { writingOptions = true }
                    .windowPopover(isPresented: $writingOptions) {
                        VStack(alignment: .leading, spacing: 12) {
                            let skill = session.skill
                            HStack {
                                Text(skill.displayName).interfaceFont(.headline)
                                Spacer()
                                Button("Edit prompt…") {
                                    writingOptions = false
                                    SettingsNavigator.shared.show(.init(pane:.plugins,skill:skill),using:openSettings)
                                }.buttonStyle(.link)
                            }
                            switch skill.id {
                            case "translate": languageRow
                            case "refine": RefineOptionsView(options: $session.options, compact: true)
                            default: EmptyView()
                            }
                        }.padding().frame(width: 390)
                    }.disabled(session.running)
            }
            if session.chat.hasSentAttachments {
                Self.iconButton(systemName:"paperclip", help:"Manage chat attachments", active:managingAttachments) {
                    managingAttachments.toggle()
                }
                .windowPopover(isPresented:$managingAttachments) {
                    SentAttachments(session:session).environment(viewModel)
                }
            }
            if HistoryWriter.offline {
                Label("History unavailable. Temporary chat", systemImage:"exclamationmark.triangle")
                    .interfaceFont(.caption).help("Quit and reopen Richer to retry opening history.")
            } else if session.temporary {
                if session.chat.turns.isEmpty {
                    Label("Temporary chat", systemImage: "eye.slash").interfaceFont(.caption).foregroundStyle(.secondary)
                } else {
                    Button {
                        Task { @MainActor in
                            await session.saveTemporary(in: modelContext)
                        }
                    } label: {
                        Label("Save chat", systemImage: "tray.and.arrow.down")
                            .interfaceFont(.callout).lineLimit(1)
                    }
                    .buttonStyle(.bordered).controlSize(.small).buttonBorderShape(.capsule)
                    .disabled(viewModel.executing || session.savingTemporary)
                    .help("Save this temporary chat to history")
                }
            } else if !hasResult {
                Text("New task").foregroundStyle(.secondary)
            }
            Spacer()
            if let action = telegramAction {
                let on = action.checked
                let hint:LocalizedStringKey = !action.enabled ? "This run uses its own delivery setting" :
                    on ? "Telegram on · Stop sending approvals and results for this chat" :
                         "Telegram off · Send future approvals and results for this chat"
                Button(action:action.perform) {
                    TelegramMark(active:on)
                        .frame(width:26,height:26).contentShape(Rectangle())
                }.buttonStyle(.plain).fixedSize().disabled(!action.enabled)
                    .help(hint).accessibilityLabel(action.name)
                    .accessibilityAddTraits(on ? .isSelected : [])
            }
            WindowControls(viewModel:viewModel,dropping:pendingDrops > 0,onPinChanged:onPinChanged).equatable()
            ActionButton(actions:chatActions).fixedSize()
        }
    }

    private var telegramAction:ChatAction? {
        let session = viewModel.session
        guard !session.temporary, !HistoryWriter.offline, let owner = viewModel.pluginHost,
              let recipient = owner.telegram.recipient, owner.nativeDefaults.bool(forKey:"tg.enabled") else { return nil }
        let chat = session.chat.id
        let fixed = session.running ? owner.taskDelivery(chat) : nil
        let on = fixed ?? owner.telegram.chatPreference(chat)
        return ChatAction(String(localized:"Telegram notifications"),"bell",enabled:fixed == nil,checked:on) {
            guard session.chat.id == chat, !session.temporary, owner.taskDelivery(chat) == nil,
                  owner.telegram.recipient == recipient else { return }
            owner.telegram.setPreference(!on,for:chat)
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
            if session.chat.hasSentAttachments {
                items.append(.init(String(localized:"Manage chat attachments"),"paperclip") { managingAttachments = true })
            }
            if !session.chat.turns.isEmpty {
                items.append(.init(String(localized:"Find in chat") + "     ⌘F","text.magnifyingglass") { session.requestFindFocus = true; session.finding = true })
            }
            if let host = viewModel.pluginHost {
                items.append(.init(String(localized:"Resume last task"),"arrow.uturn.backward") { host.resumeLastTask() })
                for vm in host.liveSessions where vm.executing && vm !== viewModel {
                    items.append(.init("In progress · " + String(vm.session.lastInput.prefix(60)),"clock") { host.select(vm) })
                }
            }
            for pane in SettingsScene.Pane.allCases {
                items.append(.init(pane.searchLabel,pane.symbol) {
                    SettingsNavigator.shared.show(.init(pane:pane),using:openSettings)
                })
            }
            if !session.running {
                for skill in [Skill.free] + viewModel.pickerSkills {
                    items.append(.init("Plugin · " + skill.displayName,skill.symbol) { pick(skill) })
                }
                for tool in viewModel.pickerTools {
                    items.append(.init("Plugin · " + tool.displayName,"puzzlepiece.extension") { viewModel.selectPlugin(tool.id) })
                }
                if session.skill.id != "dictionary" {
                    for agent in AgentEngine.allCases where agent != .richer {
                        if let choice = viewModel.providerStore.configuration(agent) {
                            items.append(.init("Agent · " + agent.title,"cpu",agent:agent) { viewModel.chooseModel(choice) })
                        }
                    }
                }
                for config in viewModel.providerStore.providers where config.kind.isDictionaryKind == (session.skill.id == "dictionary") {
                    items.append(.init(config.label + " · " + config.defaultModel,"cpu") { viewModel.chooseModel(config) })
                    if !config.kind.isDictionaryKind {
                        for id in config.modelChoices.prefix(50) where id != config.defaultModel {
                            var model = config
                            model.defaultModel = id
                            items.append(.init(config.label + " · " + id,"cpu") { viewModel.chooseModel(model) })
                        }
                    }
                }
            }
            items.append(.init(viewModel.standard ? String(localized:"Switch to floating window") : String(localized:"Open standard window"),
                               "arrow.up.left.and.arrow.down.right",enabled:pendingDrops == 0,perform:viewModel.switchWindow))
        }
        if hasResult && !session.running && !session.chat.turns.isEmpty {
            items.append(.init(markdown ? String(localized:"Show source") : String(localized:"Show formatted text"),
                               markdown ? "chevron.left.forwardslash.chevron.right" : "text.alignleft") { markdown.toggle() })
        }
        if let telegramAction { items.append(telegramAction) }
        if !session.running && session.chat.turns.isEmpty && session.pending == nil && session.retry == nil && session.lastInput.isEmpty {
            items.append(.init(String(localized:"Temporary chat"),session.temporary ? "checkmark.circle.fill" : "eye.slash") { session.temporary.toggle() })
        } else {
            items.append(.init(String(localized:"New temporary chat"),"eye.slash",perform:viewModel.newTemporary))
        }
        if search {
            if viewModel.caption() == nil {
                items.append(.init(String(localized:"Start live captions"),"captions.bubble",perform:viewModel.onCaptions))
            } else if let bar = dockedCaptions {
                items.append(.init(String(localized:"Float captions"),"captions.bubble") { bar.detach() })
            } else {
                items.append(.init(String(localized:"Dock in chat"),"captions.bubble") { viewModel.pluginHost?.captionController.dock() })
            }
        }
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
                enabled:viewModel.canDiscardTemporary && pendingDrops == 0,destructive:true) {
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
            Self.iconButton(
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
                Button("Insert captions") { viewModel.insertCaptions() }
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
                MaterialsBar(materials: session.materials, codex:engine == .codex ? session.codexOptions : nil, agent:engine,openChat:viewModel.openReference)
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
                focusRequest: viewModel.focusRequest,
                onSubmit: submit,
                onPaste: { board in
                    let items = Material.pasteboard(board)
                    session.materials.add(items)
                    return !items.isEmpty
                },
                onEscape: {
                    if completing { composer.dismiss() }
                    else if !viewModel.standard {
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
            .padding(.trailing, viewModel.inputText.utf8.count >= 4096 ? 26 : 0)
            if viewModel.inputText.utf8.count >= 4096 {
                Button { expandedDraft.toggle() } label: {
                    Image(systemName:expandedDraft ? "chevron.up" : "chevron.down")
                }.buttonStyle(.borderless).help(expandedDraft ? "Collapse draft" : "Expand draft")
                    .frame(maxWidth:.infinity,alignment:.trailing)
            }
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
            }.interfaceFont(.callout)
        } else if let item = inbox.pending.first {
            HStack {
                Label("Sent to agent",systemImage:"arrow.up.circle")
                Text(verbatim:String(item.text.prefix(60))).lineLimit(1)
            }.interfaceFont(.callout).foregroundStyle(.secondary)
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
                            if viewModel.followUps.count > 1 {
                                Button("Move up") { viewModel.moveFollowUp(item.id,by:-1) }
                                    .disabled(item.id == first.id)
                                Button("Move down") { viewModel.moveFollowUp(item.id,by:1) }
                                    .disabled(item.id == viewModel.followUps.last?.id)
                            }
                            Button("Move to input") { viewModel.removeFollowUp(item.id,edit:true) }
                                .disabled(viewModel.hasDraft)
                            Button("Remove") { viewModel.removeFollowUp(item.id) }
                        }
                    }
                } label: { Image(systemName:"ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Queued")
            }.interfaceFont(.callout)
        }
    }

    private var actionRow: some View {
        HStack(spacing: compact ? 7 : 10) {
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
                    .interfaceFont(.caption2)
                    .foregroundStyle(.orange)
                    .lineLimit(1)
                    .help(err)
            } else if viewModel.isRecording {
                Text("Listening… · \(activeMicName)")
                    .interfaceFont(.caption2)
                    .foregroundStyle(.red)
                    .lineLimit(1)
                    .help(activeMicName)
            }
            if session.running {
                Self.iconButton(systemName:"stop.circle", help:"Stop") {
                    session.stop()
                }
            }
            let sendLabel: LocalizedStringKey = viewModel.isRecording ? "Finish" :
                session.running ? (session.agentInput.active == nil ? "Queue follow-up" : "Send to agent") : "Run"
            Button(action: submit) {
                Image(systemName:viewModel.isRecording ? "checkmark" : "arrow.up")
                    .font(.system(size:16,weight:.semibold)).frame(width:31,height:31)
                    .foregroundStyle(canSubmit ? (colorScheme == .dark && accentChoice == .automatic ? Color.black : .white) : .secondary)
                    .background(canSubmit ? Color.accentColor : Color.primary.opacity(0.085), in:Circle())
            }.buttonStyle(.plain).disabled(!canSubmit).help(sendLabel).accessibilityLabel(sendLabel)
        }
    }

    private var attachButton: some View {
        WindowMenu {
            Button("Attach files or folders…",action:attachFiles)
            if viewModel.pluginHost?.canReferenceChats == true {
                Button("Reference chat…") {
                    let text = viewModel.inputText
                    viewModel.editDraft(text + (text.isEmpty || text.last?.isWhitespace == true ? "@" : " @"))
                    refreshCompletion()
                }.disabled(session.running)
            }
            Button("Attach screenshot",action:viewModel.onScreenshot).disabled(session.running)
            Divider()
            if let model = viewModel.caption() {
                if let bar = dockedCaptions {
                    Button("Float captions") { bar.detach() }
                } else {
                    Button("Dock in chat") { viewModel.pluginHost?.captionController.dock() }
                }
                Button("Insert captions") { viewModel.insertCaptions() }.disabled(!model.hasText)
            } else {
                Button("Start live captions",action:viewModel.onCaptions)
            }
        } label: {
            Image(systemName:"plus").frame(width:30,height:30)
        }.help("Add files, a screenshot or live captions").accessibilityLabel("Add attachment")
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

    static func iconButton(systemName: String, help: LocalizedStringKey, active: Bool = false, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(active ? Color.accentColor : Color.secondary)
                .frame(width: 26, height: 26)
                .background {
                    if active { RoundedRectangle(cornerRadius:7).fill(Color.accentColor.opacity(0.13)) }
                }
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

// Keep navigation out of the editor's per-keystroke invalidation path.
// Window and navigation changes are observed here, on the owning VM.
struct WindowControls: View, Equatable {
    let viewModel:InputViewModel
    let dropping:Bool
    let onPinChanged:(Bool) -> Void

    nonisolated static func == (lhs:Self, rhs:Self) -> Bool {
        lhs.viewModel === rhs.viewModel && lhs.dropping == rhs.dropping
    }
    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                if !viewModel.standard {
                    InputView.iconButton(systemName: "square.and.pencil", help: "New task") {
                        if let newTask = viewModel.newTask { newTask() } else { viewModel.resetForFreshInput() }
                    }
                }
                InputView.iconButton(systemName: "chevron.left", help: "Previous task", enabled: viewModel.previousTask != nil) {
                    viewModel.previousTask?()
                }
                InputView.iconButton(systemName: "chevron.right", help: "Next task", enabled: viewModel.nextTask != nil) {
                    viewModel.nextTask?()
                }
            }.fixedSize().disabled(dropping || viewModel.isRecording)
            InputView.iconButton(systemName: viewModel.standard ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                       help: viewModel.standard ? "Switch to floating window" : "Open standard window",
                       enabled: !dropping, action: viewModel.switchWindow)
            if !viewModel.standard {
                InputView.iconButton(systemName: viewModel.pinned ? "pin.fill" : "pin",
                           help: viewModel.pinned ? "Unpin" : "Keep window on top", active: viewModel.pinned) {
                    viewModel.pinned.toggle()
                    onPinChanged(viewModel.pinned)
                }
            }
        }.fixedSize()
    }
}

private struct ChatStart: View {
    let vm:InputViewModel
    let selected:String
    let schedule:()->Void
    let browse:()->Void
    @State private var hovered:String?

    private struct Choice:Identifiable {
        let id:String
        let title:String
        let icon:String
        let action:()->Void
    }

    private var choices:[Choice] {
        let skills = vm.pickerSkills
        let tools = vm.pickerTools
        var result = skills.prefix(4).map { skill in
            Choice(id:skill.id,title:skill.displayName,icon:skill.symbol) { vm.select(skill) }
        }
        if vm.pluginHost != nil {
            result.append(.init(id:"/schedule",title:String(localized:"Scheduled"),icon:"calendar.badge.plus",action:schedule))
        }
        for tool in tools where result.count < 7 {
            result.append(.init(id:tool.id.uuidString,title:tool.displayName,icon:tool.plugin?.icon ?? "puzzlepiece.extension") {
                vm.selectPlugin(tool.id)
            })
        }
        result.append(.init(id:"/more",title:String(localized:"All plugins"),icon:"square.grid.2x2",action:browse))
        return result
    }

    var body:some View {
        GeometryReader { proxy in
            let short = proxy.size.height < 280
            let idle = vm.session.skill.id == Skill.free.id && vm.session.routing.pluginID == nil && vm.session.codexOptions.skill == nil
            let options = choices
            let columns = min(4,options.count)
            VStack(spacing:short ? 12 : 21) {
                VStack(spacing:8) {
                    if !short {
                        Image(nsImage:NSApp.applicationIconImage).resizable().frame(width:56,height:56).accessibilityHidden(true)
                    }
                    Text(idle ? String(localized:"What can I help you with?") : selected)
                        .font(.system(size:short ? 19 : 24,weight:.semibold,design:.rounded)).lineLimit(1)
                }
                if proxy.size.height >= 150 {
                    LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:9),count:columns),spacing:9) {
                        ForEach(options) { option in
                            let active = option.id == (vm.session.routing.pluginID?.uuidString ?? vm.session.skill.id)
                            let emphasis = active || hovered == option.id
                            Button {
                                option.action()
                                if !option.id.hasPrefix("/") { vm.editDraft(vm.inputText) }
                            } label: {
                                HStack(spacing:6) {
                                    Image(systemName:option.icon).foregroundStyle(Color.accentColor)
                                    Text(verbatim:option.title).lineLimit(1).minimumScaleFactor(0.82)
                                }
                                .interfaceFont(.body).padding(.horizontal,5)
                                .frame(maxWidth:.infinity).frame(height:short ? 33 : 39)
                                .background(Color.accentColor.opacity(emphasis ? 0.09 : 0),in:.rect(cornerRadius:10))
                                .overlay(RoundedRectangle(cornerRadius:10).stroke(emphasis ? Color.accentColor.opacity(0.5) : Color.primary.opacity(0.13)))
                                .contentShape(Rectangle())
                            }.buttonStyle(.plain).help(option.title)
                            .onHover { inside in hovered = inside ? option.id : (hovered == option.id ? nil : hovered) }
                        }
                    }
                }
                if proxy.size.height >= 215 {
                    if idle {
                        let example = String(localized:"Help me plan a productive week in three steps.")
                        Button { if vm.inputText.isEmpty { vm.editDraft(example) } } label: {
                            HStack(spacing:7) {
                                Image(systemName:"lightbulb").foregroundStyle(.orange)
                                Text(verbatim:example).lineLimit(1)
                                Image(systemName:"arrow.down.right").font(.caption)
                            }.foregroundStyle(.secondary)
                        }.buttonStyle(.plain)
                        .opacity(vm.inputText.isEmpty ? 1 : 0)
                        .disabled(!vm.inputText.isEmpty)
                    } else {
                        Button("Back to Ask") { vm.select(.free); vm.editDraft(vm.inputText) }.buttonStyle(.link)
                    }
                }
            }
            .frame(maxWidth:560)
            .frame(width:proxy.size.width,height:proxy.size.height)
        }.frame(minHeight:0).clipped()
    }
}

/// The Telegram badge is drawn directly at toolbar size.
private struct TelegramMark: View {
    let active:Bool
    private static let plane:Path = {
        var p = Path()
        p.move(to:.init(x:3.5,y:8.45))
        p.addLine(to:.init(x:14.2,y:4.1))
        p.addCurve(to:.init(x:15.05,y:4.95),control1:.init(x:14.9,y:3.84),control2:.init(x:15.2,y:4.18))
        p.addLine(to:.init(x:13.35,y:13.27))
        p.addQuadCurve(to:.init(x:12.04,y:13.8),control:.init(x:13.15,y:14.55))
        p.addLine(to:.init(x:8.52,y:11.25))
        p.addQuadCurve(to:.init(x:8.53,y:10.24),control:.init(x:7.83,y:10.8))
        p.addLine(to:.init(x:12.31,y:6.79))
        p.addQuadCurve(to:.init(x:12.05,y:6.51),control:.init(x:12.6,y:6.28))
        p.addLine(to:.init(x:6.87,y:9.92))
        p.addQuadCurve(to:.init(x:5.86,y:10),control:.init(x:6.4,y:10.22))
        p.addLine(to:.init(x:3.5,y:9.24))
        p.addQuadCurve(to:.init(x:3.5,y:8.45),control:.init(x:2.5,y:8.93))
        p.closeSubpath()
        return p
    }()
    var body:some View {
        Circle().fill(active ? Color(red:0.13,green:0.61,blue:0.86) : Color.secondary.opacity(0.74))
            .overlay { Self.plane.fill(.white) }.frame(width:18,height:18)
    }
}

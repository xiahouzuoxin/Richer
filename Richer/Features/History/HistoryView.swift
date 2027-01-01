import SwiftData
import SwiftUI

private struct TemporaryChatLimit: View {
    let coordinator: Coordinator
    @State private var text = ""
    @State private var proposed: Int?
    @FocusState private var editing: Bool

    private func change(_ value: Int?) {
        let old = coordinator.temporaryLimit
        guard proposed == nil else { return }
        guard let value, Coordinator.temporaryRange.contains(value), value != old else {
            text = String(old)
            return
        }
        if value < old && coordinator.liveSessions.lazy.filter(\.eligibleForTemporaryLimit).prefix(value + 1).count > value {
            proposed = value
            text = String(old)
        } else {
            coordinator.setTemporaryLimit(value)
            text = String(value)
        }
    }

    var body: some View {
        LabeledContent("Temporary chat limit") {
            HStack(spacing:5) {
                TextField("",text:$text).labelsHidden().textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing).monospacedDigit().frame(width:42)
                    .accessibilityLabel("Temporary chat limit").focused($editing)
                    .onSubmit { change(Int(text)) }
                    .onChange(of:editing) { _,active in if !active { change(Int(text)) } }
                Stepper("Temporary chat limit",value:Binding(
                    get:{ coordinator.temporaryLimit }, set:{ change($0) }
                ),in:Coordinator.temporaryRange).labelsHidden()
                Text("Max 20").interfaceFont(.caption).foregroundStyle(.secondary).fixedSize().padding(.leading,3)
            }
        }
        .onAppear { text = String(coordinator.temporaryLimit) }
        .help("Active tasks, approvals, queued messages and drafts don’t count toward this limit.")
        .confirmationDialog("Reduce temporary chat limit?", isPresented:Binding(
            get:{ proposed != nil }, set:{ if !$0 { proposed = nil } }
        ), titleVisibility:.visible, presenting:proposed) { value in
            Button("Apply limit",role:.destructive) {
                coordinator.setTemporaryLimit(value)
                text = String(value)
            }
            Button("Cancel",role:.cancel) {}
        } message: { _ in
            Text("Older completed temporary chats above the new limit will be discarded. This cannot be undone.")
        }
    }
}

struct HistoryPreferences: View {
    @Environment(Coordinator.self) private var coordinator
    @Environment(\.modelContext) private var context
    @AppStorage(HistoryWriter.temporaryByDefaultKey) private var temporaryByDefault = false
    @AppStorage(HistoryWriter.retentionKey) private var days = 0
    @AppStorage(HistoryWriter.enabledKey) private var save = true
    @AppStorage(HistoryWriter.toolsKey) private var tools = true
    @AppStorage(HistoryWriter.imagesKey) private var images = true
    @AppStorage(HistoryWriter.referencesKey) private var paths = true
    @State private var proposed = 0
    @State private var confirm = false
    @State private var clear = false
    @State private var failure: String?

    var body: some View {
        Group {
            Section {
                Toggle("Save chat history", isOn:$save)
                Toggle("Start new chats in temporary mode", isOn: $temporaryByDefault).disabled(!save)
                Text(save ? "Applies to both windows. Choose Save chat to keep a temporary chat." : "All new chats are temporary while history is off. Existing chats are kept.")
                    .interfaceFont(.caption).foregroundStyle(.secondary)
                TemporaryChatLimit(coordinator:coordinator)
                Toggle("Save chats that use MCP tools", isOn:$tools).disabled(!save)
                Toggle("Keep compressed copies of attached images", isOn:$images).disabled(!save)
                Toggle("Remember where attached files are stored", isOn:$paths).disabled(!save)
                Picker("Keep history", selection: Binding(get: { days }, set: { value in
                    if value > 0 && (days == 0 || value < days) {
                        proposed = value
                        confirm = true
                    } else { days = value }
                })) {
                    Text("Forever").tag(0)
                    Text("1 day").tag(1)
                    ForEach([7,30,90,365], id:\.self) { Text("\($0) days").tag($0) }
                }
                .disabled(HistoryTransfer.shared.active)
                Button("Clear history…", role:.destructive) { clear = true }.disabled(HistoryTransfer.shared.active)
            } header: { Text("History") } footer: {
                Text("Retention starts after the last reply. Richer saves messages, attachment names and tool activity, not original documents. Local agents may keep separate histories.")
            }
        }
        .onChange(of:days) { _,_ in NotificationCenter.default.post(name:HistoryWriter.retentionChanged,object:nil) }
        .confirmationDialog("Delete expired sessions?", isPresented:$confirm) {
            Button("Apply and delete", role:.destructive) {
                do { try HistoryWriter.prune(context, days: proposed); days = proposed }
                catch { failure = error.localizedDescription }
            }
        } message: { Text("Sessions older than the selected period will be deleted permanently. The period starts after the last answer.") }
        .confirmationDialog("Delete all saved chats?", isPresented:$clear) {
            Button("Delete",role:.destructive) {
                do {
                    try HistoryWriter.clear(context)
                } catch { failure = error.localizedDescription }
            }
        }
        .alert("History", isPresented:Binding(get:{ failure != nil },set:{ _ in failure = nil })) {
            Button("OK") { failure = nil }
        } message: { Text(failure ?? "") }
    }
}

struct SessionSummary: Identifiable, Sendable {
    let id: UUID
    let title: String
    let date: Date
    let agent: String
    let pinned: Bool
    var snippet: String? = nil

    static func excerpt(_ index:String, term:String) -> String? {
        guard !term.isEmpty, let hit = index.range(of:term) else { return nil }
        let start = index.index(hit.lowerBound,offsetBy:-20,limitedBy:index.startIndex) ?? index.startIndex
        return (start == index.startIndex ? "" : "…") + index[start...].prefix(88).split(whereSeparator: \.isNewline).joined(separator:" ")
    }

    // Read only the sidebar projection. Full transcripts are fetched on selection.
    struct Scope: Sendable {
        let caller:UUID
        let start:Date
        let end:Date
        let agent:String
    }

    static func page(_ db: ModelContainer, query: String, limit: Int, offset:Int = 0,scope:Scope? = nil,recent:Bool = false) async throws -> [Self] {
        let context = ModelContext(db)
        context.autosaveEnabled = false
        let term = query.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
        var request = FetchDescriptor<HistoryEntry>(sortBy: [
            SortDescriptor(\.pinnedAt,order:.reverse), SortDescriptor(\.timestamp,order:.reverse)
        ])
        if recent { request.sortBy = [SortDescriptor(\.timestamp,order:.reverse)] }
        if let scope {
            let caller = scope.caller, start = scope.start, end = scope.end, agent = scope.agent
            let allAgents = agent.isEmpty, allText = term.isEmpty
            request.predicate = #Predicate { row in
                row.id != caller && row.timestamp >= start && row.timestamp < end &&
                (allAgents || row.agentKey == agent) && (allText || row.searchText.contains(term))
            }
        } else if !term.isEmpty {
            request.predicate = #Predicate { $0.searchText.contains(term) }
        }
        request.propertiesToFetch = [\.id,\.displayTitle,\.customTitle,\.timestamp,\.agentKey,\.pinnedAt]
        if !term.isEmpty { request.propertiesToFetch.append(\.searchText) }
        request.fetchLimit = limit
        request.fetchOffset = offset
        try Task.checkCancellation()
        return try context.fetch(request).map { row in
            try Task.checkCancellation()
            let name = row.customTitle ?? row.displayTitle ?? String(row.originalText.prefix(100))
            return Self(id:row.id,title:name.isEmpty ? "Richer" : name,date:row.timestamp,
                        agent:row.agentKey ?? "richer",pinned:row.pinnedAt != nil,
                        snippet:term.isEmpty || name.localizedStandardContains(term) ? nil : excerpt(row.searchText,term:term))
        }
    }

    static func resources(_ db:ModelContainer,query:String,limit:Int,offset:Int,caller:UUID,start:Date,end:Date,agent:String = "") async throws -> [Self] {
        try await page(db,query:query,limit:limit,offset:offset,
                       scope:Scope(caller:caller,start:start,end:end,agent:agent))
    }

    static func migrate(_ db: ModelContainer) async throws -> Bool {
        let context = ModelContext(db)
        context.autosaveEnabled = false
        var request = FetchDescriptor<HistoryEntry>(predicate:#Predicate { $0.searchText == "" })
        request.fetchLimit = 30
        var changed = false
        while true {
            try Task.checkCancellation()
            let rows = try context.fetch(request)
            if rows.isEmpty { return changed }
            for row in rows {
                try Task.checkCancellation()
                row.updateSummary((try? row.conversation(includeImages:false)) ?? [])
            }
            try context.save()
            changed = true
            await Task.yield()
        }
    }
}

struct SessionSidebar: View {
    @AppStorage(InterfaceSize.key) private var interface = InterfaceSize.standard
    @AppStorage("richer.accent") private var accent = AccentChoice.automatic
    @AppStorage(RicherPalette.key) private var palette = RicherPalette.porcelain
    let state: SidebarState
    @Environment(Coordinator.self) private var coordinator
    @Environment(\.modelContext) private var context
    @Environment(\.openSettings) private var settings
    @AppStorage("richer.groupByAgent") private var agents = true
    @State private var selection: Task<Void, Never>?
    @State private var pendingID: UUID?
    @State private var rows = [SessionSummary]()
    @State private var query = ""
    @AppStorage(AppAppearance.compactKey) private var compact = AppAppearance.compactByDefault
    @State private var loadedRevision = -1
    @State private var loadedQuery: String?
    @State private var submittedQuery: String?
    @State private var submissions = 0
    @State private var limit = 30
    @State private var revision = 0
    @State private var title = ""
    @State private var choosing = false
    @State private var marked = Set<UUID>()
    @State private var discarding = Set<UUID>()
    private var removing: Set<UUID> { coordinator.pendingDeletion }
    @State private var rename: UUID?
    @State private var failure: String?
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorSchemeContrast) private var contrast
    @FocusState private var focused: Bool
    private struct Load: Equatable { let query: String; let limit, revision: Int; let submissions: Int }
    // Filter transient titles in memory only. Never index a temporary transcript.
    private var liveMatches: [InputViewModel] {
        let term = query.trimmingCharacters(in:.whitespacesAndNewlines)
        return coordinator.liveSessions.filter { vm in
            guard vm.inProgress || vm.listedTemporary else { return false }
            return term.isEmpty || (vm.session.temporary && LiveChatLabel(vm:vm,savedTitle:nil).title.localizedStandardContains(term))
        }
    }
    private var firstMatch: UUID? {
        if !query.isEmpty {
            let matches = liveMatches
            if let vm = matches.first(where:\.awaitingApproval) ?? matches.first(where:\.executing) ?? matches.first {
                return vm.session.chat.id
            }
        }
        return rows.first?.id
    }
    private var visible: ArraySlice<SessionSummary> { rows.prefix(loadedQuery == query ? limit : 0) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing:6) {
                Spacer(minLength:78)
                InputView.iconButton(systemName:"square.and.pencil",help:"New task") {
                    coordinator.openInputWindow()
                }.disabled(state.current?.isRecording == true)
                InputView.iconButton(systemName:"sidebar.left",help:"Toggle sidebar") {
                    coordinator.inputController.toggleSidebar()
                }
            }.frame(height: InputView.toolbarHeight).padding(.horizontal,12)
                .padding(.top,state.current?.toolbarInset ?? 3).padding(.bottom,compact ? 9 : 13)
            Button {
                selection?.cancel()
                pendingID = nil
                focused = false
                state.scheduled.toggle()
            } label: {
                HStack(spacing:8) {
                    Image(systemName:"clock").frame(width:16)
                    Text("Scheduled").fontWeight(.medium)
                    Spacer()
                }.padding(.horizontal,8).frame(height:30)
                    .background(state.scheduled ? Color.accentColor.opacity(0.15) : Color.clear,in:.rect(cornerRadius:7))
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).padding(.horizontal,10).padding(.bottom,7)
                .accessibilityAddTraits(state.scheduled ? .isSelected : [])
                .disabled(state.current?.isRecording == true || choosing)
            HStack(spacing:6) {
                HStack(spacing:5) {
                    Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search chats",text:$query).textFieldStyle(.plain).focused($focused)
                        .onSubmit {
                            if loadedQuery == query {
                                if let id = firstMatch { select(id) }
                            } else { submittedQuery = query; submissions += 1 }
                        }
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName:"xmark.circle.fill") }.buttonStyle(.plain)
                    }
                }.padding(6).background(palette.control,in:.rect(cornerRadius:8))
                    .overlay(RoundedRectangle(cornerRadius:8).stroke(focused ? Color.accentColor : .clear,lineWidth:1))

                if choosing {
                    Button("Done") { choosing = false; marked.removeAll() }.buttonStyle(.borderless)
                } else {
                    Menu {
                        Button("Select") { choosing = true; marked.removeAll() }.disabled(!removing.isEmpty)
                        Divider()
                        Picker("Group by",selection:$agents) {
                            Text("Agent").tag(true)
                            Text("Date").tag(false)
                        }
                    } label: { Image(systemName:"line.3.horizontal.decrease.circle") }
                    .menuStyle(.borderlessButton).fixedSize().menuIndicator(.hidden).help("Group by")
                }
            }.padding(.horizontal,10).padding(.bottom,4)
            // Native single selection keeps arrows, type selection, and scrolling
            // in the sidebar even while a large transcript is being decoded.
            List(selection: Binding<UUID?>(
                get: { pendingID ?? state.selected },
                set: { if let id = $0, !choosing { select(id) } }
            )) {
                let live = liveMatches
                if !live.isEmpty {
                    liveGroup("Needs approval", live.filter(\.awaitingApproval))
                    liveGroup("In progress", live.filter { !$0.awaitingApproval && $0.executing })
                    liveGroup("Temporary chats", live.filter(\.listedTemporary).sorted { $0.temporaryLastUse > $1.temporaryLastUse })
                    liveGroup("Drafts", live.filter { !$0.executing && !$0.awaitingApproval && !$0.session.temporary })
                }
                let active = Set(live.lazy.map { $0.session.chat.id })
                let groups = Dictionary(grouping:visible.filter { !active.contains($0.id) && !removing.contains($0.id) },by:group)
                ForEach(orderedGroups(groups),id:\.self) { key in
                    Section(isExpanded:expanded(key)) {
                        ForEach(groups[key] ?? []) { row in item(row) }
                    } header: { sectionHeading(Text(verbatim:key)) }
                }
                if loadedQuery == query && rows.count > limit {
                    Button("Load more chats") { limit += 30 }.buttonStyle(.link).selectionDisabled()
                } else if loadedQuery == query && rows.isEmpty && live.isEmpty {
                    Text(query.isEmpty ? "No history yet" : "No matching chats").foregroundStyle(.secondary)
                }
            }.listStyle(.sidebar).scrollContentBackground(.hidden)
                .activateHistoryOnClick()
                .environment(\.defaultMinListRowHeight,compact ? 25 : 31)
                .contextMenu(forSelectionType: UUID.self) { ids in
                    if let vm = coordinator.liveSessions.first(where:{ ids.contains($0.session.chat.id) && $0.listedTemporary }) {
                        temporaryActions(vm)
                    } else if let row = visible.first(where:{ ids.contains($0.id) }) { actions(row) }
                } primaryAction: { ids in
                    guard !choosing, let row = visible.first(where:{ ids.contains($0.id) }) else { return }
                    title = row.title
                    rename = row.id
                }
            if !removing.isEmpty {
                HStack {
                    Text("Deleting \(removing.count) chats")
                    Spacer()
                    Button("Undo") { coordinator.undoHistoryDeletion() }
                }.padding(.horizontal,12)
            } else if choosing {
                Button("Delete selected (\(marked.count))",role:.destructive) { stageDelete(marked) }
                    .disabled(marked.isEmpty)
            }
            Button { SettingsNavigator.shared.show(nil,using:settings) } label: {
                Label("Settings…",systemImage:"gearshape").frame(maxWidth:.infinity,alignment:.leading)
            }.buttonStyle(.plain).padding(.horizontal,14).padding(.vertical,compact ? 9 : 14)
        }
        .background {
            if palette == .mist {
                RicherSurface(tint:palette.sidebar,override:0.42).ignoresSafeArea()
            } else { palette.navigation }
        }
        .overlay(alignment:.trailing) {
            palette.rule.frame(width:1 / displayScale).allowsHitTesting(false)
        }.richerTheme(palette,accent:accent,interface:interface)
        .transformEnvironment(\.colorScheme) { if palette == .graphite { $0 = .dark } }
        .onChange(of: coordinator.deletionError, initial: true) { _, error in
            if let error { failure = error; coordinator.deletionError = nil }
        }
        .task(id:state.searchRequest) {
            guard state.searchRequest > 0 else { return }
            // Let the window finish activating before transferring focus from
            // the composer, including when the palette opened in a panel.
            await Task.yield()
            guard !Task.isCancelled else { return }
            query = state.searchText
            state.searchText = ""
            state.searchRequest = 0
            focused = true
        }
        .onDisappear { selection?.cancel(); pendingID = nil }
        .onChange(of:query) { _,new in
            selection?.cancel(); pendingID = nil
            limit = 30
            if submittedQuery != new { submittedQuery = nil }
        }
        .onReceive(NotificationCenter.default.publisher(for:HistoryWriter.changed)) { _ in revision += 1 }
        .task(priority:.utility) {
            do { if try await SessionSummary.migrate(context.container) { revision += 1 } }
            catch is CancellationError {} catch { failure = error.localizedDescription }
        }
        .task(id:Load(query:query,limit:limit,revision:revision,submissions:submissions)) { [query] in
            do {
                // Return commits a search immediately, even during the typing debounce.
                if !query.isEmpty && submittedQuery != query && loadedQuery != query {
                    try await Task.sleep(for:.milliseconds(180))
                }
                try Task.checkCancellation()
                // Keep the extra row as a boundary check for an intervening edit.
                let expected = limit + 1
                let generation = revision
                let offset = loadedQuery == query && loadedRevision == generation && rows.count < expected
                    ? max(0,rows.count - 1) : 0
                var result = try await SessionSummary.page(context.container,query:query,limit:expected-offset,offset:offset)
                try Task.checkCancellation()
                if offset > 0 && result.first?.id != rows.last?.id {
                    result = try await SessionSummary.page(context.container,query:query,limit:expected)
                    try Task.checkCancellation()
                    rows = result
                } else if offset > 0 {
                    rows.replaceSubrange(offset...,with:result)
                } else { rows = result }
                loadedRevision = generation
                loadedQuery = query
                if submittedQuery == query {
                    submittedQuery = nil
                    if focused, let id = firstMatch { select(id) }
                }
            } catch is CancellationError {} catch { failure = error.localizedDescription }
        }
        .confirmationDialog("Discard selected temporary chats?",isPresented:Binding(
            get:{ !discarding.isEmpty },set:{ if !$0 { discarding = [] } }),titleVisibility:.visible,presenting:discarding) { ids in
            Button("Discard",role:.destructive) { coordinator.discardTemporary(ids) }
            Button("Cancel",role:.cancel) {}
        } message: { ids in
            Text("This will remove \(ids.count) temporary chats and their drafts. This cannot be undone.")
        }
        .alert("Rename chat",isPresented:Binding(get:{ rename != nil },set:{ if !$0 { rename = nil } })) {
            TextField("Title",text:$title)
            Button("Save") {
                if let rename { edit(rename) { row in
                    let text = title.trimmingCharacters(in:.whitespacesAndNewlines)
                    row.customTitle = text.isEmpty ? nil : String(text.prefix(150))
                    row.updateSummary(try row.conversation(includeImages:false))
                } }
            }
            Button("Cancel",role:.cancel) {}
        }
        .alert("History",isPresented:Binding(get:{ failure != nil },set:{ _ in failure = nil })) {
            Button("OK") { failure = nil }
        } message: { Text(failure ?? "") }
    }

    @ViewBuilder private func temporaryActions(_ vm:InputViewModel) -> some View {
        let id = vm.session.chat.id
        Button("Save chat") {
            Task { @MainActor in
                guard vm.session.chat.id == id, vm.listedTemporary else { return }
                await vm.session.saveTemporary(in:context)
                if vm.session.temporary && vm.session.chat.id == id {
                    failure = vm.session.error ?? String(localized:"Could not save chat.")
                }
            }
        }.disabled(vm.session.savingTemporary || vm.session.chat.turns.isEmpty || vm.session.chat.provider == nil)
        Divider()
        Button("Discard temporary chat",role:.destructive) { discarding = [id] }
            .disabled(!vm.canDiscardTemporary)
        let clearable = coordinator.liveSessions.filter { $0.listedTemporary && $0.canDiscardTemporary }
        if clearable.count > 1 {
            Button("Clear temporary chats…",role:.destructive) {
                discarding = Set(clearable.map { $0.session.chat.id })
            }
        }
    }

    private func stageDelete(_ ids:Set<UUID>) {
        guard removing.isEmpty else { return }
        coordinator.stageHistoryDeletion(ids)
        choosing = false
        marked.removeAll()
    }

    @AppStorage("richer.history.collapsed") private var collapsedKeys = ""
    private var collapsed: Set<String> { Set(collapsedKeys.split(separator:"|").map(String.init)) }
    private func expanded(_ name: String) -> Binding<Bool> {
        Binding(get:{ !collapsed.contains(name) },set:{ var keys = collapsed
            if $0 { keys.remove(name) } else { keys.insert(name) }
            collapsedKeys = keys.sorted().joined(separator:"|") })
    }

    private func group(_ row: SessionSummary) -> String {
        if row.pinned { return String(localized:"Pinned") }
        if agents { return AgentEngine(rawValue:row.agent)?.title ?? "Richer" }
        if Calendar.current.isDateInToday(row.date) { return String(localized:"Today") }
        if Calendar.current.isDateInYesterday(row.date) { return String(localized:"Yesterday") }
        if let week = Calendar.current.date(byAdding:.day,value:-7,to:Calendar.current.startOfDay(for:Date())), row.date >= week {
            return String(localized:"Previous 7 days")
        }
        return row.date.formatted(.dateTime.year().month(.wide))
    }
    private func orderedGroups(_ groups: [String:[SessionSummary]]) -> [String] {
        groups.keys.sorted { (groups[$0]?.first?.pinnedAtOrDate ?? .distantPast) > (groups[$1]?.first?.pinnedAtOrDate ?? .distantPast) }
    }
    private func sectionHeading(_ title:Text) -> some View {
        title.font(interface.sectionTitle).foregroundStyle(palette.heading)
            .padding(.top,7).padding(.bottom,4).accessibilityAddTraits(.isHeader)
            .background(HistorySelectionStyle(native:contrast == .increased).allowsHitTesting(false))
    }

    @ViewBuilder private func liveGroup(_ title:LocalizedStringKey, _ chats:[InputViewModel]) -> some View {
        if !chats.isEmpty {
            Section {
                ForEach(chats,id:\.session.chat.id) { vm in
                    LiveChatLabel(vm:vm, savedTitle: rows.first { $0.id == vm.session.chat.id }?.title)
                        .frame(maxWidth:.infinity,minHeight:compact ? 25 : 31,alignment:.leading)
                        .contentShape(Rectangle())
                        .modifier(HistoryHighlight(selected:(pendingID ?? state.selected) == vm.session.chat.id))
                        .tag(vm.session.chat.id)
                }
            } header: { sectionHeading(Text(title)) }
        }
    }

    private func select(_ id: UUID) {
        state.scheduled = false
        selection?.cancel()
        pendingID = id
        selection = Task { @MainActor in
            defer { if !Task.isCancelled { pendingID = nil } }
            guard !Task.isCancelled else { return }
            do {
                try await coordinator.selectSession(id,context:context)
                if !Task.isCancelled, !query.isEmpty, let vm = coordinator.inputController.viewModel, vm.session.chat.id == id {
                    vm.session.requestFindFocus = false
                    vm.session.findQuery = query
                    vm.session.finding = true
                }
            }
            catch is CancellationError {} catch { failure = error.localizedDescription }
        }
    }
    private func edit(_ id: UUID, change:(HistoryEntry)throws -> Void) {
        do {
            guard let row = try context.fetch(FetchDescriptor<HistoryEntry>(predicate:#Predicate { $0.id == id })).first else { return }
            try change(row)
            try context.save()
            revision += 1
        } catch { failure = error.localizedDescription }
    }
    private func highlighted(_ title:String) -> AttributedString {
        var text = AttributedString(title)
        if !query.isEmpty, let match = text.range(of:query,options:[.caseInsensitive,.diacriticInsensitive]) {
            text[match].backgroundColor = .yellow.opacity(0.35)
        }
        return text
    }
    private func item(_ row: SessionSummary) -> some View {
        HStack {
            if choosing {
                Toggle("Select chat",isOn:Binding(get:{ marked.contains(row.id) },set:{ on in
                    if on { marked.insert(row.id) } else { marked.remove(row.id) }
                })).toggleStyle(.checkbox).labelsHidden()
            }
            VStack(alignment:.leading,spacing:2) {
                (query.isEmpty ? Text(verbatim:row.title) : Text(highlighted(row.title))).interfaceFont(.body).lineLimit(1)
                if !query.isEmpty, let snippet = row.snippet {
                    Text(highlighted(snippet)).interfaceFont(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }.frame(maxWidth:.infinity,alignment:.leading)
        }
        .frame(maxWidth:.infinity,minHeight:compact ? 25 : 31,alignment:.leading)
        .contentShape(Rectangle())
        .modifier(HistoryHighlight(selected:(pendingID ?? state.selected) == row.id))
        .tag(row.id)
        .help((AgentEngine(rawValue:row.agent)?.title ?? "Richer") + " · " + row.title)
    }

    @ViewBuilder private func actions(_ row: SessionSummary) -> some View {
        if coordinator.canReferenceChats {
            Button("Reference in new chat") {
                coordinator.openInputWindow()
                coordinator.inputController.viewModel?.addReference(row)
            }
        }
        Button("Rename chat") { title = row.title; rename = row.id }
        Button(row.pinned ? "Unpin" : "Pin") { edit(row.id) { $0.pinnedAt = row.pinned ? nil : Date() } }
        Button("New draft from last message") { edit(row.id) { coordinator.rerun(entry:$0) } }
        Button("Copy result") { edit(row.id) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString($0.resultText,forType:.string) } }
        Divider()
        Button("Delete",role:.destructive) { stageDelete([row.id]) }.disabled(!removing.isEmpty)
    }
}

private extension View {
    @ViewBuilder func activateHistoryOnClick() -> some View {
        if #available(macOS 15, *) { allowsWindowActivationEvents(true) }
        else { self }
    }
}

// Keep AppKit's selection, focus, type-ahead and scrolling. Only replace the
// selection fill, and only in this list. High contrast uses native highlighting.
private struct HistorySelectionStyle: NSViewRepresentable {
    var native: Bool
    final class Anchor: NSView {
        var native = false
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }
        func apply() {
            var parent = superview
            while let view = parent {
                if let table = view as? NSTableView {
                    let style: NSTableView.SelectionHighlightStyle = native ? .regular : .none
                    if table.selectionHighlightStyle != style { table.selectionHighlightStyle = style }
                    return
                }
                parent = view.superview
            }
        }
    }
    func makeNSView(context:Context) -> Anchor { Anchor() }
    func updateNSView(_ view:Anchor,context:Context) {
        view.native = native
        view.apply()
    }
}

private struct HistoryHighlight: ViewModifier {
    @Environment(\.richerPalette) private var palette
    let selected: Bool
    @Environment(\.richerInk) private var ink
    @Environment(\.controlActiveState) private var active
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var over = false
    @ViewBuilder func body(content:Content) -> some View {
        if contrast == .increased {
            content
        } else {
            let fill = active == .inactive ? ink.opacity(0.09) :
                (palette == .porcelain || palette == .mist ? palette.editor : Color.accentColor.opacity(0.16))
            content.foregroundStyle(ink)
                .background {
                    RoundedRectangle(cornerRadius:8,style:.continuous)
                        .fill(selected ? fill : ink.opacity(over ? 0.05 : 0))
                        .overlay(alignment:.leading) {
                            if selected && palette == .graphite {
                                Capsule().fill(Color.accentColor).frame(width:3).padding(.vertical,4)
                            }
                        }
                        .padding(.horizontal,-5).padding(.vertical,-3)
                        .allowsHitTesting(false)
                }
                .onHover { over = $0 }
        }
    }
}

private struct LiveChatLabel: View {
    let vm: InputViewModel

    let savedTitle: String?

    var title: String {
        if let savedTitle { return savedTitle }
        let session = vm.session
        let first = session.chat.turns.first ?? session.chat.pending
        return HistoryEntry.initialTitle(first, original:vm.inputText,
            fallback:session.requestMaterials.items.first?.name ?? String(localized:"Draft"))
    }

    var body: some View {
        Label(title, systemImage:vm.awaitingApproval ? "hand.raised" : vm.executing ? "ellipsis.circle" : vm.session.temporary ? "eye.slash" : "pencil")
            .lineLimit(1).frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
    }
}

private extension SessionSummary {
    var pinnedAtOrDate: Date { pinned ? .distantFuture : date }
}

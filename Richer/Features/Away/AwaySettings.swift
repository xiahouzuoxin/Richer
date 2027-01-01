import SwiftUI

struct MessagingSettings:View {
    let bot:TelegramService
    @State private var token = ""
    @State private var disconnect = false
    @AppStorage("tg.enabled") private var enabled = false

    private func deliveryRow(_ source:LocalizedStringKey, _ approval:LocalizedStringKey, _ result:LocalizedStringKey) -> some View {
        GridRow {
            Text(source)
            Text(approval)
            Text(result)
        }
    }

    var body:some View {
        Form {
            Section {
                HStack(spacing:10) {
                    Image(systemName:"paperplane.fill").foregroundStyle(.white)
                        .frame(width:30,height:30).background(.blue,in:Circle())
                    VStack(alignment:.leading,spacing:2) {
                        Text("Telegram").fontWeight(.semibold)
                        HStack(spacing:5) {
                            Circle().fill(bot.status == "Connected" ? Color.green : .secondary).frame(width:6,height:6)
                            Text(LocalizedStringKey(bot.status))
                            if let user = bot.recipient { Text("· " + String(user)) }
                        }.font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if enabled {
                        if bot.canRetry {
                            Button("Retry now") { bot.retryNow() }
                        }
                        if bot.recipient != nil && !bot.needsCredential {
                            Button("Send test") { bot.test() }
                        }
                        Menu {
                            Button("Disconnect and forget token",role:.destructive) { disconnect = true }
                        } label: { Image(systemName:"ellipsis.circle") }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Manage bot")
                    } else {
                        Link("Create bot",destination:URL(string:"https://t.me/BotFather")!)
                    }
                }
                if bot.deliveryFailed {
                    Label("Delivery failed. Check the bot and send a test.",systemImage:"exclamationmark.triangle")
                        .foregroundStyle(.orange).font(.caption)
                }
                if bot.status != "Connected", let contact = bot.lastContact {
                    HStack { Text("Last connected"); Spacer(); Text(contact,style:.time) }.font(.caption)
                }
                if bot.needsCredential || !enabled {
                    if bot.needsCredential {
                        Button("Retry Keychain access") { bot.start() }
                        Text("Pairing again keeps the previous Keychain item and resets remote access.").font(.caption)
                    }
                    HStack {
                        SecureField("Bot token",text:$token)
                        Button(bot.needsCredential ? "Save and pair again" : "Connect") {
                            bot.connect(token)
                            token = ""
                        }.disabled(token.isEmpty)
                    }
                } else if let user = bot.candidate {
                    HStack {
                        Text("Pair with " + String(user) + "?")
                        Spacer()
                        Button("Reject") { bot.pair() }
                        Button("Confirm") { bot.confirm() }
                    }
                } else if bot.recipient == nil {
                    HStack {
                        Text("Send this code privately to your bot within five minutes.")
                        Spacer()
                        Text(bot.code).font(.headline.monospacedDigit()).textSelection(.enabled)
                        Button("New code") { bot.pair() }
                    }
                }
            } header: { Text("Channels") } footer: {
                Text("Allow this account to submit tasks, read and continue saved chats, stop tasks, and see and approve tool requests. Temporary chats are excluded.")
            }
            Section("Telegram notifications") {
                Grid(alignment:.leading, horizontalSpacing:20, verticalSpacing:9) {
                    GridRow {
                        Text("Task source").frame(maxWidth:.infinity, alignment:.leading)
                        Text("Approval requests").frame(maxWidth:.infinity, alignment:.leading)
                        Text("Task results")
                    }.fontWeight(.medium).foregroundStyle(.secondary)
                    Divider().gridCellUnsizedAxes(.horizontal)
                    deliveryRow("Mac chat", "If pending after 30s", "Not sent")
                    deliveryRow("Telegram task", "Immediately", "On completion")
                    deliveryRow("Schedule · Telegram on", "Immediately", "On completion")
                    deliveryRow("Schedule · Telegram off", "Not sent", "Not sent")
                    deliveryRow("Temporary chat", "Not sent", "Not sent")
                }.font(.callout).padding(.vertical, 4)
            }
        }.formStyle(.grouped)
        .confirmationDialog("Disconnect Telegram and forget this token?",isPresented:$disconnect) {
            Button("Disconnect",role:.destructive) { bot.disconnect() }
        }
    }
}

extension Schedule {
    static func command(_ text:String) -> String? {
        guard text.first == "/" else { return nil }
        let command = text.prefix(while:{ !$0.isWhitespace })
        guard command.lowercased() == "/schedule" else { return nil }
        return text.dropFirst(command.count).trimmingCharacters(in:.whitespacesAndNewlines)
    }

    var displayName:String {
        if let name = title?.trimmingCharacters(in:.whitespacesAndNewlines), !name.isEmpty { return name }
        return prompt
    }
    var cadence:String {
        let time = start.formatted(date:.omitted,time:.shortened)
        switch rule {
        case .once: return String(localized:"Once")
        case .daily: return String(localized:"Daily at \(time)")
        case .weekdays: return String(localized:"Weekdays at \(time)")
        case .weekly: return start.formatted(.dateTime.weekday(.wide)) + " · " + time
        case .custom:
            let names = Calendar.current.shortWeekdaySymbols
            return days.sorted().compactMap { names.indices.contains($0-1) ? names[$0-1] : nil }.joined(separator:", ") + " · " + time
        case .interval: return String(localized:"Every \(minutes) min")
        }
    }
    var busy:Bool { status == "Running" || status == "Queued" }
    var finishedOnce:Bool { rule == .once && !enabled && !busy && (status == "Completed" || status == "Completed · Delivery failed") && start <= .now }
    var issueLabel:String? {
        guard !busy, !status.isEmpty, status != "Completed" else { return nil }
        return String(localized:String.LocalizationValue(status))
    }
    var nextLabel:String {
        if busy { return String(localized:String.LocalizationValue(status)) }
        guard enabled, let next else {
            if rule == .once && start <= .now && !status.isEmpty { return String(localized:String.LocalizationValue(status)) }
            return String(localized:"Paused")
        }
        let time = next.formatted(date:.omitted,time:.shortened)
        if Calendar.current.isDateInToday(next) { return String(localized:"Today at \(time)") }
        if Calendar.current.isDateInTomorrow(next) { return String(localized:"Tomorrow at \(time)") }
        return next.formatted(date:.abbreviated,time:.shortened)
    }
}

struct ScheduledTasks:View {
    let owner:Coordinator
    @State private var editing:Schedule?
    @State private var removing:Schedule?
    @State private var query = ""
    @State private var filter = Filter.all
    @AppStorage(RicherPalette.key) private var palette = RicherPalette.porcelain
    private enum Filter:String, CaseIterable {
        case all = "All", active = "Active", paused = "Paused", completed = "Completed", issues = "Needs attention"
        func matches(_ job:Schedule) -> Bool {
            switch self {
            case .all: return true
            case .active: return job.enabled || job.busy
            case .issues: return job.issueLabel != nil
            case .paused: return !job.enabled && !job.busy && !job.finishedOnce && !(job.rule == .once && job.issueLabel != nil)
            case .completed: return job.finishedOnce
            }
        }
    }

    private var visible:[Schedule] {
        let search = query.trimmingCharacters(in:.whitespacesAndNewlines)
        return owner.schedules.items.filter { job in
            filter.matches(job) && (search.isEmpty || job.displayName.localizedStandardContains(search) || job.prompt.localizedStandardContains(search) ||
                job.cadence.localizedStandardContains(search))
        }.sorted { ($0.next ?? .distantFuture) < ($1.next ?? .distantFuture) }
    }

    private var header:some View {
        HStack(spacing:12) {
            Button { owner.inputController.browser.scheduled = false } label: {
                Image(systemName:"chevron.left")
            }.buttonStyle(.plain).help("Back to chat")
            Text("Scheduled").font(.title2.weight(.semibold))
            Spacer(minLength:0)
            Menu {
                Picker("Filter",selection:$filter) {
                    ForEach(Filter.allCases,id:\.self) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
                }.pickerStyle(.inline)
            } label: {
                Image(systemName:filter == .all ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
                    .foregroundStyle(filter == .all ? Color.secondary : .accentColor)
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Filter schedules")
            HStack(spacing:6) {
                Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                TextField("Search",text:$query).textFieldStyle(.plain)
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName:"xmark.circle.fill") }.buttonStyle(.plain)
                }
            }.padding(.horizontal,10).frame(minWidth:75,maxWidth:208,minHeight:29)
                .overlay(Capsule().stroke(Color.secondary.opacity(0.28)))
            Button { editing = Schedule(telegram:owner.telegram.defaultScheduleDelivery) } label: {
                Label("Add",systemImage:"plus").fixedSize().foregroundStyle(palette.editor)
                    .padding(.horizontal,13).frame(height:30).background(Color.primary,in:Capsule())
            }.buttonStyle(.plain)
        }
    }

    private func actions(_ item:Schedule) -> some View {
        Group {
            Button("Edit…") { editing = item }.disabled(item.busy)
            if item.status == "Completed · Delivery failed", item.failedTurnID != nil,
               item.telegram, item.recipient == owner.telegram.recipient {
                Button("Resend saved text") { Task { await owner.telegram.resend(item) } }
                    .disabled(owner.telegram.resending.contains(item.id))
            }
            Button("Run now") { owner.schedules.run(item.id) }.disabled(item.busy)
            if !item.busy {
                Button(item.enabled ? "Pause" : item.rule == .once && item.start <= .now ? "Reschedule…" : "Resume") {
                    var copy = item
                    copy.enabled.toggle()
                    copy.next = copy.enabled ? copy.nextDate(after:.now) : nil
                    if copy.enabled && copy.next == nil { editing = copy }
                    else { owner.schedules.update(copy) }
                }
            }
            if let log = item.history.first {
                Button("Run history") {
                    owner.inputController.browser.scheduled = false
                    owner.returnToChat(log.id)
                }
            }
            if item.history.count > 1 {
                Menu("History") {
                    ForEach(item.history.dropFirst()) { run in
                        Button(run.date.formatted()) {
                            owner.inputController.browser.scheduled = false
                            owner.returnToChat(run.id)
                        }
                    }
                }
            }
            Divider()
            Button("Delete",role:.destructive) { removing = item }
        }
    }

    private func row(_ job:Schedule,width:CGFloat) -> some View {
        HStack(spacing:0) {
            HStack(spacing:6) {
                if job.telegram { Image(systemName:"paperplane.fill").font(.caption).foregroundStyle(.secondary) }
                VStack(alignment:.leading,spacing:3) {
                    Text(verbatim:job.displayName).lineLimit(1).help(job.prompt)
                    if let issue = job.issueLabel {
                        Label(issue,systemImage:"exclamationmark.triangle")
                            .font(.caption).foregroundStyle(.orange).lineLimit(1).help(issue)
                    }
                }
            }.padding(.trailing,12).frame(width:width * 0.45,alignment:.leading)
            Text(job.nextLabel).foregroundStyle(.secondary).lineLimit(2)
                .padding(.trailing,10).frame(width:width * 0.28,alignment:.leading)
            Text(job.cadence).foregroundStyle(.secondary).lineLimit(2).help(job.cadence)
                .frame(maxWidth:.infinity,alignment:.leading)
        }.frame(minHeight:52).contentShape(Rectangle()).onTapGesture { if !job.busy { editing = job } }
        .contextMenu { actions(job) }
    }

    var body:some View {
        VStack(spacing:0) {
            HStack(spacing:8) {
                if let vm = owner.inputController.viewModel, vm.sidebarHidden {
                    SidebarToggle(model:vm)
                        .padding(.leading,InputView.trafficLightClearance)
                }
                header.disabled(owner.schedules.needsRecovery)
            }.padding(.bottom,22)
            if owner.schedules.needsRecovery {
                Label("Cannot read schedules. Existing data is protected.",systemImage:"exclamationmark.triangle")
                if owner.schedules.recoveryAvailable {
                    Button("Restore backup with all tasks paused") { owner.schedules.recover() }
                }
            } else {
                GeometryReader { geo in
                    let width = max(0,geo.size.width - 30)
                    let jobs = visible
                    VStack(alignment:.leading,spacing:0) {
                        HStack(spacing:0) {
                            Text("Task").frame(width:width * 0.45,alignment:.leading)
                            Text("Next run").frame(width:width * 0.28,alignment:.leading)
                            Text("Scheduled")
                        }.font(.callout).foregroundStyle(.secondary).padding(.bottom,10)
                        Divider()
                        if jobs.isEmpty {
                            if owner.schedules.items.isEmpty {
                                ContentUnavailableView("No scheduled tasks",systemImage:"clock",
                                    description:Text("Click Add or type /schedule in a chat."))
                            } else { ContentUnavailableView("No matching tasks",systemImage:"magnifyingglass") }
                        } else {
                            ScrollView {
                                LazyVStack(spacing:0) {
                                    ForEach(jobs) { job in
                                        HStack(spacing:0) {
                                            row(job,width:width)
                                            Menu { actions(job) } label: { Image(systemName:"ellipsis") }
                                                .menuStyle(.borderlessButton).menuIndicator(.hidden)
                                                .frame(width:30).help("Task actions")
                                        }
                                        palette.rule.frame(height:1)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }.padding(.horizontal,22).padding(.top,16 + (owner.inputController.viewModel?.toolbarInset ?? 0))
        .frame(maxWidth:.infinity,maxHeight:.infinity).background(palette.editor)
        .sheet(item:$editing) { job in ScheduleEditor(owner:owner,item:job) }
        .confirmationDialog("Delete schedule?",isPresented:Binding(get:{ removing != nil },set:{ if !$0 { removing = nil } }),presenting:removing) { job in
            Button("Delete",role:.destructive) { owner.schedules.update(job,delete:true) }
        }
    }
}

struct ScheduleEditor:View {
    let owner:Coordinator
    @State var item:Schedule
    var interpret = false
    var onSave: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var parsing = false
    @State private var issue = ""
    private var model:ProviderConfig? { owner.providerStore.awayModel(item.agent) }
    var body:some View {
        VStack {
            Form {
                Section("Task") {
                    TextField("Name (optional)",text:Binding(get:{ item.title ?? "" },set:{ item.title = $0 }))
                    TextField("Request",text:$item.prompt,axis:.vertical).lineLimit(2...5)
                    Text("Runs share a saved chat. Each run uses only this request. Keep Richer open and your Mac awake.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Interpret timing with Richer") { parsing = true }
                        .disabled(parsing || item.prompt.isEmpty || owner.providerStore.activeProvider == nil)
                    if item.agent != "richer" {
                        Text("Timing is interpreted by the Richer provider. The selected CLI uses its own permissions.")
                            .foregroundStyle(.secondary)
                    }
                    if !issue.isEmpty { Text(issue).foregroundStyle(.red) }
                    Picker("Agent",selection:$item.agent) {
                        ForEach(AgentEngine.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    Text(model?.destination ?? "Choose a Richer model first.").foregroundStyle(.secondary)
                }
                Section("When") {
                    Picker("Repeat",selection:$item.rule) {
                        ForEach(Schedule.Rule.allCases,id:\.self) { Text(LocalizedStringKey($0.rawValue.capitalized)).tag($0) }
                    }
                    DatePicker("Start",selection:$item.start,displayedComponents:[.date,.hourAndMinute])
                    if item.rule == .interval {
                        Stepper("Every \(item.minutes) minutes",value:$item.minutes,in:15...10080,step:15)
                    }
                    if item.rule == .custom {
                        HStack {
                            ForEach(1...7,id:\.self) { day in
                                Toggle(Calendar.current.shortWeekdaySymbols[day-1],isOn:Binding(
                                    get:{ item.days.contains(day) },
                                    set:{ if $0 { item.days.insert(day) } else { item.days.remove(day) } }))
                                .toggleStyle(.button)
                            }
                        }
                    }
                    Toggle(isOn:$item.catchUp) {
                        VStack(alignment:.leading,spacing:2) {
                            Text("Run once if missed")
                            if item.rule != .once {
                                Text("Recurring tasks only catch up within 1 hour.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Toggle("Send results to Telegram",isOn:$item.telegram)
                    if item.telegram && owner.telegram.recipient == nil { Text("Pair Telegram first.") }
                }
            }.formStyle(.grouped).disabled(parsing)
            HStack {
                Text(item.nextDate(after:.now)?.formatted() ?? String(localized:"Choose a future time"))
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                if owner.schedules.needsRecovery { Text("Restore schedules first.") }
                Button("Save and enable") {
                    guard let model, let date = item.nextDate(after:.now) else { return }
                    item.next = date
                    item.enabled = true
                    item.destination = model.scheduleKey
                    item.recipient = item.telegram ? owner.telegram.recipient : nil
                    if let previous = owner.schedules.items.first(where:{ $0.id == item.id }) {
                        item.history = previous.history
                        item.status = previous.busy ? previous.status : ""
                    }
                    owner.schedules.update(item)
                    onSave?()
                    dismiss()
                }.disabled(owner.schedules.needsRecovery || parsing || item.prompt.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty ||
                    item.prompt.hasPrefix("/schedule ") || model == nil || item.nextDate(after:.now) == nil ||
                    (item.telegram && owner.telegram.recipient == nil))
            }.padding()
        }.frame(width:560,height:540)
        .onAppear { if interpret { parsing = true } }
        .task(id:parsing) {
            guard parsing else { return }
            defer { parsing = false }
            do {
                var draft = try await Schedule.parse(item.prompt,store:owner.providerStore)
                try Task.checkCancellation()
                draft.id = item.id
                draft.title = item.title
                draft.history = item.history
                draft.telegram = item.telegram
                draft.agent = item.agent
                item = draft
                issue = ""
            } catch { issue = "Could not interpret timing. Edit the task and time manually." }
        }
    }
}

// Resolve against live state, never an ID or URL generated in answer text.
struct ScheduleReceipt: View {
    @Environment(InputViewModel.self) private var vm
    let records:[ChatSession.ToolRecord]

    static func matches(_ record:ChatSession.ToolRecord) -> Bool {
        record.status == "completed" && (record.scheduleID != nil ||
            ["Richer · schedule_create","Richer · schedule_update","Richer · schedule_run"].contains(record.name))
    }

    var body:some View {
        if let owner = vm.pluginHost {
            let jobs = owner.schedules.items
            let links = records.filter(Self.matches)
            let ids = links.compactMap(\.scheduleID)
            ForEach(ids.enumerated().filter { ids.firstIndex(of:$0.element) == $0.offset }.map(\.element),id:\.self) { id in
                if let job = jobs.first(where:{ $0.id == id }) {
                    VStack(alignment:.leading,spacing:5) {
                        Button {
                            guard let latest = owner.schedules.items.first(where:{ $0.id == id }), !latest.busy else { return }
                            vm.requestedSchedule = latest
                        } label: {
                            HStack(spacing:11) {
                                Image(systemName:"calendar.badge.clock").font(.title2).foregroundStyle(.tint)
                                VStack(alignment:.leading,spacing:3) {
                                    Text(verbatim:job.displayName).fontWeight(.medium).lineLimit(1)
                                    Text(verbatim:job.cadence + " · " + job.nextLabel)
                                        .interfaceFont(.callout).foregroundStyle(.secondary).lineLimit(2)
                                }
                                Spacer(minLength:4)
                                if job.telegram { Image(systemName:"paperplane").foregroundStyle(.secondary) }
                                Label("Edit…",systemImage:"pencil").foregroundStyle(.tint).fixedSize()
                            }.padding(12).frame(maxWidth:480)
                            .background(Color.accentColor.opacity(0.055),in:.rect(cornerRadius:12))
                            .overlay(RoundedRectangle(cornerRadius:12).stroke(Color.accentColor.opacity(0.2)))
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain).disabled(job.busy)
                        if let log = job.history.first {
                            Button {
                                owner.returnToChat(log.id)
                            } label: {
                                Label("Run history",systemImage:"clock.arrow.circlepath")
                            }.buttonStyle(.link).interfaceFont(.callout)
                        }
                    }
                } else {
                    Label("Schedule deleted",systemImage:"calendar.badge.minus").foregroundStyle(.secondary)
                }
            }
            // Pre-link versions stored only the action name. Don't guess which job was edited.
            if links.contains(where:{ $0.scheduleID == nil }) && !jobs.isEmpty {
                Menu {
                    ForEach(jobs) { job in
                        Button(String(job.displayName.prefix(55)) + " · " + job.cadence) {
                            vm.requestedSchedule = owner.schedules.items.first { $0.id == job.id && !$0.busy }
                        }.disabled(job.busy)
                    }
                } label: {
                    Label("Edit scheduled task…",systemImage:"calendar.badge.clock")
                }.menuStyle(.borderlessButton).fixedSize()
            }
        }
    }
}

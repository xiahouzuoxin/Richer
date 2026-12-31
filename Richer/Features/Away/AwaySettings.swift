import SwiftUI

struct TelegramSettings: View {
    let bot:TelegramService
    @State private var token = ""
    @AppStorage("tg.remote") private var remote = false
    @AppStorage("tg.approve") private var approve = false
    @AppStorage("tg.mode") private var mode = 0
    @AppStorage("tg.enabled") private var enabled = false

    var body:some View {
        Form {
            Section("Telegram bot") {
                Text(bot.status)
                if bot.needsCredential {
                    Button("Retry Keychain access") { bot.start() }
                    Text("Or enter the bot token again. This keeps the old Keychain item and requires a new pairing. Remote control will be off until you enable it.")
                    SecureField("Bot token",text:$token)
                    Button("Save and pair again") { bot.connect(token); token = "" }.disabled(token.isEmpty)
                } else if !enabled {
                    Link("Create a dedicated bot with BotFather",destination:URL(string:"https://t.me/BotFather")!)
                    SecureField("Bot token",text:$token)
                    Button("Connect") { bot.connect(token); token = "" }.disabled(token.isEmpty)
                } else {
                    if let user = bot.recipient {
                        Text("Paired user · " + String(user))
                        Button("Send test message") { bot.test() }
                    } else if let user = bot.candidate {
                        Button("Confirm Telegram user " + String(user)) { bot.confirm() }
                        Button("Reject") { bot.pair() }
                    } else {
                        Text("Send this code in a private chat with your bot within five minutes.")
                        Text(bot.code).font(.title.monospacedDigit()).textSelection(.enabled)
                        Button("New code") { bot.pair() }
                    }
                    Button("Disconnect and forget token",role:.destructive) { bot.disconnect() }
                }
            }
            if bot.recipient != nil {
                Section("Access") {
                    Picker("Send results",selection:$mode) {
                        Text("Telegram and selected schedules").tag(0)
                        Text("Also background chats").tag(1)
                        Text("All saved chats").tag(2)
                    }
                    Toggle("Accept tasks from Telegram",isOn:$remote)
                    Toggle("Allow one-time approvals from Telegram",isOn:$approve)
                        .onChange(of:approve) { _,allowed in if !allowed { bot.revokeApprovals() } }
                    Text("Telegram receives results and, when approvals are enabled, tool details. Anyone controlling this account could run tools on your Mac. Use a private bot. Temporary chats stay local.")
                        .foregroundStyle(.secondary)
                }
            }
        }.formStyle(.grouped)
    }
}

struct ScheduleSettings:View {
    let owner:Coordinator
    let seed:String?
    @State private var editing:Schedule?
    @State private var removing:Schedule?
    var body:some View {
        Form {
            Section {
                Button("New schedule…") { editing = Schedule() }
                Text("Runs while Richer is open and Mac is awake. Each run starts a new saved chat. Times use the Mac’s local clock.")
                    .foregroundStyle(.secondary)
            }
            ForEach(owner.schedules.items) { item in
                Section {
                    Text(item.prompt).lineLimit(3)
                    Text(item.summary + " · " + item.status).foregroundStyle(.secondary)
                    HStack {
                        Button(item.enabled ? "Pause" : "Resume") {
                            var copy = item
                            copy.enabled.toggle()
                            copy.next = copy.enabled ? copy.nextDate(after:.now) : nil
                            if copy.enabled && copy.next == nil { editing = copy }
                            else { owner.schedules.update(copy) }
                        }
                        Button("Run now") { owner.schedules.run(item.id) }
                        Button("Edit") { editing = item }
                        if !item.history.isEmpty {
                            Menu("History") {
                                ForEach(item.history) { run in
                                    Button(run.date.formatted()) { owner.returnToChat(run.id) }
                                }
                            }.fixedSize()
                        }
                        Spacer()
                        Button("Delete",role:.destructive) { removing = item }
                    }
                }
            }
        }.formStyle(.grouped)
        .onAppear { if let seed { editing = Schedule(prompt:seed) } }
        .sheet(item:$editing) { item in ScheduleEditor(owner:owner,item:item) }
        .confirmationDialog("Delete schedule?",isPresented:Binding(get:{ removing != nil },set:{ if !$0 { removing = nil } }),presenting:removing) { job in
            Button("Delete",role:.destructive) { owner.schedules.update(job,delete:true) }
        }
    }
}

private struct ScheduleEditor:View {
    let owner:Coordinator
    @State var item:Schedule
    @Environment(\.dismiss) private var dismiss
    @State private var parsing = false
    @State private var issue = ""
    private var model:ProviderConfig? { owner.providerStore.awayModel(item.agent) }
    var body:some View {
        VStack {
            Form {
                Section("Task") {
                    TextField("Request",text:$item.prompt,axis:.vertical).lineLimit(2...5)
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
                        ForEach(Schedule.Rule.allCases,id:\.self) { Text($0.rawValue.capitalized).tag($0) }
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
                    Toggle("Catch up once (recurring runs within one hour)",isOn:$item.catchUp)
                    Toggle("Send results to Telegram",isOn:$item.telegram)
                    if item.telegram && owner.telegram.recipient == nil { Text("Pair Telegram first.") }
                }
            }.formStyle(.grouped).disabled(parsing)
            HStack {
                Text(item.nextDate(after:.now)?.formatted() ?? "Choose a future time")
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save and enable") {
                    guard let model, let date = item.nextDate(after:.now) else { return }
                    item.next = date
                    item.enabled = true
                    item.destination = model.scheduleKey
                    item.recipient = item.telegram ? owner.telegram.recipient : nil
                    owner.schedules.update(item)
                    dismiss()
                }.disabled(parsing || item.prompt.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty ||
                    item.prompt.hasPrefix("/schedule ") || model == nil || item.nextDate(after:.now) == nil ||
                    (item.telegram && owner.telegram.recipient == nil))
            }.padding()
        }.frame(width:570,height:540)
        .task(id:parsing) {
            guard parsing else { return }
            defer { parsing = false }
            do {
                var draft = try await Schedule.parse(item.prompt,store:owner.providerStore)
                draft.id = item.id
                draft.history = item.history
                draft.agent = item.agent
                item = draft
                issue = ""
            } catch { issue = "Could not interpret timing. Edit the task and time manually." }
        }
    }
}

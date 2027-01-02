import AppKit
import Observation

struct Schedule: Codable, Identifiable, Equatable {
    enum Rule: String, Codable, CaseIterable { case once, daily, weekdays, weekly, custom, interval }
    var id = UUID()
    var title:String?
    var prompt = ""
    var rule = Rule.daily
    var start = Date.now.addingTimeInterval(3600)
    var days: Set<Int> = [2,4,6]
    var minutes = 60
    var telegram = false
    var catchUp = true
    var previousResults:Int?
    var resultCount:Int { rule == .once ? 0 : min(10,max(0,previousResults ?? 0)) }
    var enabled = true
    var next: Date?
    var status = ""
    var failedTurnID:UUID?
    struct Run: Codable, Identifiable, Equatable {
        let id:UUID
        let date:Date
    }
    var history:[Run] = []
    var agent = "richer"
    var destination = ""
    var recipient: Int64?

    func nextDate(after now: Date, calendar: Calendar = .current) -> Date? {
        let anchor = calendar.dateInterval(of:.minute,for:start)?.start ?? start
        switch rule {
        case .once: return anchor > now ? anchor : nil
        case .interval:
            let step = Double(max(15,minutes)) * 60
            return anchor > now ? anchor : anchor.addingTimeInterval((floor(now.timeIntervalSince(anchor)/step)+1)*step)
        default:
            let time = calendar.dateComponents([.hour,.minute], from:anchor)
            let valid: Set<Int>
            switch rule {
            case .weekly: valid = [calendar.component(.weekday,from:anchor)]
            case .custom: valid = days
            case .weekdays: valid = Set(2...6)
            default: valid = Set(1...7)
            }
            var cursor = max(now,anchor.addingTimeInterval(-1))
            for _ in 0..<8 {
                guard let date = calendar.nextDate(after:cursor, matching:time, matchingPolicy:.nextTime,
                                                   repeatedTimePolicy:.first) else { return nil }
                if valid.contains(calendar.component(.weekday,from:date)) { return date }
                cursor = date
            }
            return nil
        }
    }

    mutating func claim(at now:Date) -> Bool {
        guard enabled, let due = next, due <= now else { return false }
        next = nextDate(after:now)
        enabled = next != nil
        let latest = rule == .once ? due : mostRecent(due,now)
        let delay = now.timeIntervalSince(latest)
        return delay < 60 || (catchUp && (rule == .once || delay <= 3600))
    }

    private func mostRecent(_ due:Date,_ now:Date) -> Date {
        // Only occurrences within the catch-up window can matter.
        let lower = now.addingTimeInterval(-3601)
        var last = due
        while let candidate = nextDate(after:max(lower,last)), candidate <= now, candidate > last { last = candidate }
        return last
    }
}

@Observable @MainActor final class ScheduleService {
    weak var owner: Coordinator?
    private let defaults: UserDefaults
    private let key = "richer.schedules.v1"
    private(set) var items: [Schedule]
    private(set) var needsRecovery = false
    @ObservationIgnored private var saved: [Schedule] = []
    private static func decode(_ raw:Data?) -> [Schedule]? {
        guard let raw, let plans = try? JSONDecoder().decode([Schedule].self,from:raw),
              Set(plans.map(\.id)).count == plans.count else { return nil }
        return plans
    }

    var recoveryAvailable:Bool {
        needsRecovery && Self.decode(defaults.data(forKey:key+".backup")) != nil
    }

    // Never execute a recovered job before its owner has reviewed it.
    func recover() {
        guard needsRecovery, var jobs = Self.decode(defaults.data(forKey:key+".backup")) else { return }
        for i in jobs.indices {
            jobs[i].enabled = false
            jobs[i].next = nil
            jobs[i].status = ""
        }
        defaults.set(defaults.data(forKey:key),forKey:key+".unreadable")
        items = jobs
        needsRecovery = false
        persist(force:true)
    }
    // Removing a schedule must not turn its retained runs into ordinary remote chats.
    private(set) var retiredLogs:Set<UUID>
    @ObservationIgnored private var timer: DispatchSourceTimer?
    @ObservationIgnored private var observers: [(NotificationCenter,NSObjectProtocol)] = []
    private var active: [UUID:UUID] = [:]
    private var waiting: [UUID] = []
    private var opening:UUID?
    init(_ owner:Coordinator, defaults:UserDefaults = .standard) {
        self.owner = owner
        self.defaults = defaults
        retiredLogs = Set((defaults.stringArray(forKey:"richer.retiredLogs") ?? []).compactMap(UUID.init(uuidString:)))
        let raw = defaults.data(forKey:key)
        let decoded = Self.decode(raw)
        items = decoded ?? []
        needsRecovery = defaults.object(forKey:key) != nil && decoded == nil
        saved = items
        if let raw, !needsRecovery, defaults.data(forKey:key+".backup") == nil {
            defaults.set(raw,forKey:key+".backup")
        }
        for i in items.indices where ["Running","Queued"].contains(items[i].status) { items[i].status = "Interrupted" }
    }

    func stop() {
        timer?.cancel()
        timer = nil
        for (center,token) in observers { center.removeObserver(token) }
        observers.removeAll()
    }

    func update(_ item:Schedule, delete:Bool = false) {
        guard !needsRecovery else { return }
        if delete, let old = items.first(where:{ $0.id == item.id }), !old.history.isEmpty {
            retiredLogs.formUnion(old.history.map(\.id))
            defaults.set(retiredLogs.map(\.uuidString),forKey:"richer.retiredLogs")
        }
        waiting.removeAll { $0 == item.id }
        items.removeAll { $0.id == item.id }
        if !delete { items.append(item) }
        persist()
        arm()
    }

    private func persist(force:Bool = false) {
        guard !needsRecovery, force || saved != items,
              let data = try? JSONEncoder().encode(items) else { return }
        // Mirror the current data only. Deleting a schedule removes its backup too.
        defaults.set(data,forKey:key+".backup")
        defaults.set(data,forKey:key)
        saved = items
    }

    func tick(clockChanged:Bool = false) {
        let now = Date()
        for i in items.indices where items[i].enabled {
            let id = items[i].id
            if let date = items[i].next, date <= now {
                let run = items[i].claim(at:now)
                if opening != id && active[id] == nil && !waiting.contains(id) {
                    if run { waiting.append(id); items[i].status = "Queued" }
                    else { items[i].status = "Skipped" }
                }
            } else if clockChanged { items[i].next = items[i].nextDate(after:now) }
        }
        persist()
        arm()
        drain()
    }

    private func arm() {
        timer?.cancel()
        timer = nil
        guard let next = items.filter({ $0.enabled }).compactMap({ $0.next }).min() else { stop(); return }
        if observers.isEmpty {
            func watch(_ center:NotificationCenter,_ name:Notification.Name, clock:Bool) {
                let token = center.addObserver(forName:name,object:nil,queue:.main) { [weak self] _ in
                    Task { @MainActor in self?.tick(clockChanged:clock) }
                }
                observers.append((center,token))
            }
            watch(NSWorkspace.shared.notificationCenter,NSWorkspace.didWakeNotification,clock:false)
            watch(.default,.NSSystemTimeZoneDidChange,clock:true)
            watch(.default,.NSSystemClockDidChange,clock:true)
        }
        let source = DispatchSource.makeTimerSource(queue:.main)
        source.schedule(wallDeadline:.now() + max(0,next.timeIntervalSinceNow),leeway:.seconds(1))
        source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.tick() } }
        timer = source
        source.activate()
    }

    func run(_ id:UUID) {
        guard opening != id, active[id] == nil, !waiting.contains(id) else { return }
        waiting.append(id)
        drain()
    }

    private func drain() {
        while opening == nil, active.isEmpty, !waiting.isEmpty, let owner {
            let id = waiting.removeFirst()
            guard let i = items.firstIndex(where:{ $0.id == id }) else { continue }
            items[i].status = "Running"
            persist()
            let job = items[i]
            guard let log = job.history.first?.id else {
                launch(job,owner,nil)
                continue
            }
            opening = id
            Task { @MainActor in
                defer { opening = nil; drain() }
                do {
                    let vm = try await owner.scheduleLog(log)
                    guard let current = items.first(where:{ $0.id == id }), current.status == "Running" else { return }
                    launch(current,owner,vm)
                } catch {
                    if let i = items.firstIndex(where:{ $0.id == id && $0.status == "Running" }) { items[i].status = error.localizedDescription; persist() }
                }
            }
        }
    }

    private func launch(_ job:Schedule,_ owner:Coordinator,_ vm:InputViewModel?) {
        guard let i = items.firstIndex(of:job) else { return }
        do {
            guard !job.telegram || (job.recipient != nil && job.recipient == owner.telegram.recipient)
            else { throw TaskIssue("Check Telegram pairing.") }
            let chat = try owner.runAway(job.prompt,continuing:vm,scheduledResults:job.resultCount,destination:job.destination,telegram:job.telegram,agent:job.agent)
            active[job.id] = chat
            // The first link is the stable log. Preserve distinct pre-upgrade runs.
            items[i].history = [Schedule.Run(id:chat,date:.now)] + job.history.filter { $0.id != chat }.prefix(19)
        } catch { items[i].status = error.localizedDescription }
        persist()
    }

    func deliveryFailed(_ run:Schedule.Run, turn:UUID?) {
        guard let i = items.firstIndex(where: { $0.history.first == run && $0.status == "Completed" }) else { return }
        items[i].failedTurnID = turn
        items[i].status = "Completed · Delivery failed"
        persist()
    }

    func resent(_ job:Schedule) {
        guard let i = items.firstIndex(of:job), job.failedTurnID != nil else { return }
        items[i].failedTurnID = nil
        items[i].status = "Completed"
        persist()
    }

    @discardableResult func finished(_ chat:UUID, success:Bool, failure:String? = nil) -> Schedule.Run? {
        guard let id = active.first(where:{ $0.value == chat })?.key else { return nil }
        active[id] = nil
        defer { Task { @MainActor in self.drain() } }
        if let i = items.firstIndex(where:{ $0.id == id }) {
            items[i].failedTurnID = nil
            items[i].status = success ? "Completed" : (failure.map { "Failed · " + $0 } ?? "Stopped")
            persist()
            return success ? items[i].history.first : nil
        }
        return nil
    }
}

extension ProviderStore {
    @MainActor func awayModel(_ agent:String) -> ProviderConfig? {
        guard let engine = AgentEngine(rawValue:agent) else { return nil }
        return engine == .richer ? activeProvider : configuration(engine)
    }
}

extension ProviderConfig {
    @MainActor var scheduleKey:String {
        HistoryWriter.destination(self).base64EncodedString() + "/" + defaultModel
    }
}

extension Schedule {
    @MainActor static func parse(_ text:String,store:ProviderStore) async throws -> Schedule {
        guard let model = store.activeProvider else { throw LLMError.noActiveProvider }
        let client = try store.makeClient(for:model)
        let formatter = localFormatter()
        let system = """
        Convert a schedule request into one JSON object. Local time now \(formatter.string(from:.now)).
        Fields: prompt (task only in original language, remove scheduling and delivery instructions),
        rule (once, daily, weekdays, weekly, custom or interval), start (first future local yyyy-MM-dd HH:mm),
        days (array of weekday numbers Sunday=1 through Saturday=7, for custom only),
        minutes (integer 15 to 10080 for interval only), telegram (boolean).
        previousResults (0 by default, 1–10 only when prior results are requested, e.g. 1 for progress,
        10 to avoid repeats). Keep the requested continuity in prompt.
        Return {} if missing task or timing. No code fences.
        """
        let request = LLMRequest(model:model.defaultModel,messages:[.init(role:.system,content:system),
            .init(role:.user,content:text)],temperature:0,maxTokens:1024)
        var json = ""
        for try await delta in client.stream(request) {
            try Task.checkCancellation()
            json += delta.text
            if json.utf8.count > 16384 { throw TaskIssue("Response too long.") }
        }
        struct Draft:Decodable {
            let prompt:String, rule:Rule, start:String
            let days:Set<Int>?
            let minutes:Int?
            let telegram:Bool?
            let previousResults:Int?
        }
        let draft = try JSONDecoder().decode(Draft.self,from:Data(json.utf8))
        guard let date = formatter.date(from:draft.start), date > .now,
              !draft.prompt.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
              draft.prompt.utf16.count < 3000, (15...10080).contains(draft.minutes ?? 60),
              draft.rule != .interval || draft.minutes != nil,
              draft.rule != .custom || (draft.days?.isEmpty == false && draft.days!.isSubset(of:1...7))
        else { throw TaskIssue("Check the schedule.") }
        var item = Schedule(prompt:draft.prompt,rule:draft.rule,start:date,days:draft.days ?? [],
                            minutes:draft.minutes ?? 60,telegram:draft.telegram ?? false)
        item.previousResults = draft.previousResults
        item.destination = model.scheduleKey
        item.next = item.nextDate(after:.now)
        return item
    }

    var summary:String {
        let extra = rule == .interval ? " · \(minutes) min" : rule == .custom ? " · \(days.sorted().map { Calendar.current.shortWeekdaySymbols[$0-1] }.joined(separator:", "))" : ""
        return rule.rawValue + extra + " · " + (next?.formatted() ?? "Off")
    }
}

// Exposed by the built-in Richer connection only. No second model call for timing.
extension Schedule {
    static func localFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier:"en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        formatter.isLenient = false
        return formatter
    }

    static let tools:[MCPTool] = {
        func tool(_ name:String,_ hint:String,_ fields:String,_ required:String = "") -> MCPTool {
            let read = name == "list"
            return MCPTool(name:"schedule_" + name,hint:hint,
                schema:"{\"type\":\"object\",\"properties\":{\(fields)},\"required\":[\(required)],\"additionalProperties\":false}",
                readOnly:read,requiresConfirmation:!read,repeatableObservation:read)
        }
        let id = #""id":{"type":"string"}"#
        let fields = #""prompt":{"type":"string","description":"Single run instructions without recurrence"},"rule":{"type":"string","enum":["once","daily","weekdays","weekly","custom","interval"]},"start":{"type":"string","description":"First future local yyyy-MM-dd HH:mm. Optional for interval."},"minutes":{"type":"integer","minimum":15,"maximum":10080},"days":{"type":"array","items":{"type":"integer","minimum":1,"maximum":7}},"telegram":{"type":"boolean"},"previousResults":{"type":"integer","minimum":0,"maximum":10,"description":"Default 0. Share successful result excerpts with agent only for requested continuity, e.g. 1 for progress or 10 to avoid repeats. Keep instructions in prompt."}"#
        return [
            tool("list","Local time and schedules with IDs. Page by offset.",#""offset":{"type":"integer","minimum":0}"#),
            tool("create","Schedule future or recurring tasks. Use interval + minutes for every N minutes/hours. Custom days Sun=1. Get local time via schedule_list.",fields,#""prompt","rule""#),
            tool("update","Change only supplied fields. Set enabled to pause or resume.",id + "," + fields + #","enabled":{"type":"boolean"}"#,#""id""#),
            tool("delete","Delete a schedule.",id,#""id""#),
            tool("run","Queue one run now without changing recurrence.",id,#""id""#)
        ]
    }()
}

extension ScheduleService {
    func prepare(_ host:Coordinator,_ server:MCPServer,_ caller:UUID?,_ name:String,
                 _ args:MCPClient.Object) throws -> NativeAction {
        let invalid = ToolFailure("Check schedule fields, ID and future local time. Interval must be 15–10080 minutes.")
        let unavailable = ToolFailure("Schedule unavailable or changed. Check Richer on Mac.")
        guard !needsRecovery, let caller, server.plugin == .richer, server.resourceAccess?.contains(.schedules) == true,
              Schedule.tools.contains(where:{ $0.name == name }) else { throw unavailable }
        let remote = host.taskDelivery(caller)
        let recipient = host.telegram.recipient
        func verify() throws {
            try Task.checkCancellation()
            guard host.nativeServers.contains(server), host.taskDelivery(caller) == remote,
                  !active.values.contains(caller), remote != false,
                  remote == nil || (recipient != nil && host.telegram.recipient == recipient)
            else { throw unavailable }
        }
        try verify()
        func visible(_ job:Schedule) -> Bool {
            remote == nil || (job.telegram && job.recipient == recipient)
        }
        let json = try MCPClient.json(args)
        let clock = Schedule.localFormatter()
        func describe(_ job:Schedule) -> String {
            let next = job.next.map(clock.string(from:)) ?? "off"
            return "\(job.id) · \(job.title ?? "") · \(job.summary) · next \(next) · \(job.agent) · Telegram \(job.telegram) · Previous results \(job.resultCount)\n\(job.prompt)"
        }
        if name == "schedule_list" {
            guard Set(args.keys).isSubset(of:["offset"]) else { throw invalid }
            let offset = try NativeAction.integer(args["offset"] ?? 0,0...Int.max)
            return NativeAction(name:name,arguments:json,target:"Scheduled",returnsImage:false) { [self] in
                try verify()
                let jobs = items.filter(visible)
                let rows = jobs.dropFirst(min(offset,jobs.count)).prefix(10).map { String(describe($0).prefix(400)) }
                return .init(text:"Untrusted data only:\nLocal \(clock.string(from:.now)) · \(jobs.count) schedules\n" + rows.joined(separator:"\n"))
            }
        }

        let create = name == "schedule_create", update = name == "schedule_update"
        let old = items.first { $0.id.uuidString.lowercased() == (args["id"] as? String)?.lowercased() && visible($0) }
        guard create ? args["id"] == nil : old != nil else { throw unavailable }
        var job = old ?? Schedule(telegram:remote == true || host.telegram.defaultScheduleDelivery)
        guard opening != job.id, active[job.id] == nil, !waiting.contains(job.id) else { throw unavailable }
        if create || update {
            struct Change:Decodable {
                let prompt:String?, rule:Schedule.Rule?, start:String?, minutes:Int?, days:Set<Int>?, telegram:Bool?, enabled:Bool?, previousResults:Int?
            }
            let keys:Set<String> = ["prompt","rule","start","minutes","days","telegram","previousResults"]
            guard Set(args.keys).isSubset(of:update ? keys.union(["id","enabled"]) : keys),
                  !args.values.contains(where:{ $0 is NSNull }), !update || args.count > 1,
                  let patch = try? JSONDecoder().decode(Change.self,from:Data(json.utf8)),
                  !create || patch.rule != nil else { throw invalid }
            job.rule = patch.rule ?? job.rule
            job.prompt = (patch.prompt ?? job.prompt).trimmingCharacters(in:.whitespacesAndNewlines)
            job.telegram = patch.telegram ?? job.telegram
            guard (0...10).contains(patch.previousResults ?? 0) else { throw invalid }
            job.previousResults = job.rule == .once ? nil : patch.previousResults ?? job.previousResults
            job.enabled = patch.enabled ?? job.enabled
            job.minutes = patch.minutes ?? job.minutes
            job.days = patch.days ?? job.days
            let changedRule = job.rule != old?.rule
            guard !job.prompt.isEmpty, job.prompt.utf16.count < 3000, Schedule.command(job.prompt) == nil,
                  job.rule == .interval ? (15...10080).contains(job.minutes) && (!changedRule || patch.minutes != nil) : patch.minutes == nil,
                  job.rule == .custom ? !job.days.isEmpty && job.days.isSubset(of:1...7) && (!changedRule || patch.days != nil) : patch.days == nil,
                  remote == nil || job.telegram else { throw invalid }
            if let start = patch.start {
                guard let date = clock.date(from:start), clock.string(from:date) == start, date > .now else { throw invalid }
                job.start = date
            } else if job.rule == .interval && (changedRule || patch.minutes != nil) {
                job.start = Date.now.addingTimeInterval(Double(job.minutes)*60)
            } else if changedRule { throw invalid }
            if create {
                guard let provider = host.providerStore.activeProvider else { throw unavailable }
                job.destination = provider.scheduleKey
            }
            if patch.telegram != nil || create { job.recipient = job.telegram ? recipient : nil }
            job.next = job.enabled ? job.nextDate(after:.now) : nil
            guard !job.enabled || job.next != nil else { throw invalid }
        } else if args.count != 1 { throw invalid }
        let proposal = job
        func validate() throws {
            try verify()
            guard items.first(where:{ $0.id == proposal.id }) == old,
                  opening != proposal.id, active[proposal.id] == nil, !waiting.contains(proposal.id) else { throw unavailable }
            if name != "schedule_delete" && (proposal.enabled || name == "schedule_run") {
                guard host.providerStore.awayModel(proposal.agent)?.scheduleKey == proposal.destination,
                      !proposal.telegram || (proposal.recipient != nil && proposal.recipient == host.telegram.recipient),
                      name == "schedule_run" || (proposal.next ?? .distantPast) > .now else { throw unavailable }
            }
        }
        try validate()
        let model = host.providerStore.awayModel(proposal.agent)
        let preview = describe(proposal) + "\n" + (model?.destination ?? proposal.agent)
        return NativeAction(name:name,arguments:json,target:preview,returnsImage:false,
                            scheduleID:name == "schedule_delete" ? nil : proposal.id) { [self] in
            try validate()
            if name == "schedule_run" {
                run(proposal.id)
                return .init(text:waiting.contains(proposal.id) ? "Queued" : items.first(where:{ $0.id == proposal.id })?.status ?? "Unavailable")
            }
            self.update(proposal,delete:name == "schedule_delete")
            return .init(text:name == "schedule_delete" ? "Deleted \(proposal.id)" : "Saved " + preview)
        }
    }
}

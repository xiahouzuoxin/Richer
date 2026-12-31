import AppKit
import Observation

struct Schedule: Codable, Identifiable {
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
    var enabled = true
    var next: Date?
    var status = ""
    struct Run: Codable, Identifiable {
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
    @ObservationIgnored private var timer: DispatchSourceTimer?
    @ObservationIgnored private var observers: [(NotificationCenter,NSObjectProtocol)] = []
    private var active: [UUID:UUID] = [:]
    private var waiting: [UUID] = []
    init(_ owner:Coordinator, defaults:UserDefaults = .standard) {
        self.owner = owner
        self.defaults = defaults
        items = defaults.data(forKey:key).flatMap { try? JSONDecoder().decode([Schedule].self,from:$0) } ?? []
        for i in items.indices where ["Running","Queued"].contains(items[i].status) { items[i].status = "Interrupted" }
    }

    func stop() {
        timer?.cancel()
        timer = nil
        for (center,token) in observers { center.removeObserver(token) }
        observers.removeAll()
    }

    func update(_ item:Schedule, delete:Bool = false) {
        waiting.removeAll { $0 == item.id }
        items.removeAll { $0.id == item.id }
        if !delete { items.append(item) }
        persist()
        arm()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(items) { defaults.set(data,forKey:key) }
    }

    func tick(clockChanged:Bool = false) {
        let now = Date()
        for i in items.indices where items[i].enabled {
            let id = items[i].id
            if let date = items[i].next, date <= now {
                let run = items[i].claim(at:now)
                if active[id] == nil && !waiting.contains(id) {
                    if run { waiting.append(id); items[i].status = "Queued" }
                    else { items[i].status = "Skipped" }
                }
            } else if clockChanged { items[i].next = items[i].nextDate(after:now) }
        }
        if !items.isEmpty { persist() }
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
        guard active[id] == nil, !waiting.contains(id) else { return }
        waiting.append(id)
        drain()
    }

    private func drain() {
        while active.isEmpty, !waiting.isEmpty, let owner {
            let id = waiting.removeFirst()
            guard let i = items.firstIndex(where:{ $0.id == id }) else { continue }
            let job = items[i]
            items[i].status = "Running"
            persist()
            do {
                guard !job.telegram || (job.recipient != nil && job.recipient == owner.telegram.recipient)
                else { throw TaskIssue("Check Telegram pairing.") }
                let chat = try owner.runAway(job.prompt, destination:job.destination, telegram:job.telegram, agent:job.agent)
                active[id] = chat
                items[i].history = [Schedule.Run(id:chat,date:.now)] + items[i].history.prefix(19)
            } catch { items[i].status = error.localizedDescription }
            persist()
        }
    }

    func finished(_ chat:UUID, success:Bool) {
        guard let id = active.first(where:{ $0.value == chat })?.key else { return }
        active[id] = nil
        if let i = items.firstIndex(where:{ $0.id == id }) {
            items[i].status = success ? "Completed" : "Stopped or failed"
            persist()
        }
        Task { @MainActor in self.drain() }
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
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier:"en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        formatter.isLenient = false
        let system = """
        Convert a schedule request into one JSON object. Local time now \(formatter.string(from:.now)).
        Fields: prompt (task only in original language, remove scheduling and delivery instructions),
        rule (once, daily, weekdays, weekly, custom or interval), start (first future local yyyy-MM-dd HH:mm),
        days (array of weekday numbers Sunday=1 through Saturday=7, for custom only),
        minutes (integer 15 to 10080 for interval only), telegram (boolean).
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
        item.destination = model.scheduleKey
        item.next = item.nextDate(after:.now)
        return item
    }

    var summary:String {
        let extra = rule == .interval ? " · \(minutes) min" : rule == .custom ? " · \(days.sorted().map { Calendar.current.shortWeekdaySymbols[$0-1] }.joined(separator:", "))" : ""
        return rule.rawValue + extra + " · " + (next?.formatted() ?? "Off")
    }
}

import SwiftUI

// Local calendar days, independent of the user's calendar system and DST.
// Never retain prompts, turn IDs, model names or attachment metadata.
struct UsageLedger: Codable {
    struct Day: Codable {
        var tasks = 0
        var input = 0
        var output = 0
        var reported = 0
        var requests = 0
        var tokens: Int { input + output }
    }

    static let key = "richer.dailyUsage.v1"
    static let currentKey = "richer.currentUsage.v1"
    static let span = 365
    private(set) var days: [Int: Day] = [:]

    static func index(_ date: Date, zone: TimeZone = .current) -> Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar.ordinality(of: .day, in: .era, for: date)!
    }

    mutating func add(_ usage: RunUsage?, today: Int) {
        var day = days[today] ?? Day()
        day.tasks += 1
        if let usage {
            day.requests += usage.requests
            day.reported += usage.reported
            day.input += usage.input
            day.output += usage.output
        }
        days[today] = day
    }

    static func load(_ data: Data?) -> Self {
        guard let data, let value = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return value
    }

    static func combined(archive: Data?, current: Data?) -> Self {
        var ledger = load(archive)
        ledger.days.merge(load(current).days) { _, newer in newer }
        return ledger
    }

    // The current day is a snapshot, not a delta. Replaying a rollover
    // after interruption or a time-zone change cannot double-count it.
    @MainActor static func record(_ usage: RunUsage?, defaults: UserDefaults = .standard, now: Date = .now) {
        let today = index(now)
        let current = defaults.data(forKey: currentKey)
        var active = load(current)
        if active.days[today] == nil, current != nil || defaults.object(forKey:key) != nil {
            var archive = combined(archive:defaults.data(forKey:key), current:current)
            archive.days = archive.days.filter { $0.key > today - span && $0.key <= today + 1 }
            guard let data = try? JSONEncoder().encode(archive) else { return }
            defaults.set(data, forKey:key)
            active = Self()
            active.days[today] = archive.days[today]
        }
        active.add(usage, today:today)
        if let data = try? JSONEncoder().encode(active) { defaults.set(data, forKey:currentKey) }
    }
}

struct UsageSettingsView: View {
    @AppStorage(UsageLedger.key) private var data: Data?
    @AppStorage(UsageLedger.currentKey) private var current: Data?
    @State private var tokens = false
    @State private var now = Date.now
    @State private var reset = false

    var body: some View {
        let ledger = UsageLedger.combined(archive:data, current:current)
        let today = UsageLedger.index(now)
        let days = (0..<UsageLedger.span).map { ledger.days[today - UsageLedger.span + 1 + $0] ?? .init() }
        let tasks = days.reduce(0) { $0 + $1.tasks }
        let reported = days.reduce(0) { $0 + $1.reported }
        let requests = days.reduce(0) { $0 + $1.requests }
        let input = days.reduce(0) { $0 + $1.input }
        let output = days.reduce(0) { $0 + $1.output }
        Form {
            Section("Last 365 days") {
                HStack {
                    metric("Completed tasks", tasks.formatted())
                    Divider()
                    metric("Active days", days.filter { $0.tasks > 0 }.count.formatted())
                    Divider()
                    metric("Reported tokens", reported > 0 ? (input + output).formatted() : "—")
                }.padding(.vertical,6)
            }
            Section {
                HStack {
                    Text("Activity").fontWeight(.medium)
                    Spacer()
                    Picker("Activity",selection:$tokens) {
                        Text("Tasks").tag(false)
                        Text("Tokens").tag(true)
                    }.labelsHidden().pickerStyle(.segmented).fixedSize()
                }
                ActivityGrid(days: days, today: now, tokens: tokens)
            }
            if reported > 0 {
                Section("Reported tokens") {
                    LabeledContent("Input tokens",value:input.formatted())
                    LabeledContent("Output tokens",value:output.formatted())
                    if reported < requests {
                        LabeledContent("Requests reporting usage",value:"\(reported) / \(requests)")
                    }
                }
            }
            Section {
                Text("Each new saved reply counts as one task. Temporary chats are excluded. Tokens only include reported usage.")
                    .foregroundStyle(.secondary).font(.callout)
                Button("Reset usage…",role:.destructive) { reset = true }.disabled(data == nil && current == nil)
            }
        }
        .formStyle(.grouped)
        .onAppear { now = .now }
        .onReceive(NotificationCenter.default.publisher(for:.NSCalendarDayChanged)) { _ in now = .now }
        .confirmationDialog("Reset usage on this Mac?", isPresented:$reset) {
            Button("Reset usage",role:.destructive) { data = nil; current = nil }
        } message: { Text("Your chats will be kept.") }
    }

    private func metric(_ title: LocalizedStringKey, _ value:String) -> some View {
        VStack(alignment:.leading,spacing:5) {
            Text(title).foregroundStyle(.secondary)
            Text(value).font(.title2.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
        }.frame(maxWidth:.infinity, alignment:.leading).padding(.horizontal,6)
    }
}

private struct ActivityGrid: View {
    let days: [UsageLedger.Day]
    let today: Date
    let tokens: Bool
    @State private var hovered: Int?
    @Environment(\.calendar) private var calendar

    // One label per month at the first visible week, kept clear of the trailing edge.
    private func labels(offset: Int) -> [(Int,String)] {
        var result: [(Int,String)] = []
        guard var date = calendar.date(byAdding:.day,value:1-days.count,to:today) else { return [] }
        if calendar.component(.day,from:date) <= 5 {
            result.append((0,date.formatted(.dateTime.month(.abbreviated))))
        }
        while let month = calendar.dateInterval(of:.month,for:date), month.end <= today {
            date = month.end
            let remaining = calendar.dateComponents([.day],from:date,to:today).day ?? 0
            let week = (offset + days.count - 1 - remaining)/7
            if week < 50 { result.append((week,date.formatted(.dateTime.month(.abbreviated)))) }
        }
        return result
    }

    var body: some View {
        let last = days.count - 1
        let offset = (calendar.component(.weekday, from:today) - calendar.firstWeekday + 7) % 7
        let months = labels(offset:offset)
        let values = days.map { tokens ? $0.tokens : $0.tasks }
        let peak = max(1, values.max() ?? 0)
        let selected = hovered ?? last
        let date = calendar.date(byAdding:.day,value:selected-last,to:today) ?? today
        VStack(spacing:8) {
            GeometryReader { proxy in
                let step = max(2,proxy.size.width / 53)
                let side = min(step,14)
                Canvas { context, _ in
                    for (week, name) in months {
                        context.draw(Text(name).font(.caption).foregroundColor(.secondary),
                                     at:CGPoint(x:CGFloat(week)*step,y:0),anchor:.topLeading)
                    }
                    context.translateBy(x:0,y:22)
                    for i in days.indices {
                        let cell = offset + i
                        let rect = CGRect(x:CGFloat(cell/7)*step,y:CGFloat(cell%7)*side,
                                          width:step-2,height:side-2)
                        let path = Path(roundedRect:rect, cornerRadius:2)
                        let intensity = sqrt(Double(values[i]) / Double(peak))
                        context.fill(path,with:.color(values[i] == 0 ? .secondary.opacity(0.15) :
                            .accentColor.opacity(0.25 + 0.75 * intensity)))
                        if hovered == i { context.stroke(path,with:.color(.primary),lineWidth:1) }
                    }
                }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    var index: Int?
                    if case .active(let point) = phase, side > 0, point.y >= 22, point.y < 22 + 7*side {
                        let i = Int(point.x / step)*7 + Int((point.y - 22) / side) - offset
                        if days.indices.contains(i) { index = i }
                    }
                    if hovered != index { hovered = index }
                }
            }.frame(height:120)
            .accessibilityHidden(true)
            HStack {
                Text(date,style:.date)
                Spacer()
                Text("Tasks")
                Text(days[selected].tasks.formatted()).foregroundStyle(.primary)
                Text("Tokens").padding(.leading,8)
                Text(days[selected].reported > 0 ? days[selected].tokens.formatted() : "—").foregroundStyle(.primary)
            }.font(.callout).foregroundStyle(.secondary).monospacedDigit()
            .accessibilityElement(children:.combine)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: hovered = min(last, selected + 1)
                case .decrement: hovered = max(0, selected - 1)
                @unknown default: break
                }
            }
        }.padding(.vertical,6)
    }
}

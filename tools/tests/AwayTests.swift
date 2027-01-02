import AppKit
import SwiftData
@testable import Richer

private struct LocalAnswer:LLMClient {
    var supportsTools:Bool { true }
    func stream(_ request:LLMRequest) -> AsyncThrowingStream<TextDelta,Error> {
        AsyncThrowingStream { stream in
            if request.messages.last?.content == "scheduled-failure" {
                stream.finish(throwing:LLMError.http(status:429,body:"private-body"))
                return
            }
            if request.messages.last?.content == "scheduled-progress" {
                precondition(request.historyCount == 0 && request.images.isEmpty)
                let text = request.messages.map(\.content).joined()
                precondition(text.components(separatedBy:"Offline answer").count == 3)
                precondition(!text.contains("prior-marker") && !text.contains("HTTP 429"))
            }
            if request.messages.last?.content == "scheduled-clock" {
                precondition(request.historyCount == 0 && request.images.isEmpty)
                precondition(!request.messages.contains { $0.content.contains("Offline answer") || $0.content.contains("prior-marker") })
            }
            if request.messages.last?.content.contains("每隔1小时返回一下本机时间") == true,
               request.exchanges.count < 2 {
                if let tool = request.tools.first(where:{ $0.name.hasSuffix("_schedule_create") }) {
                    stream.yield(.init(text:"",call:.init(id:"hourly",name:tool.name,
                        arguments:#"{"prompt":"读取本机时间","rule":"interval","minutes":60}"#)))
                } else if let menu = request.tools.first(where:{ $0.name == "discover" }),
                          let row = menu.hint.split(separator:"\n").first(where:{ $0.contains("recurring tasks") }),
                          let index = row.split(separator:" ").first {
                    stream.yield(.init(text:"",call:.init(id:"inspect",name:"discover",arguments:"{\"service\":\(index)}")))
                } else { fatalError("Missing Richer scheduling capability") }
            } else { stream.yield(TextDelta(text:"Offline answer")) }
            stream.finish()
        }
    }
}

private final class BotFixture:URLProtocol {
    static let lock = NSLock()
    static var conflict = true
    static var updates = [[String:Any]]()
    static var sent = [[String:Any]]()
    static var callbacks = [String]()
    override class func canInit(with request:URLRequest) -> Bool { true }
    override class func canonicalRequest(for request:URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        precondition(url.host == "api.telegram.org")
        if url.lastPathComponent == "getUpdates", Self.lock.withLock({ defer { Self.conflict = false }; return Self.conflict }) {
            client?.urlProtocol(self,didReceive:HTTPURLResponse(url:url,statusCode:409,httpVersion:nil,headerFields:nil)!,cacheStoragePolicy:.notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var bytes = [UInt8](repeating:0,count:4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&bytes,maxLength:bytes.count)
                if n <= 0 { break }
                data.append(contentsOf:bytes.prefix(n))
            }
        }
        let body:[String:Any]
        if url.lastPathComponent == "sendPhoto" {
            let content = request.value(forHTTPHeaderField:"Content-Type")!
            precondition(content.hasPrefix("multipart/form-data; boundary="))
            precondition(data.range(of:Data("name=\"chat_id\"\r\n\r\n7\r\n".utf8)) != nil)
            precondition(data.range(of:Data("Content-Type: image/png\r\n\r\n".utf8)) != nil)
            precondition(data.range(of:Data([137,80,78,71,13,10,26,10])) != nil)
            body = ["photo":true]
        } else { body = try! JSONSerialization.jsonObject(with:data) as! [String:Any] }
        let response:Any = Self.lock.withLock {
            switch url.lastPathComponent {
            case "getUpdates":
                precondition(body["timeout"] as? Int == 50)
                defer { Self.updates.removeAll() }
                return Self.updates
            case "sendMessage","sendPhoto":
                Self.sent.append(body)
                return ["message_id":Self.sent.count]
            case "editMessageText": return ["message_id":body["message_id"]!]
            case "answerCallbackQuery":
                Self.callbacks.append(body["text"] as! String)
                return true
            default: fatalError("Unexpected endpoint")
            }
        }
        if url.lastPathComponent == "getUpdates" { Thread.sleep(forTimeInterval:0.02) }
        client?.urlProtocol(self,didReceive:HTTPURLResponse(url:url,statusCode:200,httpVersion:nil,headerFields:nil)!,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:try! JSONSerialization.data(withJSONObject:["ok":true,"result":response]))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@main struct AwayTests {
    @MainActor static func wait(line:Int = #line,_ check:()->Bool) async throws {
        for _ in 0..<500 {
            if check() { return }
            try await Task.sleep(for:.milliseconds(10))
        }
        throw TaskIssue("Timed out waiting for fixture at \(line)")
    }

    @MainActor static func checkFixedLog(_ host:Coordinator,_ prefs:UserDefaults,_ model:ProviderConfig) async throws {
        let session = TaskSession(clientFactory:{ _,_ in LocalAnswer() })
        let vm = InputViewModel(providerStore:host.providerStore,library:host.skills,session:session,toolDefaults:prefs)
        host.inputController.browser.current = vm
        let first = TaskSession(clientFactory:{ _,_ in LocalAnswer() })
        let newVM = InputViewModel(providerStore:host.providerStore,library:host.skills,session:first,toolDefaults:prefs)
        let failedKey = try host.runAway("scheduled-failure",continuing:newVM,scheduledResults:0,destination:model.scheduleKey,telegram:false)
        try await wait { !first.running }
        let initial = try await host.scheduleLog(failedKey)
        precondition(initial?.session.chat.turns.count == 1 && initial?.session.chat.turns.first?.failureReason == "Provider returned HTTP 429.")
        print("PASS: first scheduled run failed without output and reloaded")
        let key = try host.runAway("prior-marker",continuing:vm,scheduledResults:0,destination:model.scheduleKey,telegram:false)
        try await wait { !session.running }
        precondition(session.chat.id == key && session.chat.turns.first?.scheduledAt != nil)
        var item = Schedule(prompt:"scheduled-clock",rule:.interval,telegram:true)
        item.destination = model.scheduleKey
        item.recipient = 7
        item.next = item.nextDate(after:.now)
        item.history = [.init(id:key,date:.now)]
        host.schedules.update(item)
        session.markToolUse()
        try await Task.sleep(for:.milliseconds(150))
        let count = BotFixture.lock.withLock { BotFixture.sent.count }
        for n in 2...3 {
            precondition(host.telegram.defaultScheduleDelivery)
            item = host.schedules.items.first!
            item.telegram = n == 3
            host.schedules.update(item)
            host.schedules.run(item.id)
            try await wait { session.chat.turns.count == n && !session.running }
            precondition(session.chat.id == key && !session.scheduledRun && !session.saveFailed)
            precondition(host.schedules.items.first?.history.map(\.id) == [key])
            if n == 2 {
                try await Task.sleep(for:.milliseconds(100))
                precondition(BotFixture.lock.withLock { BotFixture.sent.count == count })
            } else { try await wait { BotFixture.lock.withLock { BotFixture.sent.count == count + 1 } } }
        }
        host.inputController.browser.current = nil
        let restored = try await host.scheduleLog(key)
        precondition(restored?.session.chat.turns.count == 3 && restored?.session.chat.turns.allSatisfy { $0.scheduledAt != nil } == true)
        host.inputController.browser.current = vm
        item.prompt = "scheduled-failure"
        item.telegram = false
        host.schedules.update(item)
        host.schedules.run(item.id)
        try await wait { !session.running && session.chat.turns.count == 4 }
        precondition(host.schedules.items.first?.status == "Failed · Provider returned HTTP 429.")
        host.inputController.browser.current = nil
        let failed = try await host.scheduleLog(key)
        let last = failed?.session.chat.turns.last
        precondition(last?.failureReason == "Provider returned HTTP 429." && last?.scheduledAt != nil)
        precondition(last?.stopped == true && last?.answer == "" && session.retry == nil)
        host.inputController.browser.current = vm
        item.prompt = "scheduled-clock"
        host.schedules.update(item)
        host.schedules.run(item.id)
        try await wait { !session.running && session.chat.turns.count == 5 }
        precondition(host.schedules.items.first?.status == "Completed")
        precondition(session.chat.turns[3].failureReason != nil && session.chat.turns.last?.failureReason == nil)
        print("PASS: scheduled failure persisted, HTTP body excluded, next run recovered")
        item.prompt = "scheduled-progress"
        item.previousResults = 2
        host.schedules.update(item)
        host.schedules.run(item.id)
        try await wait { !session.running && session.chat.turns.count == 6 }
        precondition(session.chat.turns.last?.question == item.prompt && !session.scheduledRun)
        var log = ChatSession()
        var turn = session.chat.turns[0]
        for i in 0..<13 {
            var record = ChatSession.Turn(id:UUID(),question:"private question",attachments:[],skill:"Ask",skillID:"ask",model:"mock",target:"")
            record.scheduledAt = .now
            record.answer = "Title-\(i) " + String(repeating:"文",count:2000) + " end"
            log.append(record,provider:model)
        }
        turn.answer = "manual"
        turn.scheduledAt = nil
        log.append(turn,provider:model)
        var failure = session.chat.turns[3]
        failure.answer = "private failed output"
        log.append(failure,provider:model)
        var stopped = session.chat.turns[1]
        stopped.stopped = true
        stopped.answer = "interrupted"
        log.append(stopped,provider:model)
        precondition(AgentContext.scheduledResults(log,limit:0) == nil)
        let lastOnly = AgentContext.scheduledResults(log,limit:1)!
        precondition(lastOnly.contains("Title-12 ") && !lastOnly.contains("Title-11 ") && lastOnly.hasSuffix(" end"))
        let recent = AgentContext.scheduledResults(log,limit:10)!
        precondition(recent.contains("Title-3 ") && recent.utf8.count < 8500)
        for excluded in ["private","manual","interrupted","Title-2 "] { precondition(!recent.contains(excluded)) }
        print("PASS: scheduled context bounded, limited to successful scheduled answers, prompt unchanged")
        vm.editDraft("Draft in the log")
        host.inputController.browser.current = vm
        host.schedules.run(item.id)
        try await wait { host.schedules.items.first?.status.contains("busy") == true }
        precondition(session.chat.turns.count == 6 && vm.inputText == "Draft in the log")
        let saved = ScheduleService(host,defaults:prefs)
        precondition(saved.items.first?.history.first?.id == key && saved.items.first?.resultCount == 2)
        host.schedules.update(item,delete:true)
        print("PASS: one log, three isolated scheduled turns, reload, per-task Telegram off/on")
    }

    @MainActor static func checkScheduleEditor(_ prefs:UserDefaults) async throws {
        prefs.set(true,forKey:"tg.enabled")
        prefs.set("7",forKey:"tg.user")
        defer { for key in ["tg.enabled","tg.user","tg.chats"] { prefs.removeObject(forKey:key) } }
        let c = Coordinator(providerStore:ProviderStore(defaults:prefs),defaults:prefs)
        let db = try ModelContainer(for:HistoryEntry.self,configurations:ModelConfiguration(isStoredInMemoryOnly:true))
        c.modelContainer = db
        let vm=InputViewModel(providerStore:c.providerStore,library:c.skills,toolDefaults:prefs)
        vm.pluginHost = c
        let ctrl=c.inputController
        ctrl.prepare(viewModel:vm,modelContainer:db,openingStandard:true,onOpenHistory:{})
        ctrl.attachWorkspace()
        guard let w = ctrl.window else { throw TaskIssue("no window") }
        func settle() async throws {
          try await Task.sleep(for:.milliseconds(300))
          w.contentView?.layoutSubtreeIfNeeded()
        }
        vm.inputText="draft"
        try await settle()
        func notification(_ search:Bool = false) -> ChatAction? {
            w.commandAnchor?.actions?(search).first { $0.name == String(localized:"Telegram notifications") }
        }
        precondition(notification() == nil && notification(true) == nil)
        let obsolete = ["tg.mode","tg.chats","tg.macUser","tg.approve","tg.remote","tg.schedules"]
        for key in obsolete { prefs.set(false,forKey:key) }
        precondition(c.canMonitor(vm.session) && obsolete.allSatisfy { prefs.object(forKey:$0) == nil })
        print("PASS: existing pair works without another prompt, no chat actions")
        ctrl.browser.scheduled = true
        try await settle()
        precondition(ctrl.browser.selected == nil && !c.isViewing(vm.session.chat.id))
        ctrl.browser.scheduled = false
        try await settle()
        precondition(vm.inputText=="draft" && ctrl.browser.selected==vm.session.chat.id)
        guard let e = w.initialFirstResponder as? RicherInputTextView, e.window === w,
            w.makeFirstResponder(e) else { throw TaskIssue("Editor not restored") }
        vm.inputText="/sch"
        try await settle()
        e.setSelectedRange(NSRange(location:4,length:0))
        try await settle()
        e.doCommand(by:#selector(NSResponder.insertTab(_:)))
        try await settle()
        guard vm.inputText=="/schedule " else { throw TaskIssue("Unexpected completion: "+vm.inputText) }
        e.doCommand(by:#selector(NSResponder.insertNewline(_:)))
        try await settle()
        guard vm.requestedSchedule != nil, !vm.session.running, c.schedules.items.isEmpty else { throw TaskIssue("Expected schedule editor") }
        vm.requestedSchedule=nil
        try await settle()
        precondition(vm.inputText=="/schedule " && !vm.session.running)
        ctrl.close()
        print("PASS: Scheduled navigation, draft, restored focus, Tab completion, Return and cancel")
    }

    @MainActor static func checkExperience() throws {
        let suite = "test.045."+UUID().uuidString
        let prefs = UserDefaults(suiteName:suite)!
        defer { prefs.removePersistentDomain(forName:suite) }
        let c = Coordinator(providerStore:ProviderStore(defaults:prefs),defaults:prefs)
        let key = "richer.schedules.v1"
        let service = ScheduleService(c,defaults:prefs)
        defer { service.stop() }
        let run = Schedule.Run(id:UUID(),date:.now)
        let job = Schedule(prompt:"test",next:.now.addingTimeInterval(3600),status:"Completed",history:[run])
        let paused = Schedule(title:"Weekly report",prompt:"Review",enabled:false)
        let earlier = Schedule(prompt:"新闻",next:.now.addingTimeInterval(1200),status:"Skipped")
        let finished = Schedule(prompt:"once",rule:.once,start:.distantPast,enabled:false,status:"Completed")
        let rows = ScheduledTasks.ordered([paused,job,finished,earlier])
        precondition(rows == [earlier,job,paused,finished])
        precondition(ScheduleList.results(rows,filter:.active,query:"") == [earlier,job])
        precondition(ScheduleList.results(rows,filter:.paused,query:" REPORT ") == [paused])
        precondition(ScheduleList.results(rows,filter:.issues,query:"新闻") == [earlier])
        precondition(ScheduleList.results(rows,filter:.completed,query:"") == [finished])
        precondition(ScheduleList.results(rows,filter:.all,query:"  ") == rows)
        print("PASS: scheduled ordering, status filters and multilingual search")
        service.update(job)
        service.tick()
        precondition(prefs.data(forKey:key) == prefs.data(forKey:key+".backup"))
        service.deliveryFailed(.init(id:run.id,date:.distantPast),turn:UUID())
        precondition(service.items == [job])
        service.deliveryFailed(run,turn:UUID())
        precondition(service.items[0].issueLabel != nil)
        service.resent(service.items[0])
        precondition(service.items == [job])
        let broken = Data("[{".utf8)
        prefs.set(broken,forKey:key)
        let recovered = ScheduleService(c,defaults:prefs)
        defer { recovered.stop() }
        recovered.tick()
        recovered.update(job,delete:true)
        precondition(recovered.needsRecovery && recovered.recoveryAvailable && prefs.data(forKey:key) == broken)
        recovered.recover()
        precondition(!recovered.needsRecovery && recovered.items.first?.enabled == false && recovered.items.first?.next == nil)
        precondition(prefs.data(forKey:key+".unreadable") == broken)
        recovered.update(job,delete:true)
        let backup = try JSONDecoder().decode([Schedule].self,from:prefs.data(forKey:key+".backup")!)
        precondition(backup.isEmpty)
        precondition(BotFailure(409).status != BotFailure(401).status && BotFailure(429,retryAfter:17).retryAfter == 17)
        precondition(BotFailure.message(URLError(.timedOut)) != BotFailure.message(URLError(.notConnectedToInternet)))
        let turn = ChatSession.Turn(id:UUID(),question:"private",attachments:["private"],skill:"Ask",skillID:"free",
                                    model:"test",target:"",answer:"</div><script>x</script>&")
        var copy = ChatExcerpt(turns:[turn],selected:turn.id)
        let html = try copy.html()
        precondition(!html.contains("<script>") && html.contains("&lt;script&gt;") && !copy.markdown.contains("private"))
        copy.lines[1].text = "updated"
        let edited = try copy.html()
        precondition(copy.markdown.hasSuffix("updated") && turn.answer != "updated" && !edited.contains("private"))
        copy.lines[1].text = #"""
        ## 公式

        **bold** \(a+b\)

        \[
        \boxed{a=\frac{\Delta v}{t}}
        \]

        | name | n |
        | --- | --- |
        | A | 1 |

        ```text
        \(literal\) <script>
        ```

        [local](file:///secret.txt) [bad](javascript:alert) ![image](https://private.invalid/image)
        [web](https://example.org) <script>bad()</script>
        """#
        let rich = try copy.html(size:18)
        for marker in ["<h2>公式</h2>","<strong>bold</strong>","<table>","<mfrac>","<pre>","21px/","href=\"https://example.org\""] {
            precondition(rich.contains(marker))
        }
        precondition(rich.components(separatedBy:"<math").count == 3)
        for forbidden in ["<script","<img","file:///","javascript:","private.invalid","secret.txt","private"] {
            precondition(!rich.contains(forbidden))
        }
        copy.lines[1].included = false
        precondition(copy.markdown.isEmpty)
    }

    @MainActor static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        var cal = Calendar(identifier:.gregorian)
        cal.timeZone = TimeZone(identifier:"America/Los_Angeles")!
        func date(_ day:Int,_ hour:Int) -> Date {
            cal.date(from:DateComponents(year:2026,month:3,day:day,hour:hour))!
        }
        var item = Schedule(prompt:"test",rule:.weekdays,start:date(6,9))
        precondition(item.nextDate(after:date(6,9),calendar:cal) == date(9,9))
        item.rule = .daily
        precondition(item.nextDate(after:date(7,9),calendar:cal) == date(8,9))
        item.rule = .weekly
        precondition(item.nextDate(after:date(6,9),calendar:cal) == date(13,9))
        item.rule = .custom
        item.days = [1]
        precondition(item.nextDate(after:date(6,9),calendar:cal) == date(8,9))
        item.rule = .once
        item.next = item.start
        precondition(item.claim(at:date(7,12)) && !item.enabled && !item.claim(at:date(7,12)))
        item.rule = .interval
        item.enabled = true
        item.next = item.start
        precondition(item.claim(at:date(7,12)) && item.next == date(7,13))
        item.catchUp = false
        precondition(!item.claim(at:date(7,15).addingTimeInterval(120)))
        let now = Date()
        let start = ContinuousClock.now
        for _ in 0..<10000 { precondition(item.nextDate(after:now)! > now) }
        print("10k interval calculations",start.duration(to:.now))

        precondition(Schedule.command("/schedule") == "")
        precondition(Schedule.command("/schedule   每天 9 点发简报") == "每天 9 点发简报")
        precondition(Schedule.command("/Schedule\nweekly report") == "weekly report")
        precondition(Schedule.command("/scheduler") == nil && Schedule.command("use /schedule") == nil)
        precondition(SettingsScene.Pane(rawValue:"schedules") == nil && SettingsScene.Pane(rawValue:"telegram") == nil)
        precondition(SettingsScene.Pane.allCases.contains(.channels))
        for engine in AgentEngine.allCases {
            let composer = CodexComposer()
            composer.update("/sch",selection:NSRange(location:4,length:0),folder:nil,engine:engine)
            precondition(composer.rows.first?.title == "/schedule")
        }
        let suite = "test.away." + UUID().uuidString
        let prefs = UserDefaults(suiteName:suite)!
        defer { prefs.removePersistentDomain(forName:suite) }
        try checkExperience()
        try await checkScheduleEditor(prefs)
        let model = ProviderConfig(id:UUID(),kind:.ollama,label:"Local",baseURL:"http://localhost:11434",defaultModel:"test",keychainKeyId:nil)
        let store = ProviderStore(defaults:prefs)
        store.add(model)
        prefs.set(["tasks","history"],forKey:ResourceAccess.key)
        let host = Coordinator(providerStore:store,defaults:prefs)
        precondition(host.resourceAccess.contains(.schedules))
        host.resourceAccess.remove(.schedules)
        precondition(!ResourceAccess.load(prefs).contains(.schedules))
        host.resourceAccess.insert(.schedules)
        if CommandLine.arguments.contains("--repair-telegram") {
            prefs.set(true,forKey:"tg.enabled")
            prefs.set("27",forKey:"tg.user")
            let old = UUID().uuidString
            prefs.set(old,forKey:"tg.slot")
            let repair = TelegramService(host,defaults:prefs)
            precondition(repair.needsCredential && repair.recipient == 27)
            repair.connect("invalid")
            precondition(repair.needsCredential && repair.recipient == 27)
            precondition(prefs.string(forKey:"tg.slot") == old)
            prefs.removeObject(forKey:"tg.slot")
            prefs.removeObject(forKey:"tg.user")
            prefs.removeObject(forKey:"tg.enabled")
        }
        host.modelContainer = try ModelContainer(for:HistoryEntry.self,configurations:ModelConfiguration(isStoredInMemoryOnly:true))
        item.next = now.addingTimeInterval(3600)
        host.schedules.update(item)
        let restored = ScheduleService(host,defaults:prefs)
        precondition(restored.items.first?.id == item.id)
        host.schedules.update(item,delete:true)
        precondition(host.schedules.items.isEmpty)
        // A real wall timer should claim a one-shot exactly once. Use an invalid
        // model binding to prevent any provider call even on an unexpected retry.
        var fire = Schedule(prompt:"offline",rule:.once)
        fire.start = Date.now.addingTimeInterval(0.15)
        fire.next = fire.start
        host.schedules.update(fire)
        try await wait { host.schedules.items.first?.enabled == false }
        precondition(host.schedules.items[0].status.contains("Review"))
        host.schedules.update(fire,delete:true)
        if CommandLine.arguments.contains("--idle") {
            for count in [0,100] {
                for _ in 0..<count {
                    var future = Schedule(prompt:"idle")
                    future.next = Date.now.addingTimeInterval(7200)
                    host.schedules.update(future)
                }
                try await Task.sleep(for:.seconds(1))
                let cpu = clock()
                try await Task.sleep(for:.seconds(10))
                print("Idle fixture",count,"schedules · CPU percentage",100*Double(clock()-cpu)/Double(CLOCKS_PER_SEC)/10)
            }
            host.schedules.stop()
            return
        }
        let session = TaskSession(clientFactory:{ _,_ in LocalAnswer() })
        let vm = InputViewModel(providerStore:store,library:host.skills,session:session,toolDefaults:prefs)
        vm.inputText = "unsent"
        precondition((try? host.runAway("ask",continuing:vm,destination:model.scheduleKey,telegram:false)) == nil)
        precondition(vm.inputText == "unsent")
        vm.inputText = ""
        precondition((try? host.runAway("ask",continuing:vm,destination:"changed",telegram:false)) == nil)
        let id = try host.runAway("ask",continuing:vm,destination:model.scheduleKey,telegram:false)
        precondition(host.liveSessions.contains { $0 === vm })
        try await wait { !session.running }
        precondition(session.output == "Offline answer" && host.liveSessions.isEmpty)
        let reopened = try await host.remoteSession(id)
        precondition(reopened.session.chat.turns.last?.question == "ask")

        func message(_ user:Int,_ type:String = "private",_ age:Int = 0) -> [String:Any] {
            ["message_id":1,"from":["id":user],"chat":["id":user,"type":type],"date":Int(now.timeIntervalSince1970)-age]
        }
        for m in [message(7,"group"),message(7,"private",700)] {
            let data = try JSONSerialization.data(withJSONObject:["update_id":1,"message":m])
            let update = try JSONDecoder().decode(TelegramUpdate.self,from:data)
            precondition(update.sender(now:now) == nil)
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [BotFixture.self]
        let bot = host.telegram
        let worker = Task { await bot.listen(BotAPI("123:fixture",config:config)) }
        defer { worker.cancel(); bot.stop() }
        try await wait { bot.canRetry }
        precondition(bot.status == BotFailure(409).status)
        bot.retryNow()
        try await wait { !bot.code.isEmpty && bot.lastContact != nil }
        var pair = message(7)
        pair["text"] = bot.code
        BotFixture.lock.withLock { BotFixture.updates = [["update_id":1,"message":pair]] }
        try await wait { bot.candidate == 7 }
        precondition(bot.recipient == nil)
        bot.confirm()
        try await wait { BotFixture.lock.withLock { BotFixture.sent.count == 1 } }
        prefs.set(true,forKey:"tg.enabled")
        host.inputController.browser.current = vm
        let browser = host.inputController.browser
        browser.scheduled = true
        precondition(browser.selected == nil && browser.current === vm && !host.isViewing(id))
        browser.scheduled = false
        precondition(browser.selected == id)
        precondition(host.canMonitor(session))
        session.didFinish?(true)
        try await Task.sleep(for:.milliseconds(80))
        precondition(BotFixture.lock.withLock { BotFixture.sent.count == 1 })
        session.temporary = true
        precondition(!host.canMonitor(session))
        session.temporary = false
        // A quick Mac decision, including cancellation, must never reach the phone.
        for allow in [true,false] {
            let local = Task { try await session.authorize("Handled on Mac",detail:"Test",destination:"Local") }
            try await wait { session.grant != nil }
            if allow { session.allow(session.grant!.id) } else { session.stop() }
            _ = try? await local.value
        }
        for (index,allow) in [true,false].enumerated() {
            let start = ContinuousClock.now
            let grant = Task { try await session.authorize("Fixture",detail:"Test",destination:"Local") }
            try await wait { session.grant != nil }
            try await Task.sleep(for:.seconds(29))
            precondition(BotFixture.lock.withLock { BotFixture.sent.count == index+1 })
            try await wait { BotFixture.lock.withLock { BotFixture.sent.count >= index+2 } }
            let elapsed = start.duration(to:.now)
            precondition(elapsed >= .seconds(30))
            print("Mac approval delay",elapsed)
            let sent = BotFixture.lock.withLock { BotFixture.sent[index+1] }
            precondition((sent["text"] as! String).contains("Fixture"))
            let markup = sent["reply_markup"] as! [String:Any]
            let buttons = markup["inline_keyboard"] as! [[[String:String]]]
            let token = buttons[0][allow ? 0 : 1]["callback_data"]!
            var m = message(7)
            m["message_id"] = index+2
            func callback(_ number:Int,_ user:Int) -> [String:Any] {
                ["update_id":number,"callback_query":["from":["id":user],"id":String(number),"message":m,"data":token]]
            }
            try await Task.sleep(for:.milliseconds(60))
            let n = 2 + 3*index
            BotFixture.lock.withLock { BotFixture.updates = [callback(n,9),callback(n+1,7),callback(n+2,7)] }
            try await wait { BotFixture.lock.withLock { BotFixture.callbacks.count == 2*(index+1) } }
            let value = try? await grant.value
            precondition(allow ? value == false : value == nil)
            precondition(session.grant == nil)
        }
        precondition(BotFixture.lock.withLock { BotFixture.callbacks == ["Approved once","Expired","Denied","Expired"] })
        // Reply to a mapped result while another chat could be active. Use the
        // injected offline client, then replay the same update to verify offset handling.
        bot.result(id,text:"Earlier answer")
        try await wait { BotFixture.lock.withLock { BotFixture.sent.count == 4 } }
        var followUp = message(7)
        followUp["reply_to_message"] = ["message_id":4]
        followUp["text"] = "Follow up"
        let update:[String:Any] = ["update_id":8,"message":followUp]
        try await Task.sleep(for:.milliseconds(60))
        BotFixture.lock.withLock { BotFixture.updates = [update,update] }
        try await wait { session.chat.turns.count == 2 && !session.running }
        try await wait { BotFixture.lock.withLock { BotFixture.sent.count >= 6 } }
        precondition(session.chat.id == id && session.chat.turns.last?.question == "Follow up")
        precondition(prefs.integer(forKey:"tg.offset") == 9)
        let results = BotFixture.lock.withLock { BotFixture.sent.compactMap { $0["text"] as? String } }
        precondition(results.filter { $0 == "Offline answer" }.count == 1)
        // Restore a two-turn Richer chat whose last turn used a tool. The
        // ephemeral execution flag must not prevent another saved text turn.
        var transcript = session.chat.turns
        transcript[1].tools = [.init(name:"shell",status:"complete"),.init(name:"read",status:"complete")]
        let entry = try host.modelContainer!.mainContext.fetch(FetchDescriptor<HistoryEntry>()).first { $0.id == id }!
        let resumed = TaskSession(clientFactory:{ _,_ in LocalAnswer() })
        let restoredVM = InputViewModel(providerStore:store,library:host.skills,session:resumed,toolDefaults:prefs)
        resumed.restore(entry,turns:transcript,vm:restoredVM)
        host.inputController.browser.current = restoredVM
        let third = try resumed.makePlan(restoredVM,submitted:"Third")
        precondition(third.privateSession && resumed.privateTools && !resumed.temporary)
        for n in 3...5 {
            var msg = message(7)
            msg["text"] = "Turn \(n)"
            if n == 3 { msg["reply_to_message"] = ["message_id":4] }
            BotFixture.lock.withLock { BotFixture.updates = [["update_id":n+6,"message":msg]] }
            try await wait { resumed.chat.turns.count == n && !resumed.running }
            precondition(resumed.chat.id == id && resumed.chat.turns.last?.question == "Turn \(n)")
        }
        let server = host.nativeServers.first { $0.plugin == .richer }!
        let client = MCPClient(server)
        client.callerID = id
        client.host = host
        let catalog = try ToolCatalog.prepare(server.localCatalog!,client:client,start:0)
        precondition(catalog.filter { $0.1.name.hasPrefix("schedule_") }.count == 5)
        precondition(Schedule.tools.allSatisfy { $0.readOnly == ($0.name == "schedule_list") && $0.requiresConfirmation != $0.readOnly })
        func invoke(_ name:String,_ args:MCPClient.Object) async throws -> String {
            _ = try client.prepareAction(name,args)
            return try await client.performNative(name,args).text
        }
        for args:MCPClient.Object in [
            ["prompt":"clock","rule":"daily","previousResults":11],
            ["prompt":"clock","rule":"interval","minutes":10],
            ["prompt":"clock","rule":"interval","minutes":60,"recipient":8],
            ["prompt":"clock","rule":"custom","days":[8],"start":"2039-01-01 09:00"],
            ["prompt":"clock","rule":"once","start":"2001-01-01 09:00"]
        ] { precondition((try? client.prepareAction("schedule_create",args)) == nil) }
        _ = try await invoke("schedule_create",["prompt":"Local only","rule":"interval","minutes":60,"telegram":false])
        let local = host.schedules.items.first!
        let key = local.id.uuidString
        precondition(!local.telegram && local.next != nil)
        let info = try await invoke("schedule_list",[:])
        precondition(info.contains(key))
        _ = try await invoke("schedule_update",["id":key,"enabled":false,"previousResults":3])
        precondition(host.schedules.items.first?.resultCount == 3)
        precondition(host.schedules.items.first?.next == nil)
        _ = try await invoke("schedule_update",["id":key,"minutes":120,"enabled":true])
        precondition(host.schedules.items.first?.minutes == 120 && host.schedules.items.first?.next != nil)
        _ = try client.prepareAction("schedule_delete",["id":key])
        host.schedules.update(local)
        let stale = try? await client.performNative("schedule_delete",["id":key])
        precondition(stale == nil && host.schedules.items.count == 1)
        // No history container: a run must reach the existing host guard, never contact a provider.
        let isolated = Coordinator(providerStore:store,defaults:prefs)
        let isolatedServer = isolated.nativeServers.first { $0.plugin == .richer }!
        let run = try isolated.schedules.prepare(isolated,isolatedServer,id,"schedule_run",["id":key])
        let receipt = try await run.run()
        precondition(receipt.text.contains("history") && isolated.schedules.items.first?.next == local.next)
        isolated.schedules.stop()
        host.schedules.update(local)
        print("PASS: Mac Richer schedule catalog, list, create, pause, edit, resume, stale grant and invalid requests")
        try await Task.sleep(for:.milliseconds(150))
        var hourly = message(7)
        hourly["text"] = "每隔1小时返回一下本机时间"
        hourly["reply_to_message"] = ["message_id":4]
        BotFixture.lock.withLock { BotFixture.updates = [["update_id":12,"message":hourly]] }
        try await wait { resumed.grant != nil }
        precondition(host.schedules.items.count == 1 && resumed.grant!.title.contains("schedule_create"))
        let scoped = try await invoke("schedule_list",[:])
        precondition(!scoped.contains(key))
        precondition((try? client.prepareAction("schedule_delete",["id":key])) == nil)
        try await wait { BotFixture.lock.withLock { (BotFixture.sent.last?["text"] as? String)?.contains("schedule_create") == true } }
        let sent = BotFixture.lock.withLock { BotFixture.sent }
        let markup = sent.last!["reply_markup"] as! [String:Any]
        let token = (markup["inline_keyboard"] as! [[[String:String]]])[0][0]["callback_data"]!
        var reply = message(7)
        reply["message_id"] = sent.count
        try await Task.sleep(for:.milliseconds(80))
        BotFixture.lock.withLock { BotFixture.updates = [["update_id":13,"callback_query":["from":["id":7],"id":"13","message":reply,"data":token]]] }
        try await wait { !resumed.running && host.schedules.items.count == 2 }
        let remote = host.schedules.items.last!
        precondition(resumed.chat.turns.last?.tools?.last?.scheduleID == remote.id)
        precondition(remote.recipient == 7 && remote.telegram && remote.minutes == 60 && remote.prompt == "读取本机时间")
        _ = try await invoke("schedule_delete",["id":key])
        precondition(host.schedules.items.count == 1)
        host.schedules.update(remote,delete:true)
        print("PASS: Telegram natural language → discovery → Richer schedule_create → callback → paired schedule")
        for allow in [false,true] {
            let mac = TaskSession(clientFactory:{ _,_ in LocalAnswer() })
            let window = InputViewModel(providerStore:store,library:host.skills,session:mac,toolDefaults:prefs)
            window.pluginHost = host
            host.inputController.browser.current = window
            let plan = try mac.makePlan(window,submitted:"每隔1小时返回一下本机时间")
            mac.run(plan,store:store,context:host.modelContainer!.mainContext)
            try await wait { mac.grant != nil }
            precondition(host.schedules.items.isEmpty && mac.grant!.title.contains("schedule_create"))
            if allow { mac.allow(mac.grant!.id) } else { mac.skipPlugin(mac.grant!.id) }
            try await wait { !mac.running }
            precondition(host.schedules.items.count == (allow ? 1 : 0))
            if let job = host.schedules.items.first {
                let encoded = try JSONEncoder().encode(mac.chat.turns)
                let turns = try JSONDecoder().decode([ChatSession.Turn].self,from:encoded)
                guard var receipt = turns.last?.tools?.last else { throw TaskIssue("Missing schedule receipt") }
                precondition(ScheduleReceipt.matches(receipt) && receipt.scheduleID == job.id)
                receipt.scheduleID = nil
                precondition(ScheduleReceipt.matches(receipt))
                receipt.status = "unconfirmed"
                precondition(!ScheduleReceipt.matches(receipt))
                precondition(job.telegram && job.recipient == 7 && job.minutes == 60)
                host.schedules.update(job,delete:true)
            }
        }
        print("PASS: Mac natural language → Richer → denied / approved once")
        let tracked = InputViewModel(providerStore:store,library:host.skills,toolDefaults:prefs)
        host.inputController.browser.current = tracked
        tracked.session.running = true
        let trackedID = tracked.session.chat.id
        func command(_ number:Int,_ text:String) async throws -> [String:Any] {
            var m = message(7)
            m["text"] = text
            let count = BotFixture.lock.withLock { BotFixture.sent.count }
            BotFixture.lock.withLock { BotFixture.updates = [["update_id":number,"message":m]] }
            try await wait { BotFixture.lock.withLock { BotFixture.sent.count > count } }
            return BotFixture.lock.withLock { BotFixture.sent.last! }
        }
        let active = try await command(14,"/tasks")
        precondition((active["text"] as! String).contains(String(trackedID.uuidString.prefix(8))))
        tracked.session.temporary = true
        let hidden = try await command(15,"/tasks")
        precondition((hidden["text"] as! String).contains("No active tasks"))
        tracked.session.temporary = false
        tracked.session.running = false
        let done = try await command(16,"/tasks")
        precondition((done["text"] as! String).contains("Finished tasks"))
        let context = host.modelContainer!.mainContext
        let row = HistoryEntry(id:UUID(),kind:.agent,originalText:"Query fixture",resultText:"Result fixture",modeOrTargetLang:"",providerLabel:"Local",modelID:"test")
        context.insert(row)
        try context.save()
        let list = try await command(17,"/chats")
        let content = list["text"] as! String
        precondition(content.contains("Query fixture") && !content.contains("Result fixture"))
        let keyboard = list["reply_markup"] as! [String:Any]
        let data = (keyboard["inline_keyboard"] as! [[[String:String]]])[0][0]["callback_data"]!
        precondition(data == "chat:"+row.id.uuidString)
        func tap(_ number:Int,_ action:String) async throws {
            let n = BotFixture.lock.withLock { BotFixture.callbacks.count }
            BotFixture.lock.withLock { BotFixture.updates = [["update_id":number,"callback_query":["from":["id":7],"id":String(number),"message":message(7),"data":action]]] }
            try await wait { BotFixture.lock.withLock { BotFixture.callbacks.count > n } }
        }
        try await tap(18,data)
        precondition(BotFixture.lock.withLock { (BotFixture.sent.last!["text"] as! String).contains("Result fixture") })
        let first = ChatSession.Turn(id:UUID(),question:"q",attachments:[],skill:"Ask",skillID:"free",model:"test",target:"",answer:"Saved result")
        let later = ChatSession.Turn(id:UUID(),question:"q",attachments:[],skill:"Ask",skillID:"free",model:"test",target:"",answer:"Newer private result")
        row.transcript = try JSONEncoder().encode([first,later])
        try context.save()
        var privateJob = Schedule(prompt:"private")
        privateJob.history = [.init(id:row.id,date:.now)]
        var failed = privateJob
        failed.telegram = true
        failed.recipient = 7
        failed.failedTurnID = first.id
        failed.status = "Completed · Delivery failed"
        host.schedules.update(failed)
        await bot.resend(failed)
        precondition(BotFixture.lock.withLock { BotFixture.sent.last?["text"] as? String == first.answer })
        precondition(host.schedules.items.contains { $0.id == failed.id && $0.status == "Completed" && $0.failedTurnID == nil })
        host.schedules.update(privateJob)
        let count = BotFixture.lock.withLock { BotFixture.sent.count }
        await bot.resend(failed)
        precondition(BotFixture.lock.withLock { BotFixture.sent.count == count })
        let filtered = try await command(19,"/chats")
        precondition(!(filtered["text"] as! String).contains("Query fixture"))
        try await tap(20,data)
        precondition(BotFixture.lock.withLock { BotFixture.callbacks.last == "Unavailable" })
        host.schedules.update(privateJob,delete:true)
        precondition(!bot.visible(row.id) && ScheduleService(host,defaults:prefs).retiredLogs.contains(row.id))
        context.delete(row)
        try context.save()
        try await tap(21,data)
        precondition(BotFixture.lock.withLock { BotFixture.callbacks.last == "Unavailable" })
        try await tap(22,"history:"+id.uuidString+":0")
        precondition(BotFixture.lock.withLock { (BotFixture.sent.last!["text"] as! String).contains("Offline answer") })
        try await tap(23,"continue:"+id.uuidString)
        precondition(BotFixture.lock.withLock { BotFixture.callbacks.last == "Next message continues this chat." })
        tracked.session.running = true
        try await tap(24,"task:"+trackedID.uuidString)
        let actions = BotFixture.lock.withLock { BotFixture.sent.last!["reply_markup"] as! [String:Any] }
        let stop = (actions["inline_keyboard"] as! [[[String:String]]])[0][1]["callback_data"]!
        precondition(stop.utf8.count <= 64)
        tracked.session.running = false
        tracked.session.running = true
        try await tap(25,stop)
        precondition(tracked.session.running && BotFixture.lock.withLock { BotFixture.callbacks.last == "Expired" })
        tracked.session.running = false
        var newest:HistoryEntry?
        for i in 0..<100 {
            let r = HistoryEntry(id:UUID(),kind:.agent,originalText:"Row \(i)",resultText:"answer",modeOrTargetLang:"",providerLabel:"Local",modelID:"test")
            r.displayTitle = r.originalText
            r.timestamp = .now.addingTimeInterval(Double(i+1))
            context.insert(r)
            newest = r
        }
        try context.save()
        let page = try await command(26,"/chats")
        precondition((page["text"] as! String).contains("Row 99") && !(page["text"] as! String).contains("Row 89"))
        try await tap(27,"chats:10")
        precondition(BotFixture.lock.withLock { (BotFixture.sent.last!["text"] as! String).contains("Row 89") })
        let deleted = newest!.id
        context.delete(newest!)
        try context.save()
        try await tap(28,"chat:"+deleted.uuidString)
        precondition(BotFixture.lock.withLock { BotFixture.callbacks.last == "Unavailable" })
        let pageStart = ContinuousClock.now
        for _ in 0..<100 {
            let rows = try await SessionSummary.page(host.modelContainer!,query:"",limit:11,recent:true)
            precondition(rows.count == 11)
        }
        print("100 recent chat pages (11 metadata rows each)",pageStart.duration(to:.now))
        print("PASS: tasks, stale stop, temporary exclusion, saved chat, history, paging, private schedule and deleted callback")
        try await checkFixedLog(host,prefs,model)
        let png = Data(base64Encoded:"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
        bot.result(id,text:"Photo fixture",pictures:[png,Data([0])])
        try await wait { BotFixture.lock.withLock { BotFixture.sent.last?["text"] as? String == "Image unavailable. Open Richer on Mac." } }
        precondition(BotFixture.lock.withLock { BotFixture.sent.filter { $0["photo"] != nil }.count == 1 })
        print("PASS: Telegram PNG multipart, invalid image fallback")
        resumed.temporary = true
        precondition((try? host.runAway("blocked",continuing:restoredVM,destination:model.scheduleKey,telegram:true)) == nil)
        print("Away tests passed")
    }
}

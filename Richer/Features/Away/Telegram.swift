import Foundation
import AppKit
import Network
import os
import Observation
import SwiftData

struct TelegramUpdate: Decodable {
    struct User: Decodable { let id:Int64 }
    struct Chat: Decodable { let id:Int64; let type:String }
    struct Reply: Decodable { let message_id:Int }
    struct Message: Decodable {
        let message_id:Int
        let chat:Chat
        let from:User?
        let date:TimeInterval
        let text:String?
        let reply_to_message:Reply?
    }
    struct Callback: Decodable {
        let id:String
        let from:User
        let message:Message?
        let data:String?
    }
    let update_id:Int
    let message:Message?
    let callback_query:Callback?

    func sender(now:Date) -> Int64? {
        guard let m = callback_query?.message ?? message, m.chat.type == "private",
              let user = callback_query?.from.id ?? m.from?.id, user > 0, user == m.chat.id else { return nil }
        if callback_query == nil && !(-30...600).contains(now.timeIntervalSince1970 - m.date) { return nil }
        return user
    }
}

private struct BotResponse<T:Decodable>: Decodable { let result:T }
// Do not surface URLSession descriptions: the request path includes the bot token.
struct BotFailure:Error {
    let status:String
    let retryAfter:Int?
    init(_ code:Int, retryAfter:Int? = nil) {
        switch code {
        case 401,404: status = "Invalid bot token"
        case 403: status = "Bot access denied"
        case 409: status = "Polling conflict · Check other clients or webhook"
        case 429: status = "Rate limited · Retrying"
        default: status = "Telegram unavailable · Retrying"
        }
        self.retryAfter = code == 429 ? max(1,retryAfter ?? 30) : nil
    }
    static func message(_ error:Error) -> String {
        if let failure = error as? BotFailure { return failure.status }
        if let url = error as? URLError {
            return url.code == .timedOut ? "Connection timed out · Retrying" : "Network unavailable · Retrying"
        }
        return "Unexpected response · Retrying"
    }
}
final class BotAPI {
    let token:String
    let session:URLSession
    init(_ token:String, config:URLSessionConfiguration = .ephemeral) {
        self.token = token
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 65
        session = URLSession(configuration:config)
    }
    func call<T:Decodable>(_ method:String,_ body:[String:Any],photo:Data? = nil) async throws -> T {
        guard let url = URL(string:"https://api.telegram.org/bot" + token + "/" + method) else { throw URLError(.badURL) }
        var request = URLRequest(url:url)
        request.httpMethod = "POST"
        if let photo {
            // Richer's rendered answer images are bounded PNGs. Never resolve paths or URLs.
            guard method == "sendPhoto", let recipient = body["chat_id"] as? Int64,
                  photo.count <= 10_000_000, photo.starts(with:[137,80,78,71,13,10,26,10])
            else { throw URLError(.cannotDecodeContentData) }
            let boundary = UUID().uuidString
            var payload = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"chat_id\"\r\n\r\n\(recipient)\r\n".utf8)
            payload.append(contentsOf:"--\(boundary)\r\nContent-Disposition: form-data; name=\"photo\"; filename=\"answer.png\"\r\nContent-Type: image/png\r\n\r\n".utf8)
            payload.append(photo)
            payload.append(contentsOf:"\r\n--\(boundary)--\r\n".utf8)
            request.setValue("multipart/form-data; boundary=" + boundary,forHTTPHeaderField:"Content-Type")
            request.httpBody = payload
        } else {
            request.setValue("application/json",forHTTPHeaderField:"Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject:body)
        }
        let (data,response) = try await session.data(for:request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else {
            let info = (try? JSONSerialization.jsonObject(with:data)) as? [String:Any]
            let parameters = info?["parameters"] as? [String:Any]
            throw BotFailure(code,retryAfter:parameters?["retry_after"] as? Int)
        }
        return try JSONDecoder().decode(BotResponse<T>.self,from:data).result
    }
}

@Observable @MainActor final class TelegramService {
    private weak var owner:Coordinator?
    private let defaults:UserDefaults
    var defaultScheduleDelivery:Bool { defaults.bool(forKey:"tg.enabled") && recipient != nil }

    private var account:String {
        guard let slot = defaults.string(forKey:"tg.slot"), let id = UUID(uuidString:slot) else {
            return "richer.telegram.bot"
        }
        return "richer.telegram.bot." + id.uuidString
    }
    private(set) var needsCredential = false
    private var api:BotAPI?
    @ObservationIgnored private var poll:Task<Void,Never>?
    private(set) var recipient:Int64?
    private(set) var candidate:Int64?
    private(set) var code = ""
    private var expiry = Date.distantPast
    private(set) var status = "Disconnected"
    private(set) var lastContact:Date?
    private(set) var canRetry = false
    private(set) var deliveryFailed = false
    @ObservationIgnored private var backoff:Task<Void,Never>?
    // One bounded, short-lived snapshot. Recheck store membership before every use.
    @ObservationIgnored private var cachedTurns:(id:UUID, stamp:Date, expires:Date, turns:[TextTurn])?
    private(set) var resending = Set<UUID>()
    private var current:UUID?

    func retryNow() {
        guard canRetry else { return }
        canRetry = false
        backoff?.cancel()
    }

    // Reuse the existing poll loop. Network and wake observers only exist during backoff.
    private func waitToRetry(_ seconds:Int, network:Bool, manual:Bool) async {
        let wait = Task<Void,Never> { try? await Task.sleep(for:.seconds(seconds)) }
        backoff = wait
        canRetry = manual
        let monitor = network ? NWPathMonitor() : nil
        let center = NSWorkspace.shared.notificationCenter
        let wake = network ? center.addObserver(forName:NSWorkspace.didWakeNotification,object:nil,queue:.main) { _ in wait.cancel() } : nil
        if let monitor {
            let queue = DispatchQueue(label:"Richer.reconnect")
            let offline = OSAllocatedUnfairLock(initialState:false)
            monitor.pathUpdateHandler = { path in
                offline.withLock { value in
                    if value && path.status == .satisfied { wait.cancel() }
                    value = path.status != .satisfied
                }
            }
            monitor.start(queue:queue)
        }
        await withTaskCancellationHandler { await wait.value } onCancel: { wait.cancel() }
        monitor?.cancel()
        if let wake { center.removeObserver(wake) }
        guard !Task.isCancelled else { return }
        backoff = nil
        canRetry = false
    }
    private var links:[Int:UUID] = [:]
    private struct Ticket {
        let grant:UUID
        let nonce = UUID().uuidString
        let expires = Date.now.addingTimeInterval(600)
        var message:Int?
    }
    private var tickets:[UUID:Ticket] = [:]
    let approvalNotices = ApprovalNotifications()
    private var interpreting = false
    private var proposal:(item:Schedule,until:Date)?
    init(_ owner:Coordinator,defaults:UserDefaults) {
        self.owner = owner
        self.defaults = defaults
        needsCredential = CommandLine.arguments.contains("--repair-telegram") && defaults.bool(forKey:"tg.enabled")
        if needsCredential { status = "Pair Telegram again" }
        recipient = defaults.string(forKey:"tg.user").flatMap(Int64.init)
        for key in ["tg.mode","tg.chats","tg.macUser","tg.approve","tg.remote","tg.schedules"]
            where defaults.object(forKey:key) != nil {
            defaults.removeObject(forKey:key)
        }
        if recipient != nil, let data = defaults.data(forKey:"tg.links"),
           let saved = try? JSONDecoder().decode([Int:UUID].self,from:data) { links = saved }
    }

    func connect(_ token:String) {
        let value = token.trimmingCharacters(in:.whitespacesAndNewlines)
        // Never overwrite a credential after a failed Keychain access. A new
        // token requires a fresh pairing before accepting remote requests.
        let slot = UUID().uuidString
        guard value.range(of:"^[0-9]+:[a-zA-Z0-9_-]+$",options:.regularExpression) != nil,
              KeychainStore.shared.save(value,account:"richer.telegram.bot." + slot) else { status = "Invalid token or Keychain error"; return }
        reset()
        defaults.set(slot,forKey:"tg.slot")
        defaults.set(true,forKey:"tg.enabled")
        start()
    }
    private func reset() {
        stop()
        recipient = nil
        for key in ["tg.links","tg.user","tg.offset","tg.enabled"] { defaults.removeObject(forKey:key) }
    }
    func disconnect() {
        reset()
        if !KeychainStore.shared.delete(account:account) { status = "Remove bot token in Keychain" }
        defaults.removeObject(forKey:"tg.slot")
    }
    func stop() {
        needsCredential = false
        backoff?.cancel()
        backoff = nil
        canRetry = false
        lastContact = nil
        deliveryFailed = false
        poll?.cancel()
        poll = nil
        api?.session.invalidateAndCancel()
        api = nil
        approvalNotices.stop()
        tickets.removeAll()
        links.removeAll()
        cachedTurns = nil
        current = nil
        proposal = nil
        code = ""
        candidate = nil
        status = "Disconnected"
    }
    func pair() {
        guard recipient == nil else { return }
        code = String(Int.random(in:10000000...99999999))
        expiry = .now.addingTimeInterval(300)
        candidate = nil
    }
    func confirm() {
        guard let candidate, expiry > .now, recipient == nil else { pair(); return }
        recipient = candidate
        defaults.set(String(candidate),forKey:"tg.user")
        self.candidate = nil
        code = ""
        test()
    }
    func start() {
        guard poll == nil, defaults.bool(forKey:"tg.enabled") else { return }
        needsCredential = false
        status = "Reading bot token from Keychain…"
        poll = Task { [weak self,account] in
            let token = await Task.detached { KeychainStore.shared.read(account:account) }.value
            guard let self, !Task.isCancelled else { return }
            guard let token else { self.status = "Could not read bot token"; self.needsCredential = true; self.poll = nil; return }
            await self.listen(BotAPI(token))
        }
    }

    func listen(_ bot:BotAPI) async {
        self.status = "Connecting…"
        self.api = bot
        if self.recipient == nil { self.pair() }
        var delay = 2
        while !Task.isCancelled {
            do {
                let batch:[TelegramUpdate] = try await bot.call("getUpdates",[
                    "offset":self.defaults.integer(forKey:"tg.offset"),"timeout":50,"limit":20,
                    "allowed_updates":["message","callback_query"]])
                guard self.api === bot else { return }
                self.status = "Connected"
                lastContact = .now
                delay = 2
                for update in batch {
                    guard self.api === bot else { return }
                    guard update.update_id >= self.defaults.integer(forKey:"tg.offset") else { continue }
                    self.defaults.set(update.update_id+1,forKey:"tg.offset")
                    await self.receive(update,bot)
                }
            } catch {
                guard self.api === bot else { return }
                self.status = BotFailure.message(error)
                let rateLimit = (error as? BotFailure)?.retryAfter
                await waitToRetry(rateLimit ?? delay, network:error is URLError,manual:rateLimit == nil)
                guard self.api === bot, !Task.isCancelled else { return }
                self.status = "Connecting…"
                delay = min(120,delay*2)
            }
        }
    }

    private func send(_ text:String, chat:UUID? = nil, buttons:[[String:String]] = [], photo:Data? = nil) async -> Int? {
        guard let api, let recipient else { return nil }
        var body:[String:Any] = ["chat_id":recipient,"text":text,"link_preview_options":["is_disabled":true]]
        if !buttons.isEmpty { body["reply_markup"] = ["inline_keyboard":stride(from:0,to:buttons.count,by:5).map { Array(buttons[$0..<min($0+5,buttons.count)]) }] }
        do {
            let result:TelegramUpdate.Reply = try await api.call(photo == nil ? "sendMessage" : "sendPhoto",body,photo:photo)
            guard self.api === api else { return nil }
            if let chat {
                if links.count >= 256, let first = links.keys.min() { links[first] = nil }
                links[result.message_id] = chat
                if let data = try? JSONEncoder().encode(links) { defaults.set(data,forKey:"tg.links") }
            }
            return result.message_id
        } catch { if self.api === api { deliveryFailed = true }; return nil }
    }
    func test() {
        result(nil,text:"Richer connected. Send /help for commands.") { [weak self] sent in
            self?.deliveryFailed = !sent
        }
    }
    func result(_ chat:UUID?,text:String,pictures:[Data] = [], completion:((Bool)->Void)? = nil) {
        guard let api, recipient != nil else { completion?(false); return }
        Task {
            var sent = false
            defer { completion?(self.api === api && sent) }
            var remaining = text[...]
            for part in 1...8 where !remaining.isEmpty {
                guard self.api === api else { return }
                let chunk = remaining.prefix(1800)
                remaining = remaining.dropFirst(chunk.count)
                let suffix = part == 8 && !remaining.isEmpty ? "\n… Open Richer for the rest." : ""
                guard await send(String(chunk)+suffix,chat:chat) != nil else { return }
            }
            for photo in pictures.prefix(4) {
                guard self.api === api else { return }
                if await send("",chat:chat,photo:photo) == nil {
                    guard self.api === api else { return }
                    _ = await send("Image unavailable. Open Richer on Mac.",chat:chat)
                    return
                }
            }
            sent = text.isEmpty ? !pictures.isEmpty : true
        }
    }
    func clearGrant(_ chat:UUID) {
        approvalNotices.cancel(chat)
        guard let ticket = tickets.removeValue(forKey:chat), let message = ticket.message else { return }
        retire(message)
    }
    private func retire(_ message:Int) {
        guard let api, let recipient else { return }
        Task {
            let _:TelegramUpdate.Reply? = try? await api.call("editMessageText",[
                "chat_id":recipient,"message_id":message,"text":"Approval closed · Check Mac for details."])
        }
    }
    func approval(_ chat:UUID,_ grant:ToolGrant) {
        guard let api, recipient != nil else { return }
        let text = "Approval required · \(chat.uuidString.prefix(8))\n\(grant.title)\n\(grant.destination)\n\(grant.detail)"
        guard text.utf16.count <= 3800,
              !text.unicodeScalars.contains(where:{ $0.properties.isBidiControl }) else { result(chat,text:"Approval required. Review on Mac."); return }
        let ticket = Ticket(grant:grant.id)
        tickets[chat] = ticket
        Task {
            guard self.api === api, tickets[chat]?.nonce == ticket.nonce else { return }
            let buttons = [["text":"Allow once","callback_data":"a"+ticket.nonce],
                           ["text":"Deny","callback_data":"d"+ticket.nonce]]
            guard let message = await send(text,chat:chat,buttons:buttons), self.api === api else { return }
            if tickets[chat]?.nonce == ticket.nonce { tickets[chat]?.message = message }
            else { retire(message) }
        }
    }

    private func callback(_ cb:TelegramUpdate.Callback) -> String {
        guard let owner, let data = cb.data else { return "Expired" }
        if !owner.schedules.needsRecovery, let draft = proposal, draft.until > .now, data == "save"+draft.item.id.uuidString,
           draft.item.next ?? .distantPast > .now,
           owner.providerStore.activeProvider?.scheduleKey == draft.item.destination {
            proposal = nil
            owner.schedules.update(draft.item)
            return "Scheduled"
        }
        guard let action = data.first, action == "a" || action == "d",
              let (chat,ticket) = tickets.first(where:{ $0.value.nonce == data.dropFirst() }),
              ticket.message != nil, ticket.message == cb.message?.message_id, ticket.expires > .now,
              let session = owner.liveSessions.first(where:{ $0.session.chat.id == chat })?.session,
              owner.canMonitor(session), session.grant?.id == ticket.grant else { return "Expired" }
        tickets[chat] = nil
        if action == "a" { session.allow(ticket.grant,remember:false) }
        else { session.stop() }
        if let message = ticket.message { retire(message) }
        return action == "a" ? "Approved once" : "Denied"
    }

    private func receive(_ update:TelegramUpdate,_ bot:BotAPI) async {
        guard let owner, let user = update.sender(now:.now) else { return }
        if recipient == nil {
            if !code.isEmpty, expiry > .now, update.message?.text == code { candidate = user; code = "" }
            return
        }
        guard user == recipient else { return }
        if let cb = update.callback_query {
            let answer = await browse(cb,owner,bot) ?? callback(cb)
            let _:Bool? = try? await bot.call("answerCallbackQuery",["callback_query_id":cb.id,"text":answer])
            return
        }
        guard let message = update.message, let text = message.text?.trimmingCharacters(in:.whitespacesAndNewlines),
              !text.isEmpty else { return }
        if text == "/new" { current = nil; result(nil,text:"Next message starts a new chat."); return }
        if text == "/chats" { await chats(owner,bot,offset:0); return }
        if text == "/tasks" { await tasks(owner,offset:0); return }
        if text == "/schedule" || text.hasPrefix("/schedule ") || text.hasPrefix("/pause ") {
            await scheduleCommand(text,owner,bot)
            return
        }
        let reply = message.reply_to_message
        let id = reply.flatMap { links[$0.message_id] } ?? (reply == nil ? current : nil)
        if reply != nil && id == nil { result(nil,text:"Unknown reply. Use /new."); return }
        if text == "/stop" || text.hasPrefix("/stop ") {
            let prefix = String(text.dropFirst(6)).uppercased()
            let matches = owner.liveSessions.filter {
                let key = $0.session.chat.id
                return $0.session.running && owner.canMonitor($0.session) &&
                    (prefix.isEmpty ? key == id : prefix.count == 8 && key.uuidString.hasPrefix(prefix))
            }
            if matches.count == 1 { matches[0].session.stop() }
            else { result(nil,text:"Reply /stop to a running task or use /stop ID.") }
            return
        }
        if text.hasPrefix("/") { result(nil,text:"/new · /chats · /tasks · /stop · /schedule [request] · /pause ID\nReply to a result to continue."); return }
        do {
            let vm:InputViewModel?
            if let id {
                guard visible(id) else { throw TaskIssue("Unavailable") }
                vm = try await owner.remoteSession(id)
                guard visible(id), vm?.session.running == true || entry(id) != nil else { throw TaskIssue("Unavailable") }
            } else { vm = nil }
            guard api === bot, recipient == user else { return }
            if let vm {
                if vm.session.running { result(id,text:"This chat is still running. Wait for the result or use /new."); return }
                if !vm.inputText.isEmpty || !vm.session.materials.items.isEmpty {
                    result(id,text:"There is a draft on Mac. Finish it there or use /new."); return
                }
            }
            guard let model = vm?.session.provider(owner.providerStore) ?? owner.providerStore.activeProvider else { throw LLMError.noActiveProvider }
            let chat = try owner.runAway(text,continuing:vm,destination:model.scheduleKey,telegram:true)
            current = chat
            result(chat,text:"Working · \(chat.uuidString.prefix(8))")
        } catch { result(nil,text:"Cannot start. Check history, model and pending work on Mac, or use /new.") }
    }
}

extension TelegramService {
    private func scheduleCommand(_ text:String,_ owner:Coordinator,_ bot:BotAPI) async {
        let service = owner.schedules
        guard !service.needsRecovery else { result(nil,text:"Restore schedules on Mac first."); return }
        let jobs = service.items.filter { $0.telegram && $0.recipient == recipient }
        if text == "/schedule" {
            result(nil,text:jobs.isEmpty ? "Use /schedule followed by your request." : jobs.prefix(30).map {
                "\($0.id.uuidString.prefix(8)) · \($0.prompt.prefix(60)) · \($0.summary)"
            }.joined(separator:"\n"))
        } else if text.hasPrefix("/pause ") {
            let key = text.dropFirst(7).uppercased()
            let matches = jobs.filter { $0.id.uuidString.prefix(8) == key }
            guard matches.count == 1, var item = matches.first else { result(nil,text:"Unknown schedule."); return }
            item.enabled = false
            item.next = nil
            service.update(item)
            result(nil,text:"Paused.")
        } else {
            guard !interpreting else { result(nil,text:"A schedule request is already in progress."); return }
            interpreting = true
            proposal = nil
            Task {
                defer { interpreting = false }
                do {
                    var item = try await Schedule.parse(String(text.dropFirst(10)),store:owner.providerStore)
                    guard api === bot, recipient != nil, let model = owner.providerStore.activeProvider,
                          model.scheduleKey == item.destination else { return }
                    item.telegram = true
                    item.recipient = recipient
                    proposal = (item,.now.addingTimeInterval(300))
                    _ = await send("\(item.summary) · Mac local time\n\(model.destination) → Telegram\n\(item.prompt)",
                        buttons:[["text":"Create schedule","callback_data":"save"+item.id.uuidString]])
                } catch { if api === bot { result(nil,text:"Could not parse. Include a time and a task.") } }
            }
        }
    }
}

extension TelegramService {
    func visible(_ id:UUID) -> Bool {
        guard let owner, let recipient, !owner.schedules.needsRecovery, !owner.schedules.retiredLogs.contains(id), !HistoryWriter.offline, HistoryWriter.savesChats,
              !owner.pendingDeletion.contains(id),
              !owner.liveSessions.contains(where:{ $0.session.chat.id == id && $0.session.temporary })
        else { return false }
        return !owner.schedules.items.contains { job in
            (!job.telegram || job.recipient != recipient) && job.history.contains { $0.id == id }
        }
    }

    private struct TextTurn:Decodable { let id:UUID?; let question:String; let answer:String }

    // Look up the exact saved answer. A later turn in this log may be private.
    func resend(_ job:Schedule) async {
        guard let api, let recipient, job.telegram, job.recipient == recipient,
              let turn = job.failedTurnID, let id = job.history.first?.id,
              let row = entry(id), let data = row.transcript, resending.insert(job.id).inserted else {
            deliveryFailed = true
            return
        }
        let stamp = row.timestamp
        defer { resending.remove(job.id) }
        let turns = try? await Self.decodeTurns(data)
        guard self.api === api, self.recipient == recipient, owner?.schedules.items.contains(job) == true,
              entry(id)?.timestamp == stamp, let answer = turns?.first(where:{ $0.id == turn })?.answer,
              !answer.isEmpty else { deliveryFailed = true; return }
        let ok = await withCheckedContinuation { resume in
            result(id,text:answer) { resume.resume(returning:$0) }
        }
        if ok { owner?.schedules.resent(job) }
    }
    private var cutoff:Date {
        let days = UserDefaults.standard.integer(forKey:HistoryWriter.retentionKey)
        return days > 0 ? Calendar.current.date(byAdding:.day,value:-days,to:.now) ?? .now : .distantPast
    }

    private func entry(_ id:UUID) -> HistoryEntry? {
        guard visible(id), let context = owner?.modelContainer?.mainContext else { return nil }
        var query = FetchDescriptor<HistoryEntry>(predicate:#Predicate { $0.id == id })
        query.fetchLimit = 1
        guard let row = try? context.fetch(query).first, !row.isDeleted, row.timestamp > cutoff else { return nil }
        return row
    }

    private func button(_ label:String,_ data:String) -> [String:String] {
        ["text":label,"callback_data":data]
    }

    private func title(_ text:String) -> String {
        let line = String(text.prefix(60)).replacingOccurrences(of:"\n",with:" ")
        return line.isEmpty ? "Richer" : line
    }

    private func state(_ session:TaskSession) -> String {
        if session.grant != nil { return "Needs approval" }
        return "Running · \(Int(-session.startedAt.timeIntervalSinceNow))s · \(title(session.activityTitle))"
    }

    private func tasks(_ owner:Coordinator,offset:Int) async {
        let active = owner.liveSessions.map(\.session).filter { $0.running && owner.canMonitor($0) }
            .sorted { $0.startedAt > $1.startedAt }
        var lines = [String](), buttons = [[String:String]]()
        for (index,session) in active.dropFirst(offset).prefix(10).enumerated() {
            let id = session.chat.id.uuidString
            lines.append("\(index+1). \(title(session.chat.pending?.question ?? session.chat.turns.last?.question ?? "")) · \(id.prefix(8))\n\(state(session))")
            buttons.append(button(String(index+1),"task:"+id))
        }
        if active.count > offset+10 { buttons.append(button("Next →","tasks:\(offset+10)")) }
        if lines.isEmpty { lines.append("No active tasks. Finished tasks leave this list. Use /chats for saved results.") }
        _ = await send(lines.joined(separator:"\n\n"),buttons:buttons)
    }

    private func chats(_ owner:Coordinator,_ bot:BotAPI,offset:Int) async {
        guard let db = owner.modelContainer, HistoryWriter.savesChats, !HistoryWriter.offline else {
            result(nil,text:"Saved history unavailable."); return
        }
        do {
            let rows = try await SessionSummary.page(db,query:"",limit:11,offset:offset,recent:true)
            guard api === bot, owner.modelContainer === db else { return }
            let live = owner.liveSessions.map(\.session)
            let oldest = cutoff
            var lines = ["Recent chats"], buttons = [[String:String]]()
            for row in rows.prefix(10) where row.date > oldest && visible(row.id) {
                let n = buttons.count+1
                let active = live.first { $0.chat.id == row.id && $0.running && owner.canMonitor($0) }
                let status = active.map(state) ?? "Saved"
                lines.append("\(n). \(title(row.title))\n\(status) · \(row.date.formatted(date:.abbreviated,time:.shortened))")
                buttons.append(button(String(n),"chat:"+row.id.uuidString))
            }
            if buttons.isEmpty { lines.append("No available chats on this page.") }
            if offset >= 10 { buttons.append(button("← Previous","chats:\(offset-10)")) }
            if rows.count > 10 && rows[10].date > oldest { buttons.append(button("Next →","chats:\(offset+10)")) }
            _ = await send(lines.joined(separator:"\n\n"),buttons:buttons)
        } catch { if api === bot { result(nil,text:"History unavailable.") } }
    }

    // Navigation is read-only. Only an explicit reply or Continue selects a destination.
    private func browse(_ cb:TelegramUpdate.Callback,_ owner:Coordinator,_ bot:BotAPI) async -> String? {
        guard let data = cb.data, data.contains(":") else { return nil }
        let parts = data.components(separatedBy:":")
        let action = parts[0], key = parts[1]
        if let offset = Int(key), (0...1_000_000).contains(offset) {
            if action == "chats" { await chats(owner,bot,offset:offset); return "" }
            if action == "tasks" { await tasks(owner,offset:offset); return "" }
        }
        guard let id = UUID(uuidString:key), visible(id) else { return "Unavailable" }
        if let run = owner.liveSessions.first(where:{ $0.session.chat.id == id && $0.session.running })?.session {
            guard owner.canMonitor(run) else { return "Unavailable" }
            let stamp = String(Int64(run.startedAt.timeIntervalSince1970 * 1000000))
            if action == "stop" {
                guard parts.last == stamp else { return "Expired" }
                run.stop()
                return "Stopped"
            }
            guard action == "task" || action == "chat" || action == "review" else { return "Running" }
            if let grant = run.grant, action == "review" {
                clearGrant(id)
                approval(id,grant)
                return "Review the new approval request."
            }
            _ = await send("\(title(run.chat.pending?.question ?? run.chat.turns.last?.question ?? ""))\n\(state(run))",
                buttons:[run.grant == nil ? button("Refresh","task:"+key) : button("Review","review:"+key),
                         button("Stop","stop:"+key+":"+stamp)])
            return ""
        }
        guard let row = entry(id) else { return "Unavailable" }
        if action == "continue" { current = id; return "Next message continues this chat." }
        var body = row.resultText
        var buttons = [button("Continue","continue:"+key),button("Chats","chats:0")]
        if action == "history" {
            guard let index = Int(parts.last ?? ""), let bytes = row.transcript else { return "Unavailable" }
            let stamp = row.timestamp
            let turns:[TextTurn]
            if let cachedTurns, cachedTurns.id == id, cachedTurns.stamp == stamp, cachedTurns.expires > .now {
                turns = cachedTurns.turns
            } else {
                guard let decoded = try? await Self.decodeTurns(bytes), api === bot, entry(id)?.timestamp == stamp else { return "Unavailable" }
                turns = decoded
                cachedTurns = nil
                if bytes.count <= 1_000_000 {
                    let expiry = Date.now.addingTimeInterval(60)
                    cachedTurns = (id,stamp,expiry,turns)
                    DispatchQueue.main.asyncAfter(deadline:.now()+60) { [weak self] in
                        if self?.cachedTurns?.expires == expiry { self?.cachedTurns = nil }
                    }
                }
            }
            guard turns.indices.contains(index) else { return "Unavailable" }
            body = turns[index].question+"\n\n"+turns[index].answer
            if index > 0 { buttons.insert(button("Earlier","history:"+key+":\(index-1)"),at:0) }
        } else if action == "chat" || action == "task" {
            if let count = row.turnCount, count > 0 {
                buttons.insert(button("History","history:"+key+":\(count-1)"),at:0)
            }
        } else { return "Expired" }
        let header = title(row.customTitle ?? row.displayTitle ?? row.originalText)
        if body.isEmpty { body = "No saved text. Open Richer on Mac for attachments." }
        let excerpt = String(body.prefix(1750))
        let suffix = body.utf8.count > excerpt.utf8.count ? "\n… Open Richer for more." : ""
        _ = await send(header+"\n\n"+excerpt+suffix,chat:id,buttons:buttons)
        return ""
    }

    private nonisolated static func decodeTurns(_ data:Data) async throws -> [TextTurn] {
        try JSONDecoder().decode([TextTurn].self,from:data)
    }
}

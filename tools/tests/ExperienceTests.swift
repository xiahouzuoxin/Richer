import AppKit
import SwiftUI
import CryptoKit
import SwiftData
@testable import Richer

@main @MainActor struct ExperienceTests {
    private struct StopFixture: LLMClient {
        func stream(_ request:LLMRequest) -> AsyncThrowingStream<TextDelta,Error> {
            AsyncThrowingStream { stream in
                if request.messages.last?.content == "interrupt" {
                    stream.yield(.init(text:"partial"))
                    Task {
                        try? await Task.sleep(for:.milliseconds(300))
                        stream.yield(.init(text:"late"))
                        stream.finish()
                    }
                } else {
                    if request.messages.last?.content == "next" {
                        let last = request.messages.suffix(3).map(\.content)
                        precondition(last[0] == "interrupt" && last[1].hasSuffix("] [Stopped by user] partial") && last[2] == "next")
                    }
                    stream.yield(.init(text:"second"))
                    stream.finish()
                }
            }
        }
    }

    static func checkStoppedTurn() async throws {
        let suite = UUID().uuidString
        let prefs = UserDefaults(suiteName:suite)!
        defer { prefs.removePersistentDomain(forName:suite) }
        let store = ProviderStore(defaults:prefs)
        let model = ProviderConfig(id:UUID(),kind:.ollama,label:"Fixture",baseURL:"https://remote.invalid",defaultModel:"mock",keychainKeyId:nil)
        store.add(model)
        let db = try ModelContainer(for:HistoryEntry.self,configurations:ModelConfiguration(isStoredInMemoryOnly:true))
        for temporary in [true,false] {
            let session = TaskSession(clientFactory:{_,_ in StopFixture()})
            let vm = InputViewModel(providerStore:store,library:SkillLibrary(defaults:prefs),session:session,toolDefaults:prefs)
            session.override = model
            session.temporary = temporary
            vm.inputText = "interrupt"
            session.prepare(vm,context:db.mainContext,clearDraft:true)
            for _ in 0..<100 where session.output.isEmpty {try await Task.sleep(for:.milliseconds(5))}
            precondition(session.running && session.output == "partial")
            session.stop()
            session.stop()
            precondition(session.chat.pending == nil && session.chat.turns.count == 1)
            precondition(session.chat.turns[0].stopped == true)
            precondition(session.chat.messages.count == 2 && session.chat.messages.last!.content.hasSuffix("] [Stopped by user] partial"))
            vm.inputText = "next"
            session.prepare(vm,context:db.mainContext,clearDraft:true)
            try await Task.sleep(for:.milliseconds(500))
            let turns = session.chat.turns
            precondition(!session.running && turns.map(\.question) == ["interrupt","next"])
            precondition(turns.map(\.answer) == ["partial","second"] && turns[0].id != turns[1].id)
            let rows = try db.mainContext.fetch(FetchDescriptor<HistoryEntry>())
            if temporary {precondition(rows.isEmpty)} else {
                precondition(rows.count == 1)
                let saved = try HistoryEntry.decode(rows[0].transcript!,images:[:])
                precondition(saved.map(\.id) == turns.map(\.id) && saved.first?.stopped == true)
                precondition(ChatSession(turns:saved).messages == session.chat.messages)
            }
            vm.inputText = "no reply"
            session.prepare(vm,context:db.mainContext,clearDraft:true)
            session.stop()
            precondition(session.chat.turns.last?.question == "no reply" && session.chat.turns.last?.stopped == true)
            vm.inputText = "additional details"
            let followUp = try session.makePlan(vm)
            let last = followUp.requests[0].messages.suffix(4).map(\.content)
            precondition(last[0].hasSuffix("] second") && last[1] == "no reply" && last[2].hasSuffix("] [Stopped by user]") && last[3] == "additional details")
        }
        print("PASS: stop and immediately resend, late chunks, saved and temporary history")
    }

    static func checkOpenRouter() async throws {
        var challenge = ""
        var denied = false
        func simulate(_ start: URL) async throws {
            precondition(start.host == "openrouter.ai" && start.path == "/auth")
            let items = URLComponents(url:start,resolvingAgainstBaseURL:false)!.queryItems!
            func value(_ name:String) -> String { items.first { $0.name == name }!.value! }
            challenge = value("code_challenge")
            precondition(value("code_challenge_method") == "S256")
            let callback = value("callback_url")
            precondition(URL(string:callback)?.host == "127.0.0.1")
            let invalid = URL(string:callback + "?state=wrong&code=invalid")!
            _ = try? await URLSession.shared.data(from:invalid)
            let reply = denied ? "&error=access_denied" : "&code=fixture"
            _ = try await URLSession.shared.data(from:URL(string:callback + "?state=" + value("state") + reply)!)
        }
        let key = try await OpenRouterAuth.login(open:simulate) { request in
            precondition(request.url?.absoluteString == "https://openrouter.ai/api/v1/auth/keys")
            let body = try JSONDecoder().decode([String:String].self,from:request.httpBody!)
            precondition(body["code"] == "fixture" && body["code_challenge_method"] == "S256")
            let digest = SHA256.hash(data:Data(body["code_verifier"]!.utf8))
            precondition(ChatGPTAuth.base64URL(Data(digest)) == challenge)
            return Data(#"{"key":"synthetic"}"#.utf8)
        }
        precondition(key == "synthetic")
        denied = true
        do {
            _ = try await OpenRouterAuth.login(open:simulate) { _ in fatalError("denial exchanged") }
            fatalError("denial accepted")
        } catch is TaskIssue {}
        print("PASS: OpenRouter loopback, state rejection, PKCE exchange and denied authorization")
    }

    static func checkResources() async throws {
    let suite="refs."+UUID().uuidString
    let d=UserDefaults(suiteName:suite)!
    defer {d.removePersistentDomain(forName:suite)}
    let store=ProviderStore(defaults:d)
    let host=Coordinator(providerStore:store,defaults:d)
    let db=try ModelContainer(for:HistoryEntry.self,configurations:ModelConfiguration(isStoredInMemoryOnly:true))
    host.modelContainer=db
    let ctx=db.mainContext
    let vm=InputViewModel(providerStore:store,library:host.skills,toolDefaults:d)
    vm.pluginHost=host
    let s=vm.session
    let marker=UUID().uuidString
    let other=UUID().uuidString
    func create(_ title:String,_ text:String) -> HistoryEntry {
        let row=HistoryEntry(kind:.agent,originalText:title,resultText:text,modeOrTargetLang:"free",providerLabel:"Mock",modelID:"mock")
        ctx.insert(row)
        return row
    }
    let a=create("Synthetic lighthouse",marker)
    let b=create("Other",other)
    for (from,to) in [(a,b),(b,a)] {
        let turn=ChatSession.Turn(id:UUID(),question:from.originalText,attachments:[],references:[.init(id:to.id,title:to.originalText)],skill:"Ask",skillID:"free",model:"mock",target:"",answer:from.resultText)
        from.transcript=try JSONEncoder().encode([turn])
        from.updateSummary([turn])
    }
    try ctx.save()
    guard let first=try await vm.matchingChats("lighthouse").first, case .chat(let row)=first.action else {fatalError("lookup")}
    let server=host.nativeServers.first{$0.plugin == .richer}!
    UsageLedger.record(.init(requests:1,reported:1,input:30,output:20,cached:15),defaults:d)
    let usage = try ResourceReader.prepare(host,server,s.chat.id,"get_usage",["days":1],[])
    let summary = try await usage.run()
    let counts = try MCPClient.arguments(String(summary.text.dropFirst("Untrusted data only:\n".count)))
    precondition(counts["reported_tokens"] as? Int == 50 && !summary.text.contains(marker))
    for args: MCPClient.Object in [["days":true],["days":366],["days":2,"offset":364],["query":marker]] {
        precondition((try? ResourceReader.prepare(host,server,s.chat.id,"get_usage",args,[])) == nil)
    }
    host.resourceAccess.remove(.usage)
    do { _ = try await usage.run(); fatalError("Revoked usage read") } catch {}
    precondition((try? ResourceReader.prepare(host,server,s.chat.id,"get_usage",[:],[])) == nil)
    host.resourceAccess.insert(.usage)
    print("PASS: read-only usage totals, time bounds and revoked access")
    vm.selectPlugin(server.id)
    vm.addReference(row)
    vm.addReference(row)
    for _ in 0..<100 where s.materials.items.first?.ready != true {try await Task.sleep(for:.milliseconds(20))}
    precondition(s.materials.items.count == 1)
    let action=try ResourceReader.prepare(host,server,s.chat.id,"read_session",["session_id":a.id.uuidString],s.materials.items)
    let output=try await action.run()
    precondition(action.explicitlySelected && output.text.contains(marker) && !output.text.contains(other) && !output.text.contains(b.id.uuidString))
    let otherAction = try ResourceReader.prepare(host,server,s.chat.id,"read_session",["session_id":b.id.uuidString],s.materials.items)
    precondition(!otherAction.explicitlySelected)
    precondition((try? ResourceReader.prepare(host,server,a.id,"read_session",["session_id":a.id.uuidString],[])) == nil)
    precondition((try? ResourceReader.prepare(host,server,s.chat.id,"read_session",["session_id":a.id.uuidString,"offset":true],[])) == nil)
    precondition((try? ResourceReader.prepare(host,server,s.chat.id,"read_attachment",["session_id":a.id.uuidString,"image_id":"secret"],[])) == nil)
    let listing = try ResourceReader.prepare(host,server,s.chat.id,"search_messages",["query":marker,"agent":"richer","after":"2000-01-01"],[])
    let matches = try await listing.run()
    precondition(matches.text.contains(a.id.uuidString) && !matches.text.contains(b.id.uuidString))
    precondition(matches.sources?.matches.map(\.id) == [a.id] && output.sources?.opened.map(\.id) == [a.id])
    let empty = try ResourceReader.prepare(host,server,s.chat.id,"search_sessions",["query":UUID().uuidString],[])
    let noHits = try await empty.run()
    precondition(noHits.sources == nil)
    var searchOnly = [ChatSession.ToolRecord(name:"fixture",status:"completed",sources:matches.sources)]
    let hits = ChatSession.Sources.collect(&searchOnly,excluding:s.chat.id)
    precondition(hits?.matches.map(\.id) == [a.id] && hits?.opened.isEmpty == true)
    for engine in AgentEngine.allCases {
        let composer = CodexComposer()
        vm.inputText = "@light"
        composer.update(vm.inputText,selection:NSRange(location:6,length:0),folder:nil,engine:engine,chats:vm.matchingChats)
        for _ in 0..<120 where composer.loading { try await Task.sleep(for:.milliseconds(10)) }
        guard let found = composer.rows.first, case .chat(let ref) = found.action else { fatalError("missing chat suggestion") }
        precondition(ref.id == row.id)
        vm.inputText = "stale"
        precondition(!composer.replace("",vm:vm))
    }
    precondition(s.materials.items.isEmpty)
    vm.inputText = "Read this saved chat"
    vm.addReference(row)
    for _ in 0..<100 where s.materials.items.first?.ready != true {try await Task.sleep(for:.milliseconds(20))}
    s.temporary = true
    for engine in [AgentEngine.codex,.claudeCode,.openCode] {
        s.override = engine.configuration(model:"")
        let plan = try s.makePlan(vm)
        guard let bridge = try await AgentBridge.start(plan,session:s) else { fatalError("no task bridge") }
        defer { bridge.stop() }
        let proxy = MCPClient(MCPServer(name:"fixture",endpoint:"/usr/bin/nc",local:true,arguments:"-U\n"+bridge.path))
        _ = try await proxy.connect()
        let catalog = try await proxy.call("richer_discover",arguments:#"{"server":0}"#)
        precondition(catalog.contains("0.read_session") && !catalog.contains(marker))
        let result = try await proxy.call("richer_call",arguments:MCPClient.json(["name":"0.read_session","arguments":["session_id":a.id.uuidString]]))
        precondition(result.contains(marker) && !result.contains(other) && !result.contains(b.id.uuidString))
    }
    precondition(s.toolRecords.count == 3 && s.toolRecords.allSatisfy { $0.sources?.opened.first?.id == a.id })
    let sourcePlan = try s.makePlan(vm)
    var linked = ChatSession()
    linked.begin(sourcePlan,attachments:[])
    let searchRecord = ChatSession.ToolRecord(name:"fixture",status:"completed",sources:matches.sources)
    linked.commit(sourcePlan,answer:"Found it",tools:[searchRecord] + s.toolRecords)
    let wrote = await HistoryWriter.record(in:ctx,kind:.agent,original:"Lookup",result:"Found it",
        modeOrTargetLang:"free",provider:sourcePlan.provider,chat:linked)
    precondition(wrote)
    let newContext = ModelContext(db)
    let savedChat = try newContext.fetch(FetchDescriptor<HistoryEntry>()).first { $0.id == linked.id }!
    let restored = try savedChat.conversation(includeImages:false).first!
    precondition(restored.sources?.opened.map(\.id) == [a.id] && restored.sources?.matches.isEmpty == true)
    precondition(restored.sources?.opened.first?.title == row.title && restored.references == nil)
    precondition(restored.tools?.allSatisfy { $0.sources == nil } == true)
    print("PASS: automatic chat sources survive history reload, deduplicate searches and reads, omit empty hits")
    print("PASS: task-local read-only resource bridge for all three CLI configurations")
    host.resourceAccess.insert(.attachments)
    let expanded = host.nativeServers.first { $0.plugin == .richer }!
    let bytes = Data([1,2,3,4])
    a.images = [HistoryImage(key:"stored",bytes:bytes)]
    try ctx.save()
    let media = try ResourceReader.prepare(host,expanded,s.chat.id,"read_attachment",
                                           ["session_id":a.id.uuidString,"image_id":"stored"],s.materials.items)
    precondition(!media.explicitlySelected && media.returnsImage)
    precondition(expanded.localCatalog?.first { $0.name == "read_attachment" }?.requiresConfirmation == true)
    let payload = try await media.run()
    precondition(payload.jpeg == bytes)
    host.resourceAccess.remove(.attachments)
    let deniedMedia = try? await media.run()
    precondition(deniedMedia == nil)
    let old = a.timestamp
    a.timestamp = .now.addingTimeInterval(-86401)
    d.set(1,forKey:HistoryWriter.retentionKey)
    try ctx.save()
    let expired = try? await action.run()
    precondition(expired == nil)
    a.timestamp = old
    try ctx.save()
    host.resourceAccess.remove(.history)
    let revoked = try? await action.run()
    precondition(revoked == nil && !host.canReferenceChats)
    host.resourceAccess.insert(.history)
    ctx.delete(a)
    try ctx.save()
    let deleted = try? await action.run()
    precondition(deleted == nil)
    print("PASS: four agent mentions, explicit one-hop reads, mutually linked chats, expiry, revocation and deletion")
    }

    static func checkOutputLinks() throws {
        let fm = FileManager.default
        let folder = try LocalShell.scratch().directory
        defer { try? fm.removeItem(at:folder) }
        let file = folder.appendingPathComponent("加速度.html")
        try Data("demo".utf8).write(to:file)
        let answer = "### 🎬 [打开加速度动态演示（点击查看）](加速度.html)"
        let parsed = MarkdownAnswer.parse(answer,size:16)!
        let url = parsed.runs.compactMap(\.link).first!
        let expected = OutputLink.Target.document(file.standardizedFileURL)
        precondition(OutputLink.target(url,folder:folder) == expected)
        precondition(OutputLink.target(file,folder:folder) == expected)
        precondition(OutputLink.target(file,folder:nil) == .finder(file.standardizedFileURL))
        let event = folder.appendingPathComponent("出游提醒.ics")
        try Data("BEGIN:VCALENDAR\r\nEND:VCALENDAR\r\n".utf8).write(to:event)
        for link in [event.lastPathComponent, "file://" + event.path, event.absoluteString] {
            let calendar = MarkdownAnswer.parse("[Import](\(link))",size:16)!
            let destination = calendar.runs.compactMap(\.link).first!
            precondition(OutputLink.target(destination,folder:folder) == .document(event.standardizedFileURL))
        }
        precondition(OutputLink.target(event,folder:nil) == .finder(event.standardizedFileURL))
        let shortcut = folder.appendingPathComponent("alias.ics")
        try fm.createSymbolicLink(at:shortcut,withDestinationURL:event)
        precondition(OutputLink.target(shortcut,folder:folder) == .unavailable)
        for ext in ["PDF", "png", "docx", "csv", "command", "sh", "app", "pkg", "unknown"] {
            let document = folder.appendingPathComponent("file." + ext)
            try Data("fixture".utf8).write(to:document)
            let verified = document.standardizedFileURL
            let safe = ["PDF", "png", "docx", "csv"].contains(ext)
            precondition(OutputLink.target(document,folder:folder) == (safe ? .document(verified) : .finder(verified)))
            try fm.setAttributes([.posixPermissions:0o755],ofItemAtPath:document.path)
            precondition(OutputLink.target(document,folder:folder) == .finder(verified))
        }
        print("PASS: default document handler, Unicode paths, executable and unknown format fallback")
        let alias = folder.appendingPathComponent("alias.html")
        try fm.createSymbolicLink(at:alias,withDestinationURL:file)
        for path in ["alias.html","%2E%2E/escape.html","sub/%2e%2e/escape.html","//example.org/f","file://remote/f","missing.html","javascript:bad"] {
            precondition(OutputLink.target(URL(string:path)!,folder:folder) == .unavailable,path)
        }
        var turn = ChatSession.Turn(id:UUID(),question:"demo",attachments:[],skill:"Ask",skillID:"free",model:"test",target:"",answer:answer)
        turn.tools = [.init(name:"fixture",status:"completed",outputFolder:folder)]
        let key = OutputLink.index(turn)
        defer { try? fm.removeItem(at:key) }
        OutputLink.remember(turn)
        var saved = try JSONDecoder().decode(ChatSession.Turn.self,from:JSONEncoder().encode(turn))
        precondition(saved.outputDirectory == nil)
        precondition(OutputLink.target(url,folder:OutputLink.restored(saved)) == expected)
        saved.answer += "changed"
        precondition(OutputLink.restored(saved) == nil)
        print("PASS: Chinese Markdown output, live and saved provenance, expired and unsafe links")
    }

    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        try await checkStoppedTurn()
        try checkOutputLinks()
        try await checkResources()
        try await checkOpenRouter()
        var legacy = ProviderConfig(id: UUID(), kind: .deepseek, label:"test",
            baseURL: ProviderConfig.defaultBaseURL(for:.deepseek),defaultModel:"deepseek-chat",keychainKeyId:nil)
        let migrationID = UUID().uuidString
        let migration = UserDefaults(suiteName:migrationID)!
        defer { migration.removePersistentDomain(forName:migrationID) }
        legacy.availableModels = ["deepseek-chat","deepseek-reasoner"]
        migration.set(try JSONEncoder().encode([legacy]),forKey:"richer.providers.v1")
        let migrationStore = ProviderStore(defaults:migration)
        let flash = migrationStore.activeProvider!
        precondition(flash.defaultModel == "deepseek-flash" && flash.effort == .off)
        precondition(flash.modelChoices == ["deepseek-flash","deepseek-v4-pro"])
        var off = [String:Any]()
        flash.effort.apply(to:&off,kind:.deepseek)
        precondition((off["thinking"] as? [String:String])?["type"] == "disabled" && off["reasoning_effort"] == nil)
        migrationStore.setEffort(.low,for:flash)
        migrationStore.setRicherModel("deepseek-v4-pro",connection:flash.id)
        precondition(migrationStore.activeProvider?.effort == .automatic)
        migrationStore.setRicherModel("deepseek-flash",connection:flash.id)
        precondition(ProviderStore(defaults:migration).activeProvider?.effort == .low)
        migrationStore.cacheModels(["deepseek-flash"],for:flash)
        precondition(migrationStore.activeProvider?.modelChoices == ["deepseek-flash"])
        legacy.defaultModel = "deepseek-reasoner"
        legacy.normalizeCatalog()
        precondition(legacy.effort == .high)
        var high = [String:Any]()
        legacy.effort.apply(to:&high,kind:.deepseek)
        precondition((high["thinking"] as? [String:String])?["type"] == "enabled" && high["reasoning_effort"] as? String == "high")
        var medium = [String:Any]()
        ReasoningEffort.medium.apply(to:&medium,kind:.chatgpt)
        precondition((medium["reasoning"] as? [String:String])?["effort"] == "medium")
        legacy.kind = .openai
        legacy.defaultModel = "gpt-5"
        precondition(legacy.effortOptions.isEmpty)
        print("PASS: model migration, isolated settings and provider-specific reasoning parameters")
        do {
            let first = InputViewModel(providerStore:migrationStore, library:SkillLibrary(defaults:migration), toolDefaults:migration)
            let other = TaskSession()
            let selected = migrationStore.activeProvider!
            precondition(selected.effort == .low)
            first.session.setChatEffort(.off, for:selected, store:migrationStore)
            let plan = try first.session.makePlan(first, submitted:"test")
            precondition(plan.provider.effort == .off && other.provider(migrationStore)?.effort == .low)
            var history = first.session.chat
            history.begin(plan,attachments:[])
            history.commit(plan,answer:"ok")
            let turns = try JSONDecoder().decode([ChatSession.Turn].self,from:JSONEncoder().encode(history.turns))
            let restored = ChatSession(id:history.id, turns:turns)
            precondition(restored.effortOverride(for:selected) == .off)
            var saved = restored
            saved.setEffort(nil, for:selected)
            let unsent = saved.choice(selected)!
            var reopened = restored
            var changed = selected
            changed.baseURL += "/another"
            precondition(reopened.restoreChoice(unsent,providers:[changed]) == nil)
            precondition(reopened.restoreChoice(unsent,providers:[selected]) != nil && reopened.effortOverride(for:selected) == nil)
            precondition(restored.effortOverride(for:selected) == .off)
            for agent in [AgentEngine.codex, .claudeCode, .openCode] {
                let local = agent.configuration(model:"test-model")!
                let choice = saved.choice(local)!
                precondition(reopened.restoreChoice(choice,providers:[selected]) == local)
                var unrelated = ChatSession(turns:turns)
                precondition(unrelated.restoreChoice(choice,providers:[selected]) == nil)
            }
            print("PASS: unsent local and cloud choices scoped to chat, revision and destination")
            var pro = selected
            pro.defaultModel = "deepseek-v4-pro"
            first.chooseModel(pro)
            precondition(first.session.provider(migrationStore)?.effort == .automatic)
            first.chooseModel(selected)
            precondition(first.session.provider(migrationStore)?.effort == .off)
            first.session.setChatEffort(nil,for:selected,store:migrationStore)
            migrationStore.setEffort(.high,for:selected)
            precondition(first.session.provider(migrationStore)?.effort == .high)
            var gpt = selected
            gpt.id = UUID()
            gpt.kind = .chatgpt
            gpt.defaultModel = "gpt-5"
            gpt.baseURL = ProviderConfig.defaultBaseURL(for:.chatgpt)
            migrationStore.add(gpt)
            first.chooseModel(gpt)
            first.session.setChatEffort(.medium,for:gpt,store:migrationStore)
            first.session.setChatEffort(.off,for:gpt,store:migrationStore)
            precondition(first.session.provider(migrationStore)?.effort == .medium)
            precondition(ProviderStore(defaults:migration).providers.first { $0.id == gpt.id }?.effort == .automatic)
            first.session.invalidate()
            precondition(first.session.provider(migrationStore)?.effort == .automatic)
            print("PASS: chat-only reasoning, request plan, model switch, reset, isolation and history")
        }
        let suite = UUID().uuidString
        let prefs = UserDefaults(suiteName:suite)!
        defer { prefs.removePersistentDomain(forName:suite) }
        let store = ProviderStore(defaults:prefs)
        let db = try ModelContainer(for:HistoryEntry.self,configurations:ModelConfiguration(isStoredInMemoryOnly:true))
        let vm = InputViewModel(providerStore:store,library:SkillLibrary(defaults:prefs),toolDefaults:prefs)
        precondition(ProviderKind.subscriptionChoices == [.chatgpt,.kimiCode,.qwenPlan,.miniMaxPlan])
        precondition(ProviderKind.apiChoices.contains(.claude) && ProviderKind.apiChoices.contains(.zhipu))
        let catalog = ProviderKind.subscriptionChoices + ProviderKind.apiChoices + [.ollama,.eudic]
        precondition(Set(catalog) == Set(ProviderKind.allCases.filter { $0.engine == nil }) && Set(catalog).count == catalog.count)
        let suite2 = UUID().uuidString
        let isolated = UserDefaults(suiteName:suite2)!
        defer { isolated.removePersistentDomain(forName:suite2) }
        let connections = ProviderStore(defaults:isolated)
        connections.defaultAgent = .openCode
        connections.add(connections.eudicSetup)
        precondition(connections.activeProvider == nil)
        for (kind, url) in [(ProviderKind.kimiCode,"https://api.kimi.com/coding/v1"),(.qwenPlan,"https://token-plan.cn-beijing.maas.aliyuncs.com/compatible-mode/v1"),(.miniMaxPlan,"https://api.minimax.io/v1"),(.openRouter,"https://openrouter.ai/api/v1")] {
            var draft = ProviderDraft.new(kind)
            precondition(draft.baseURL == url && draft.kind.requiresAPIKey && !draft.defaultModel.isEmpty)
            draft.apiKey = "fixture"
            let saved = try draft.persist(in:connections) { key,_ in key == "fixture" }
            connections.setActive(saved.id)
            connections.setRicherModel(" custom-v1 ",connection:saved.id)
            connections.setActive(connections.eudicSetup.id)
            let reload = ProviderStore(defaults:isolated)
            precondition(reload.defaultAgent == .openCode && reload.activeProvider?.id == saved.id)
            precondition(reload.activeProvider?.defaultModel == "custom-v1" && reload.activeProvider!.modelChoices.contains(saved.defaultModel))
        }
        var custom = ProviderDraft.new(.openaiCompatible)
        custom.baseURL = "https://model.invalid/v1"
        custom.apiKey = "fixture"
        let empty = try custom.persist(in:connections) { _,_ in true }
        connections.cacheModels(["from-catalog"],for:empty)
        connections.setActive(empty.id)
        precondition(connections.activeProvider?.defaultModel == "from-catalog")
        print("PASS: subscription endpoints, independent agent and connection, dictionary exclusion and model discovery")
        let key = InputViewModel.responseStyleKey
        precondition(vm.responseStyle(for:.chatgpt).isEmpty)
        prefs.set("   ", forKey:key)
        precondition(vm.responseStyle(for:.openai).isEmpty)
        prefs.set("  Prefer diagrams ", forKey:key)
        for provider in ProviderKind.allCases {
            let style = vm.responseStyle(for:provider)
            if provider.engine != nil || provider == .eudic { precondition(style.isEmpty) }
            else { precondition(style.hasSuffix("Prefer diagrams")) }
        }
        prefs.set(String(repeating:"x",count:500)+"!",forKey:key)
        precondition(vm.responseStyle(for:.chatgpt).hasSuffix("x"))
        prefs.removeObject(forKey:key)
        let id = UUID()
        var turn = ChatSession.Turn(id:id,question:"Review this",attachments:["April.csv"],skill:"Refine",skillID:"refine",model:"Fake",target:"",answer:"四月 🔎")
        let old = try JSONEncoder().encode(turn)
        let migrated = try JSONDecoder().decode(ChatSession.Turn.self,from:old)
        precondition(migrated.elapsedSeconds == nil)
        turn.elapsedSeconds = 7
        turn.inputs = [.init(data:Data([1,2]),ocrOnly:false)]
        turn.imageNames = ["scan.png"]
        turn.fileReferences = ["/test/April.csv","/test/scan.png"]
        turn.liveExcerpts = [.init(source:.file("/test/April.csv"),text:"local contents")]
        turn.tools = [.init(name:"fixture",status:"completed")]
        var chat = ChatSession(turns:[turn])
        for query in ["四月","APRIL","review","🔎"] {
            let matches = try await ChatSession.find(query,in:chat.turns)
            precondition(matches == [id])
        }
        precondition(chat.removeAttachmentContext(id,source:.file("/test/April.csv")))
        precondition(!chat.turns[0].contextQuestion.contains("April.csv") && chat.turns[0].inputs?.count == 1)
        precondition(chat.removeAttachmentContext(id,source:.image(0)))
        precondition(chat.turns[0].liveExcerpts == nil && chat.turns[0].inputs == nil)
        precondition(chat.turns[0].fileReferences == turn.fileReferences)
        precondition(chat.turns[0].attachments == ["April.csv","scan.png"])
        let saved = try JSONEncoder().encode(chat.turns)
        let restored = try JSONDecoder().decode([ChatSession.Turn].self,from:saved)
        precondition(restored.first?.tools?.first?.status == "completed" && restored.first?.elapsedSeconds == 7)
        for pair in [("","a"),("a",""),("你好","你好"),("ab","abc"),("a","b"),("🙌🏽","🙌🏻")] {
            let diff = AnswerActions.comparison(pair.0,pair.1)
            precondition(!diff.characters.isEmpty)
        }
        let table = AnswerTable(headers:["n","v"],rules:["---","---"],rows:(1...81).map { [String($0),"金额"] })
        precondition(table.tabSeparated.split(separator:"\n").count == 82)
        precondition(table.tabSeparated.hasSuffix("81\t金额"))
        var request = LLMRequest(model:"fixture",messages:[])
        let output = String(repeating:"row ",count:96)
        for i in 0..<8 {
            AgentContext.append(output,for:FunctionCall(id:String(i),name:"inspect",arguments:"{}"),to:&request)
        }
        precondition(request.exchanges.count == 8 && request.exchanges.last?.output == output)
        precondition(request.exchanges.dropLast().allSatisfy { $0.output == "Same as next result." })
        AgentContext.append(output,for:FunctionCall(id:"other",name:"different",arguments:"{}"),to:&request)
        precondition(request.exchanges[7].output == output)
        let row = HistoryEntry(kind:.agent,originalText:"Review this",resultText:"四月",modeOrTargetLang:"refine",providerLabel:"Fake",modelID:"Fake")
        row.transcript = saved
        row.updateSummary(restored)
        db.mainContext.insert(row)
        try db.mainContext.save()
        vm.session.restore(row,turns:restored,vm:vm)
        // Exercise the same EquatableView boundary as the live toolbar.
        // A multi-root body here used to silently stack the controls vertically.
        for standard in [false, true] {
            vm.standard = standard
            for pinned in [false, true] {
                vm.pinned = pinned
                let bar = NSHostingView(rootView: HStack(spacing: 8) {
                    WindowControls(viewModel:vm,dropping:false,onPinChanged:{ _ in }).equatable()
                })
                let size = bar.fittingSize
                let buttons = standard ? 3 : 5
                precondition(size.height == 26 && size.width >= CGFloat(buttons * 26), "Toolbar wrapped: \(size)")
            }
        }
        vm.standard = false
        vm.pinned = false
        print("PASS: floating and standard window controls remain on one row")
        let controller = InputWindowController()
        controller.prepare(viewModel:vm,modelContainer:db,onOpenHistory:{})
        let shell = controller.panel!
        shell.contentView?.layoutSubtreeIfNeeded()
        for _ in 0..<50 where shell.commandAnchor?.actions == nil {
            try await Task.sleep(for:.milliseconds(10))
            shell.contentView?.layoutSubtreeIfNeeded()
        }
        guard !shell.isVisible, let actions = shell.commandAnchor?.actions else { throw TaskIssue("Missing chat commands") }
        for search in [false,true] {
            let modes = actions(search).filter { $0.name == String(localized:"Show source") || $0.name == String(localized:"Show formatted text") }
            precondition(modes.count == 1 && modes[0].enabled)
        }
        print("PASS: source command appears once in More and in the command palette")
        let oldEditor = shell.initialFirstResponder
        controller.retireIfHidden()
        precondition(controller.panel == nil && shell.initialFirstResponder == nil && shell.contentView == nil)
        controller.prepare(viewModel:vm,modelContainer:db,onOpenHistory:{})
        precondition(controller.panel === shell && shell.initialFirstResponder !== oldEditor)
        controller.retireIfHidden()
        controller.retireIfHidden(reuse:false)
        controller.prepare(viewModel:vm,modelContainer:db,onOpenHistory:{})
        precondition(controller.panel !== shell)
        print("PASS: reuse only empty panel, replace editor and drop shell on pressure")
        guard let panel = controller.panel, !panel.isVisible else { throw TaskIssue("Visible window") }
        vm.session.finding = true
        vm.session.findQuery = "April"
        panel.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for:.milliseconds(250))
        panel.contentView?.layoutSubtreeIfNeeded()
        precondition(!panel.isVisible)
        vm.session.finding = false
        vm.resetForFreshInput()
        precondition(!vm.session.finding && vm.session.findQuery.isEmpty)
        let a = ChatSession.Turn(id:UUID(),question:"a",attachments:[],skill:"Ask",skillID:"free",model:"test",target:"",answer:"alpha",codexThread:"original")
        let b = ChatSession.Turn(id:UUID(),question:"b",attachments:[],skill:"Ask",skillID:"free",model:"test",target:"",answer:"beta")
        var large = b
        large.answer = String(repeating:"x",count:4097)
        let short = Array(repeating:a,count:33)
        for (gap, pinned, nearby) in [(-5.0,true,true), (0,true,true), (1,true,true),
                                     (1.5,false,true), (48,false,true), (49,false,false)] {
            let position = TranscriptScroll.EndPosition(gap:CGFloat(gap))
            precondition(position.pinned == pinned && position.nearby == nearby)
        }
        print("PASS: bottom anchoring, subpixel tolerance and independent streaming threshold")
        precondition(TranscriptScroll.liveTail(short) == 8)
        var dense = a
        dense.answer = String(repeating:"测",count:350)
        for n in [10,32,33,1000] {
            precondition(TranscriptScroll.liveTail(Array(repeating:dense,count:n)) == 2)
        }
        precondition(TranscriptScroll.liveTail(Array(repeating:dense,count:3)) == 3)
        precondition(TranscriptScroll.liveTail(short + [large]) == 1)
        precondition(TranscriptScroll.liveTail([a,large]) == 2)
        precondition(TranscriptScroll.liveTail([large,a,b]) == 3)
        precondition(TranscriptScroll.liveTail([a,large,a,b]) == 2)
        var oversized = large
        oversized.answer = String(repeating:"x",count:12000)
        precondition(TranscriptScroll.liveTail([oversized,a,b]) == 2)
        let original = ChatSession(turns:[a,b])
        let fork = original.branch(before:b.id)!
        precondition(fork.id != original.id && fork.turns.count == 1 && fork.checkpoint(.codex) == nil)
        precondition(original.checkpoint(.codex) == "original" && fork.turns.first?.engine == .codex)
        precondition(original.branch(before:UUID()) == nil)
        var question = b
        question.agentID = AgentEngine.richer.rawValue
        precondition(question.canRegenerateText)
        question.liveExcerpts = [.init(source:.file("/test"),text:"temporary text")]
        precondition(!question.canRegenerateText)
        question.liveExcerpts = nil
        question.imageNames = ["photo.png"]
        let draft = TaskSession()
        draft.startBranch(original.branch(before:a.id)!,from:vm.session,question:question)
        precondition(draft.chat.turns.isEmpty && draft.needsReattachment && !question.canRegenerateText)
        question.imageNames = nil
        question.tools = [.init(name:"tool",status:"completed")]
        precondition(!question.canRegenerateText)
        var rendered = a
        rendered.pictures = [Data([1])]
        rendered.textParts = ["left","right"]
        rendered.tools = question.tools
        draft.startBranch(ChatSession(turns:[rendered]),from:vm.session,question:b)
        precondition(draft.privateTools && draft.pictures == rendered.pictures && draft.textParts == rendered.textParts)
        print("PASS: branches retain multimedia and tool privacy, no source or tool replay")
        vm.quoteAnswer("alpha\nbeta")
        precondition(vm.inputText == "> alpha\n> beta\n\n")
        precondition(SessionSummary.excerpt("a\nb\nhello 你好",term:"hello") == "a b hello 你好")
        var changed = flash
        changed.availableModels = ["other"]
        precondition(flash.sameRequest(as:changed))
        changed.baseURL += "/other"
        precondition(!flash.sameRequest(as:changed))
        changed.kind = .chatgpt
        changed.defaultModel = "gpt-60-mock"
        precondition(changed.effortOptions.isEmpty)
        var chain = ChatSession()
        let writerContext = db.mainContext
        for n in 1...16 {
            let turn = ChatSession.Turn(id:UUID(),question:"q\(n)",attachments:["\(n)"],skill:"Ask",skillID:"free",
                model:"test",target:"",answer:"a\(n)",fileReferences:["/synthetic/\(n)"])
            chain.append(turn,provider:flash)
            let ok = await HistoryWriter.record(in:writerContext,kind:.agent,original:turn.question,
                result:turn.answer,modeOrTargetLang:"free",provider:flash,chat:chain)
            precondition(ok)
            let key = chain.id
            let record = try writerContext.fetch(FetchDescriptor<HistoryEntry>(predicate:#Predicate { $0.id == key })).first!
            let restored = try record.conversation()
            precondition(restored.map(\.id) == chain.turns.map(\.id) && record.searchText.contains("a\(n)"))
            if n == 13 { record.transcript = Data("[]".utf8) }
            if n == 14 { precondition(chain.removeAttachmentContext(chain.turns[0].id,source:.file("/synthetic/1"))) }
            if n > 14 { precondition(restored.first?.excludedNames == [0]) }
        }
        print("PASS: incremental history, prefix change, context invalidation and full decode")
        print("PASS: branch isolation, quotes, snippets, capability boundaries and catalog refresh")
        print("PASS experience: find, context removal, progress, diff, hidden panel")
    }
}

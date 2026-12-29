import AppKit
import SwiftData
@testable import Richer

private struct LocalModel: LLMClient {
    var supportsTools: Bool { true }
    func stream(_ request:LLMRequest) -> AsyncThrowingStream<TextDelta,Error> {
        AsyncThrowingStream { sink in
            sink.yield(TextDelta(text:"Offline answer",model:"resolved-local"))
            sink.finish()
        }
    }
}

@main struct SessionTests {
    @MainActor static func main() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:folder) }
        let suite = "richer.session." + UUID().uuidString
        let prefs = UserDefaults(suiteName:suite)!
        defer { prefs.removePersistentDomain(forName:suite) }
        let provider = ProviderConfig(id:UUID(), kind:.ollama, label:"Offline", baseURL:"http://localhost:11434",
                                      defaultModel:"test", keychainKeyId:nil)
        let store = ProviderStore(defaults:prefs)
        store.add(provider)
        let db = try ModelContainer(for:HistoryEntry.self, configurations:ModelConfiguration(url:folder.appendingPathComponent("db")))
        let context = db.mainContext
        let chatID = UUID()
        var chat = ChatSession(id:chatID)
        let jpeg = Data(repeating:0x11,count:300000)
        let png = Data([137,80,78,71,13,10,26,10])
        let ids: [AgentEngine:String] = [.codex:"thread-42", .claudeCode:UUID().uuidString, .openCode:"opencode-42"]
        func turn(_ text:String) -> ChatSession.Turn {
            .init(id:UUID(), question:text, attachments:[], skill:"Ask", skillID:"free", model:"test",target:"",notes:"",answer:"Reply")
        }
        func save() async -> Bool {
            await HistoryWriter.record(in:context,kind:.agent,original:"First",result:"Reply",modeOrTargetLang:"free",provider:provider,chat:chat)
        }
        for engine in [AgentEngine.codex, .claudeCode, .openCode] {
            var row = turn(engine.rawValue)
            row.bindingOwner = chatID
            if engine == .codex { row.codexThread = ids[engine] }
            else { row.agentID = engine.rawValue; row.agentSession = ids[engine] }
            chat.append(row,provider:provider)
            let saved = await save()
            precondition(saved)
        }
        var row = turn("intervening content")
        row.inputs = [.init(data:jpeg,ocrOnly:false,localPath:"/test/one"),.init(data:png,ocrOnly:true)]
        row.liveExcerpt = "do not save"
        row.fileReferences = ["/test/one"]
        row.pictures = [png]
        chat.append(row,provider:provider)
        let stored = await save()
        precondition(stored)
        let fresh = ModelContext(db)
        let entry = try fresh.fetch(FetchDescriptor<HistoryEntry>()).first!
        let loaded = try entry.conversation()
        precondition(entry.transcript!.count < 10000 && entry.images?.count == 3)
        precondition(loaded.last?.inputs?.first?.data == jpeg && loaded.last?.pictures == [png] && loaded.last?.liveExcerpt == nil)
        let vm = InputViewModel(providerStore:store,library:SkillLibrary(defaults:prefs),toolDefaults:prefs)
        vm.session.restore(entry,turns:loaded,vm:vm)
        vm.inputText = "Follow up"
        for (engine, expected) in ids {
            vm.session.override = engine.configuration(model:"test")
            let plan = try vm.session.makePlan(vm)
            precondition((plan.codex?.resume ?? plan.cli?.resume) == expected)
            precondition(plan.requests[0].images == [jpeg,png] && !vm.session.requiresReview(plan))
            let messages = plan.requests[0].messages
            precondition(messages.contains { $0.content.contains("intervening content") })
            precondition(!messages.contains { $0.content == engine.rawValue })
            precondition(ChatSession(turns:loaded).checkpoint(engine) == nil)
        }
        print("PASS: exact per-chat CLI IDs, missing-turn replay, OCR-only exclusion and separate image storage")
        vm.session.temporary = true
        let plan = try vm.session.makePlan(vm)
        precondition(plan.privateSession && plan.cli?.resume == nil && plan.codex?.resume == nil)
        let file = folder.appendingPathComponent("note.txt")
        try Data("Reference text".utf8).write(to:file)
        let service = MCPServer(name:"Offline", endpoint:"http://127.0.0.1:1")
        prefs.set(try JSONEncoder().encode([service]),forKey:MCPServer.key)
        let local = TaskSession { _,_ in LocalModel() }
        let routed = InputViewModel(providerStore:store, library:vm.library, session:local, toolDefaults:prefs)
        local.override = provider
        local.materials.add(Material.files([file]))
        for _ in 0..<200 where local.materials.items.first?.ready != true {
            try await Task.sleep(for:.milliseconds(10))
        }
        routed.inputText = "Read the file"
        let routedPlan = try local.makePlan(routed)
        precondition(routedPlan.runtime != nil)
        local.run(routedPlan,store:store,context:context)
        for _ in 0..<200 where local.running { try await Task.sleep(for:.milliseconds(10)) }
        precondition(local.error == nil && local.chat.turns.last?.fileReferences == [file.path])
        precondition(local.materials.items.isEmpty && local.hasPrivateContext)
        let rowsWithFile = try context.fetch(FetchDescriptor<HistoryEntry>())
        let reference = try rowsWithFile.first { $0.id == local.chat.id }!.conversation()
        precondition(reference[0].fileReferences == [file.path] && reference[0].liveExcerpt == nil)
        print("PASS: MCP routing preserves submitted file links without attaching original documents again")
        UserDefaults.standard.setVolatileDomain([HistoryWriter.imagesKey:false,HistoryWriter.referencesKey:false],forName:UserDefaults.argumentDomain)
        chat.append(turn("Next"),provider:provider)
        let removed = await save()
        precondition(removed)
        let other = ModelContext(db)
        let redacted = try other.fetch(FetchDescriptor<HistoryEntry>()).first { $0.id == chatID }!
        let rows = try redacted.conversation()
        precondition(rows[3].inputs == nil && rows[3].fileReferences == nil && rows[3].pictures == [png])
        let count = try other.fetchCount(FetchDescriptor<HistoryImage>())
        precondition(count == 1)
        try HistoryWriter.clear(context)
        let absent = try context.fetchCount(FetchDescriptor<HistoryImage>())
        let recreated = await save()
        precondition(!recreated && absent == 0)
        print("PASS: private threads, input-image and path opt-out, no orphan or resurrected history")
        let temp = TaskSession { _,_ in LocalModel() }
        let draft = InputViewModel(providerStore:store, library:vm.library, session:temp, toolDefaults:prefs)
        prefs.removeObject(forKey:MCPServer.key)
        temp.override = provider
        temp.temporary = true
        let originalID = temp.chat.id
        for message in ["First", "Second", "After saving"] {
            draft.inputText = message
            temp.run(try temp.makePlan(draft),store:store,context:context)
            for _ in 0..<200 where temp.running { try await Task.sleep(for:.milliseconds(10)) }
            precondition(temp.error == nil && temp.chat.id == originalID)
            if message == "Second" {
                let before = try context.fetchCount(FetchDescriptor<HistoryEntry>())
                precondition(before == 0 && temp.temporary)
                await temp.saveTemporary(in:context)
                precondition(!temp.temporary && !temp.saveFailed)
            }
        }
        let promoted = try ModelContext(db).fetch(FetchDescriptor<HistoryEntry>())
        let promotedTurns = try promoted[0].conversation()
        precondition(promotedTurns.allSatisfy { $0.engine == .richer && $0.model == "test" && $0.reportedModel == "resolved-local" })
        precondition(promoted.count == 1 && promoted[0].id == originalID &&
                     promotedTurns.map(\.question) == ["First", "Second", "After saving"])
        print("PASS: saving temporary chat preserves all turns, ID and subsequent writes")
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setData(png,forType:.png)
        board.setString("Google Docs 文本",forType:.string)
        precondition(SelectionCapture.copiedText(board) == "Google Docs 文本")
        precondition(!SelectionCapture.usable("\u{200b}\u{fffc} "))
        let browser = "com.google.Chrome"
        precondition(!SelectionCapture.matchesDocsCopy(board,text:"Google Docs 文本",browser:browser))
        board.setString(#"<meta charset="utf-8"><b id="docs-internal-guid-0123-4567"><span>Google Docs 文本</span></b>"#,forType:.html)
        precondition(SelectionCapture.matchesDocsCopy(board,text:"Google Docs 文本",browser:browser))
        precondition(!SelectionCapture.matchesDocsCopy(board,text:"Another copy",browser:browser))
        precondition(!SelectionCapture.matchesDocsCopy(board,text:"Google Docs 文本",browser:"com.apple.finder"))
        print("PASS: Docs HTML and plain text must agree before direct execution")
        print("PASS: text preferred over image fallback, ignore invisible selection placeholders")
        precondition(HistoryWriter.floatingTemporary)
        UserDefaults.standard.setVolatileDomain([HistoryWriter.floatingTemporaryKey:false],forName:UserDefaults.argumentDomain)
        precondition(!HistoryWriter.floatingTemporary)
        UserDefaults.standard.setVolatileDomain([HistoryWriter.floatingTemporaryKey:false,HistoryWriter.enabledKey:false],forName:UserDefaults.argumentDomain)
        precondition(HistoryWriter.floatingTemporary && !HistoryWriter.savesChats)
        print("PASS: floating default, persisted chat preference and history opt-out")
    }
}

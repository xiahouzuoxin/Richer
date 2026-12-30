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
        let target = InputViewModel(providerStore:store, library:vm.library, toolDefaults:prefs)
        let rev = target.session.materials.revision
        precondition(target.acceptsSelection(rev))
        let edit = target.editRevision
        precondition(target.acceptsSelection(rev,edit:edit,skillID:"free"))
        precondition(!target.acceptsSelection(rev,edit:edit,skillID:"translate"))
        target.inputText = "first typed character"
        precondition(!target.acceptsSelection(rev))
        target.inputText = ""
        precondition(!target.acceptsSelection(rev,edit:edit,skillID:"free"))
        precondition(!target.acceptsSelection(UUID()))
        print("PASS: late selection cannot overwrite typed input or a changed attachment set")
        for intent in [SelectionCapture.Intent.include,.plugin(direct:true),.plugin(direct:false)] {
            precondition(!SelectionCapture.needsCopy(intent,filesOnly:true,selectedCount:0))
            precondition(SelectionCapture.needsCopy(intent,filesOnly:true,selectedCount:1))
            precondition(SelectionCapture.needsCopy(intent,filesOnly:true,selectedCount:nil))
            precondition(SelectionCapture.needsCopy(intent,filesOnly:false,selectedCount:nil) == (intent != .include))
        }
        print("PASS: passive text never issues copy, empty file selections skip copy, unknown state keeps fallback")
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setData(png,forType:.png)
        board.setString("Google Docs 文本",forType:.string)
        precondition(SelectionCapture.copiedText(board) == "Google Docs 文本")
        precondition(!SelectionCapture.usable("\u{200b}\u{fffc} "))
        let selection = try await SelectionCapture.readCopy(board,sourceName:"Files",filesOnly:true,verify:false,
            active:{ true },copy:{
                board.clearContents()
                board.writeObjects([folder as NSURL])
            })
        precondition(selection.materials.count == 1 && selection.materials.first?.localPath == folder.path)
        let unrelated = try? await SelectionCapture.readCopy(board,sourceName:"Files",filesOnly:true,verify:false,
            active:{ true },copy:{
                board.clearContents()
                board.setData(png,forType:.png)
            })
        precondition(unrelated == nil)
        print("PASS: file copy accepts selected file URLs and rejects unrelated images")
        let translate = Skill.defaults.first { $0.id == "translate" }!
        func copied(_ texts:[String], direct:Bool = true, rich:Bool = false) async throws -> SelectionCapture.Result {
            var index = 0
            return try await SelectionCapture.readCopy(board,sourceName:"Any editor",filesOnly:false,verify:direct,
                active:{ true },copy:{
                    guard index < texts.count else { return }
                    let text = texts[index]
                    index += 1
                    board.clearContents()
                    if rich {
                        board.setData(NSAttributedString(string:text).rtf(from:NSRange(location:0,length:text.utf16.count),
                                      documentAttributes:[:])!,forType:.rtf)
                    } else { board.setString(text,forType:.string) }
                })
        }
        let verified = try await copied(["Selected text","Selected text"])
        let direct = TaskSession { _,_ in LocalModel() }
        let editor = InputViewModel(providerStore:store,library:vm.library,session:direct,toolDefaults:prefs)
        editor.select(translate)
        direct.override = provider
        direct.temporary = true
        guard let selected = verified.directText(for:translate) else { fatalError("Missing direct selection") }
        editor.inputText = selected
        direct.prepare(editor,context:context,clearDraft:true)
        for _ in 0..<300 where direct.running { try await Task.sleep(for:.milliseconds(10)) }
        precondition(editor.inputText.isEmpty && direct.output == "Offline answer" && direct.chat.turns.count == 1)
        let rich = try await copied(["Selected","Selected"],rich:true)
        precondition(rich.directText(for:translate) == "Selected")
        print("PASS: plain and RTF copies verified without editor metadata, direct Translate runs exactly once")
        var manual = translate
        manual.direct = false
        let manualCopy = try await copied(["Draft"],direct:false)
        precondition(verified.directText(for:manual) == nil && manualCopy.directText(for:translate) == nil)
        let mismatch = try? await copied(["Selected","Different"])
        let stale = try? await copied([])
        let single = try await copied(["Once"])
        precondition(mismatch == nil && stale == nil && single.directText(for:translate) == nil)
        var active = true
        let interrupted = try? await SelectionCapture.readCopy(board,sourceName:"Any editor",filesOnly:false,
            verify:true,active:{ active },copy:{ active = false })
        precondition(interrupted == nil)
        print("PASS: no direct run for manual shortcuts, lost focus, stale, single or inconsistent copies")
        for visible in [NSRect(x:0,y:60,width:1440,height:816), NSRect(x:-1920,y:-300,width:1920,height:1060),
                        NSRect(x:250,y:1240,width:480,height:310)] {
            for x in [visible.minX,visible.midX,visible.maxX-1] {
                for y in [visible.minY,visible.midY,visible.maxY-1] {
                    for height in [170.0,540.0] {
                        let frame = FloatingPlacement.frame(at:NSPoint(x:x,y:y),size:NSSize(width:660,height:height),in:visible)
                        precondition(visible.contains(frame))
                        if x == visible.minX { precondition(abs(frame.minX-x) <= 12) }
                        if x == visible.maxX-1 { precondition(abs(frame.maxX-x) <= 12) }
                        if y == visible.minY { precondition(abs(frame.minY-y) <= 12) }
                        if y == visible.maxY-1 { precondition(abs(frame.maxY-y) <= 12) }
                    }
                }
            }
        }
        print("PASS: 54 pointer placements, corners, negative origins, small screens and growing replies")
        print("PASS: text preferred over image fallback, ignore invisible selection placeholders")
        precondition(HistoryWriter.floatingTemporary)
        UserDefaults.standard.setVolatileDomain([HistoryWriter.floatingTemporaryKey:false],forName:UserDefaults.argumentDomain)
        precondition(!HistoryWriter.floatingTemporary)
        UserDefaults.standard.setVolatileDomain([HistoryWriter.floatingTemporaryKey:false,HistoryWriter.enabledKey:false],forName:UserDefaults.argumentDomain)
        precondition(HistoryWriter.floatingTemporary && !HistoryWriter.savesChats)
        print("PASS: floating default, persisted chat preference and history opt-out")
    }
}

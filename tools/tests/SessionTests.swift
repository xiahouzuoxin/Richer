import AppKit
import SwiftUI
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
        row.liveExcerpts = [.init(source:.file("/test/one"),text:"do not save")]
        row.fileReferences = ["/test/one"]
        row.pictures = [png]
        chat.append(row,provider:provider)
        let stored = await save()
        precondition(stored)
        let fresh = ModelContext(db)
        let entry = try fresh.fetch(FetchDescriptor<HistoryEntry>()).first!
        let loaded = try entry.conversation()
        precondition(entry.transcript!.count < 10000 && entry.images?.count == 3)
        precondition(loaded.last?.inputs?.first?.data == jpeg && loaded.last?.pictures == [png] && loaded.last?.liveExcerpts == nil)
        let vm = InputViewModel(providerStore:store,library:SkillLibrary(defaults:prefs),toolDefaults:prefs)
        let metadata = try JSONDecoder().decode([ChatSession.Turn].self,from:entry.transcript!)
        precondition(metadata.last?.inputs?.first?.data.isEmpty == true && metadata.last?.pictures == [Data()])
        vm.session.restore(entry,turns:metadata,vm:vm)
        chat = vm.session.chat
        let later = turn("After restore")
        chat.append(later,provider:provider)
        let appended = await save()
        precondition(appended)
        let check = ModelContext(db)
        let savedAgain = try check.fetch(FetchDescriptor<HistoryEntry>()).first!.conversation()
        precondition(savedAgain[3].inputs?.first?.data == jpeg && savedAgain[3].pictures == [png])
        var branch = chat.branch(before:later.id)!
        precondition(branch.removeAttachmentContext(row.id,source:.image(0)))
        let branchSaved = await HistoryWriter.record(in:context,kind:.agent,original:"First",result:"Reply",
            modeOrTargetLang:"free",provider:provider,chat:branch,promoteTemporary:true)
        precondition(branchSaved)
        let copy = try context.fetch(FetchDescriptor<HistoryEntry>()).first { $0.id == branch.id }!
        let copiedTurns = try copy.conversation()
        precondition(copiedTurns[3].inputs?.first?.data == png && copiedTurns[3].pictures == [png])
        precondition(chat.archive?.bytes(row.id.uuidString + "/i/0") == jpeg)
        context.delete(copy)
        try context.save()
        print("PASS: lazy transcript append, branch owner isolation and image slot remapping")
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
        let optOut = UserDefaults.standard.volatileDomain(forName:UserDefaults.argumentDomain)
        UserDefaults.standard.setVolatileDomain(["richer.sendImage":false],forName:UserDefaults.argumentDomain)
        let privateText = try vm.session.makePlan(vm)
        precondition(privateText.requests[0].images.isEmpty)
        UserDefaults.standard.setVolatileDomain(optOut,forName:UserDefaults.argumentDomain)
        precondition(chat.removeAttachmentContext(row.id,source:.image(0)))
        let shifted = await save()
        precondition(shifted)
        let updated = ModelContext(db)
        let kept = try updated.fetch(FetchDescriptor<HistoryEntry>()).first!.conversation()
        precondition(kept[3].inputs?.count == 1 && kept[3].inputs?.first?.data == png && kept[3].inputs?.first?.ocrOnly == true)
        print("PASS: opt-out suppresses old image replay and in-place deletion remaps saved bytes")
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
        precondition(reference[0].fileReferences == [file.path] && reference[0].liveExcerpts == nil)
        let panel = NSHostingView(rootView:SentAttachments(session:local).environment(routed))
        let size = panel.fittingSize
        precondition(size.width == 380 && size.height >= 60 && size.height <= 100, "Single attachment panel: \(size)")
        var heights = [size.height]
        let fixture = TaskSession { _,_ in LocalModel() }
        let preview = InputViewModel(providerStore:store,library:vm.library,session:fixture,toolDefaults:prefs)
        for count in [2, 12, 100] {
            let turns = (0..<count).map { index in
                var item = turn("Group " + String(index))
                item.attachments = ["notes.txt"]
                return item
            }
            fixture.restore(rowsWithFile[0],turns:turns,vm:preview)
            let host = NSHostingView(rootView:SentAttachments(session:fixture).environment(preview))
            heights.append(host.fittingSize.height)
        }
        print("PASS: chat attachment manager heights for 1, 2, 12, 100 groups: \(heights)")
        precondition(heights[0] < heights[1] && heights[1] < heights[2] && heights[2] == heights[3] && heights[3] < 340)
        let firstID = local.chat.turns[0].id
        local.running = true
        local.removeAttachmentContext(firstID,source:.file(file.path))
        precondition(local.hasPrivateContext)
        local.running = false
        local.removeAttachmentContext(firstID,source:.file(file.path))
        precondition(!local.hasPrivateContext && local.chat.turns[0].fileReferences == [file.path])
        precondition(!local.chat.turns[0].contextQuestion.contains("Reference text"))
        var mixed = turn("mixed")
        let paths = ["/folderA/same.pdf","/folderB/same.pdf"]
        var docs = Material.files(paths.map { URL(fileURLWithPath:$0) })
        docs[0].text = "first-only" + String(repeating:"x",count:25000)
        docs[1].text = "second-only"
        var photo = Material(name:"a.png",source:.image(jpeg))
        photo.jpeg = jpeg
        photo.includeImage = true
        var scan = Material(name:"b.png",source:.image(png))
        scan.jpeg = png
        scan.text = "OCR-only"
        mixed.inputs = [.init(data:jpeg,ocrOnly:false),.init(data:png,ocrOnly:true)]
        mixed.imageNames = ["a.png","b.png"]
        mixed.attachments = ["same.pdf","same.pdf"]
        mixed.fileReferences = paths
        mixed.retainExcerpts([docs[0],photo,docs[1],scan])
        var archived = mixed
        archived.imageNames = nil
        archived.attachments += ["a.png","b.png"]
        archived.liveExcerpts = nil
        var restoredChat = ChatSession(turns:[archived])
        precondition(!ChatSession().hasSentAttachments && restoredChat.hasSentAttachments)
        precondition(restoredChat.turns[0].savedImageNames.count == 2)
        precondition(restoredChat.removeAttachmentContext(archived.id,source:.image(0)))
        precondition(restoredChat.turns[0].inputs?.first?.data == png && restoredChat.turns[0].imageNames == ["b.png"] && !restoredChat.turns[0].contextQuestion.contains("a.png"))
        var sample = ChatSession(turns:[mixed])
        precondition(sample.turns[0].contextQuestion.contains("first-only"))
        precondition(sample.removeAttachmentContext(mixed.id,source:.file(paths[0])))
        precondition(!sample.removeAttachmentContext(mixed.id,source:.file(paths[0])))
        precondition(!sample.turns[0].contextQuestion.contains("first-only"))
        precondition(sample.removeAttachmentContext(mixed.id,source:.image(0)))
        precondition(sample.turns[0].inputs?.first?.data == png && sample.turns[0].contextQuestion.contains("OCR-only"))
        precondition(sample.removeAttachmentContext(mixed.id,source:.image(0)))
        precondition(!sample.turns[0].contextQuestion.contains("OCR-only"))
        precondition(sample.turns[0].contextQuestion.contains("second-only") && sample.turns[0].fileReferences == paths)
        print("PASS: per-file removal isolates duplicate filenames, photos and OCR and preserves links")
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
        precondition(!draft.listedTemporary)
        for message in ["First", "Second", "After saving"] {
            draft.inputText = message
            temp.run(try temp.makePlan(draft),store:store,context:context)
            for _ in 0..<200 where temp.running { try await Task.sleep(for:.milliseconds(10)) }
            precondition(temp.error == nil && temp.chat.id == originalID)
            if message == "Second" {
                let before = try context.fetchCount(FetchDescriptor<HistoryEntry>())
                precondition(before == 0 && temp.temporary && draft.listedTemporary)
                await temp.saveTemporary(in:context)
                precondition(!temp.temporary && !temp.saveFailed && !draft.listedTemporary)
            }
        }
        let promoted = try ModelContext(db).fetch(FetchDescriptor<HistoryEntry>())
        let promotedTurns = try promoted[0].conversation()
        precondition(promotedTurns.allSatisfy { $0.engine == .richer && $0.model == "test" && $0.reportedModel == "resolved-local" })
        precondition(promoted.count == 1 && promoted[0].id == originalID &&
                     promotedTurns.map(\.question) == ["First", "Second", "After saving"])
        print("PASS: saving temporary chat preserves all turns, ID and subsequent writes")
        let coordinator = Coordinator(providerStore:store,defaults:prefs)
        let scratch = TaskSession { _,_ in LocalModel() }
        let live = InputViewModel(providerStore:store, library:vm.library, session:scratch,toolDefaults:prefs)
        coordinator.inputController.browser.current = live
        scratch.temporary = true
        scratch.override = provider
        live.inputText = "Unsaved"
        let scratchID = scratch.chat.id
        scratch.prepare(live,context:context,clearDraft:true)
        precondition(!live.listedTemporary && !live.canDiscardTemporary)
        coordinator.discardTemporary([scratchID])
        precondition(scratch.running && scratch.chat.id == scratchID)
        for _ in 0..<200 where scratch.running { try await Task.sleep(for:.milliseconds(10)) }
        precondition(live.listedTemporary && live.canDiscardTemporary && !live.inProgress)
        precondition(coordinator.liveSessions.first === live)
        live.inputText = "draft"
        coordinator.discardTemporary([UUID()])
        precondition(scratch.chat.id == scratchID)
        coordinator.discardTemporary([scratchID])
        precondition(!live.listedTemporary && live.inputText.isEmpty && scratch.chat.turns.isEmpty && scratch.chat.id != scratchID)
        let savedAfterDiscard = try ModelContext(db).fetch(FetchDescriptor<HistoryEntry>())
        precondition(savedAfterDiscard.map(\.id) == [originalID])
        print("PASS: running task protected, temporary completion visible, stale discard ignored, current chat cleared without deleting saved history")
        do {
            let host = Coordinator(providerStore:store, defaults:prefs)
            precondition(host.temporaryLimit == 5)
            let browser = host.inputController.browser
            func visit(_ chat:InputViewModel) {
                if browser.current != nil { host.select(chat) }
                browser.current = chat
                chat.temporaryLastUse = .now
                host.trimTemporaryChats()
            }
            func completed() -> InputViewModel {
                let item = InputViewModel(providerStore:store,library:host.skills,toolDefaults:prefs)
                let row = HistoryEntry(kind:.agent,originalText:"test",resultText:"test",modeOrTargetLang:"free",providerLabel:"Test",modelID:"test")
                item.session.restore(row,turns:promotedTurns,vm:item)
                item.session.temporary = true
                visit(item)
                return item
            }
            let running = completed()
            running.session.running = true
            let approving = completed()
            approving.session.grant = ToolGrant(id:UUID(),title:"Test",detail:"",destination:"")
            let queued = completed()
            queued.session.running = true
            queued.inputText = "still waiting"
            queued.enqueue(context)
            queued.session.running = false
            let draft = completed()
            draft.inputText = "unsent"
            let files = completed()
            files.session.materials.add([Material(name:"draft",source:.selection("text"))])
            let cli = completed()
            cli.session.agentInput.begin(UUID())
            cli.session.agentInput.submit("pending")
            cli.session.agentInput.close()
            let saved = completed()
            saved.session.temporary = false
            var oldest: InputViewModel? = completed()
            weak var released = oldest
            let recent = (0..<4).map { _ in completed() }
            oldest = nil
            precondition(released != nil)
            visit(recent[0])
            let newest = completed()
            precondition(released == nil && host.liveSessions.filter(\.eligibleForTemporaryLimit).count == 5)
            precondition(newest.session.chat.turns.count == 3 && !saved.session.chat.turns.isEmpty)
            host.setTemporaryLimit(2)
            precondition(host.liveSessions.contains { $0 === recent[0] } && recent[1].session.chat.turns.isEmpty)
            host.setTemporaryLimit(1)
            host.setTemporaryLimit(0)
            host.setTemporaryLimit(21)
            precondition(host.temporaryLimit == 1 && browser.current === newest && !newest.session.chat.turns.isEmpty)
            precondition(Coordinator(providerStore:store,defaults:prefs).temporaryLimit == 1)
            for item in [running,approving,queued,draft,files,cli] {
                precondition(host.liveSessions.contains { $0 === item } && !item.session.chat.turns.isEmpty)
            }
            precondition(queued.followUps.count == 1 && draft.inputText == "unsent" && !files.session.materials.items.isEmpty)
            precondition(running.executing && approving.awaitingApproval && !cli.session.agentInput.unconfirmed.isEmpty)
            host.setTemporaryLimit(20)
            running.session.running = false
            host.trimTemporaryChats()
            precondition(host.liveSessions.filter(\.eligibleForTemporaryLimit).count == 2)
            prefs.removeObject(forKey:Coordinator.temporaryLimitKey)
            print("PASS: temporary chat LRU, limits, active window, draft, file, pending CLI, approval, queue and running task protection")
        }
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
        let completed = direct.chat.turns[0]
        let encoded = try JSONEncoder().encode([completed,turn("legacy")])
        let restoredTimes = try HistoryEntry.decode(encoded,images:[:])
        precondition(completed.finishedAt != nil && restoredTimes.first?.finishedAt == completed.finishedAt)
        precondition(restoredTimes.last?.finishedAt == nil)
        print("PASS: per-reply completion time survives history encoding and legacy rows stay undated")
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
        precondition(!HistoryWriter.temporaryByDefault)
        UserDefaults.standard.setVolatileDomain([HistoryWriter.temporaryByDefaultKey:true],forName:UserDefaults.argumentDomain)
        precondition(HistoryWriter.temporaryByDefault)
        UserDefaults.standard.setVolatileDomain([HistoryWriter.temporaryByDefaultKey:false],forName:UserDefaults.argumentDomain)
        precondition(!HistoryWriter.temporaryByDefault)
        UserDefaults.standard.setVolatileDomain([HistoryWriter.temporaryByDefaultKey:false,HistoryWriter.enabledKey:false],forName:UserDefaults.argumentDomain)
        precondition(HistoryWriter.temporaryByDefault && !HistoryWriter.savesChats)
        print("PASS: shared saved default, temporary opt-in, persisted chat preference and history opt-out")
    }
}

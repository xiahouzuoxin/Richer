import AppKit
import PDFKit
import SwiftData
import SwiftUI

@testable import Richer

private final class MenuBarTestDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

@main struct AgentTests {
    @MainActor static func testPluginCommands(_ vm: InputViewModel, _ config:ProviderConfig, _ endpoint:MCPServer, _ prefs:UserDefaults) throws {
        var hidden = endpoint
        hidden.name = "Hidden"
        hidden.id = UUID()
        hidden.disabled = true
        var second = endpoint
        second.name = "Test Server"
        second.id = UUID()
        let saved = prefs.data(forKey:MCPServer.key)
        defer { prefs.set(saved,forKey:MCPServer.key); vm.select(.free); vm.inputText = "" }
        prefs.set(try JSONEncoder().encode([endpoint,hidden,second]),forKey:MCPServer.key)
        let picker = CodexComposer()
        let custom = Skill(name:"Example workflow",instruction:"Test")
        let disabled = Skill(name:"Disabled",enabled:false)
        for engine in [AgentEngine.richer,.codex,.claudeCode,.openCode] {
            for marker in ["/","$"] {
                picker.dismiss()
                picker.update(marker,selection:NSRange(location:1,length:0),folder:nil,engine:engine,
                              skills:Skill.defaults + [custom,disabled],servers:vm.mcpServers)
                let ids = picker.rows.compactMap { row -> UUID? in
                    if case .plugin(let id) = row.action { return id }
                    return nil
                }
                precondition(ids == [endpoint.id,second.id])
                let skills = picker.rows.compactMap { row -> String? in
                    if case .richer(let skill) = row.action { return skill.id }
                    return nil
                }
                precondition(skills == Skill.defaults.map(\.id) + [custom.id])
                picker.dismiss()
            }
        }
        vm.inputText = "📎 $test-server next"
        picker.update(vm.inputText,selection:NSRange(location:15,length:0),folder:nil,engine:.richer,servers:vm.mcpServers)
        precondition(picker.rows.count == 1)
        picker.replace("",vm:vm)
        precondition(vm.inputText == "📎  next")
        picker.update("$125",selection:NSRange(location:4,length:0),folder:nil,engine:.richer,servers:vm.mcpServers)
        precondition(picker.token == nil)
        vm.session.override = config
        vm.select(Skill.defaults[0])
        vm.selectPlugin(second.id)
        vm.selectPlugin(endpoint.id)
        let scoped = try vm.session.makePlan(vm)
        precondition(scoped.skill.id == "free" && scoped.runtime?.servers == [endpoint])
        precondition(scoped.runtime?.candidates.isEmpty == true)
        vm.selectPlugin(endpoint.id)
        precondition(scoped.runtime?.current() == true)
        vm.select(Skill.defaults[0])
        precondition(scoped.runtime?.current() == false && vm.session.routing == TaskRouting())
        vm.select(.free)
        let automatic = try vm.session.makePlan(vm)
        precondition(automatic.runtime?.servers == [endpoint,second])
        vm.selectPlugin(second.id)
        print("PASS: single plugin replacement, repeated selection, Ask exposes both tools")
        let plan = try vm.session.makePlan(vm)
        precondition(plan.runtime?.servers == [second] && plan.runtime?.current() == true)
        second.disabled = true
        prefs.set(try JSONEncoder().encode([endpoint,second]),forKey:MCPServer.key)
        precondition(plan.runtime?.current() == false && (try? vm.session.makePlan(vm)) == nil)
        vm.select(.free)
        let normal = try vm.session.makePlan(vm)
        precondition(normal.runtime?.servers == [endpoint])
        print("PASS: slash and dollar plugin choices across agents, scoped routing, revocation and Ask fallback")
    }

    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do { try await run(); exit(0) }
            catch { fatalError("Agent regression: \(error)") }
        }
        app.run()
    }

    @MainActor static func run() async throws {
        var multi = LLMRequest(model:"fixture",messages:[.init(role:.user,content:"sample")])
        for i in 0..<3 {
            multi.exchanges.append(.init(call:.init(id:"id\(i)",name:"fixture",arguments:"{}"),
                                         output:"result",failed:i == 1,sameResponse:i == 1))
        }
        let wire = multi.wireMessages(.chat)
        precondition(wire.count == 6 && (wire[1]["tool_calls"] as? [[String:Any]])?.count == 2)
        precondition(wire[3]["tool_call_id"] as? String == "id1")
        precondition(multi.wireMessages(.ollama).count == 6 && multi.wireMessages(.claude).count == 5)
        precondition(multi.wireMessages(.responses)[2]["type"] as? String == "function_call")
        print("PASS: parallel calls and results preserve one response across four transports")
        let marker = "<｜DSML｜calls><｜DSML｜invoke name=\"list_tools_3\"></｜DSML｜invoke></｜DSML｜calls>"
        for i in 1...marker.count { precondition(ToolEnvelope.pending(String(marker.prefix(i)))) }
        precondition(ToolEnvelope.leaked(marker))
        precondition(!ToolEnvelope.leaked("Example: " + marker))
        precondition(!ToolEnvelope.leaked("```xml\n" + marker + "\n```"))
        precondition(!ToolEnvelope.pending("Hello") && !ToolEnvelope.leaked("<html>"))
        for count in [1,2,3,6,7,12] {
            let servers = (0..<count).map { MCPServer(name:"Service \($0)") }
            let specs = AgentLoop.discoverySpecs(servers,remaining:Array(servers.indices))
            precondition(specs.map(\.name) == ["discover"])
            let schema = try MCPClient.arguments(specs[0].schema)
            let props = schema["properties"] as! [String:[String:Any]]
            precondition(props["service"]?["enum"] as? [Int] == Array(servers.indices))
            precondition(AgentLoop.discoverySpecs(servers,remaining:[]).isEmpty)
        }
        let catalogServices = (0..<48).map { MCPServer(name:"service\($0) " + String(repeating:"目录",count:100)) }
        let menu = AgentLoop.discoverySpecs(catalogServices,remaining:Array(catalogServices.indices))[0]
        precondition(menu.hint.utf8.count < 3400 && menu.hint.contains("47 service47"))
        precondition(AgentLoop.discoverySpecs(catalogServices,remaining:[47])[0].hint.utf8.count > 200)
        let fixtureClient = MCPClient(MCPServer(name:"Catalog fixture"))
        let valid = MCPTool(name:"same", hint:"", schema:#"{"type":"object"}"#, readOnly:true)
        let large = MCPTool(name:"large", hint:"", schema:String(repeating:" ",count:24000), readOnly:true)
        let entries = try ToolCatalog.prepare([large] + Array(repeating:valid,count:129), client:fixtureClient, start:0)
        precondition(entries.count == 128 && Set(entries.map { $0.2.name }).count == 128)
        precondition(ToolCatalog.summary(start:0, offered:128, total:130).contains("2 omitted"))
        precondition(ToolCatalog.summary(start:128, offered:0, total:1).contains("1 omitted"))
        print("PASS: catalog count, oversized schema, duplicate names and visible omissions")
        let synthetic = (0..<60).map { FunctionSpec(name:"tool_\($0)",hint:"Inspect item",
            schema:#"{"type":"object","description":"\#(String(repeating:"a",count:1200))"}"#) }
        let pages = ToolCatalog.pages(synthetic)
        precondition(pages.count > 1 && pages.flatMap{$0}.map(\.name) == synthetic.map(\.name))
        let projected = ToolCatalog.menu(pages,selected:0)
        func bytes(_ items:[FunctionSpec]) -> Int {
            items.reduce(0) { $0 + $1.schema.utf8.count + $1.name.utf8.count + $1.hint.utf8.count }
        }
        precondition(projected.last?.name == ToolCatalog.selector && bytes(projected) < bytes(synthetic)/3)
        precondition(ToolCatalog.menu(pages,selected:1).first?.name == pages[1][0].name)
        print("PASS: large catalog bytes",bytes(synthetic),"->",bytes(projected))
        var budget = LLMRequest(model:"small",messages:[.init(role:.system,content:"policy"),
            .init(role:.user,content:"old"),.init(role:.assistant,content:String(repeating:"a",count:130000)),
            .init(role:.user,content:"attachment"),.init(role:.user,content:"current")])
        budget.historyCount = 2
        try AgentContext.fit(&budget,protected:budget.messages.count)
        precondition(budget.messages.map(\.content) == ["policy","attachment","current"] && budget.historyCount == 0)
        print("PASS: compact discovery 1–12, split envelopes, literal code and whole-turn budget eviction")
        let delegate = MenuBarTestDelegate()
        NSApplication.shared.delegate = delegate
        defer { withExtendedLifetime(delegate) {} }
        var buffer = String(repeating: "你", count: 800)
        buffer = CaptionViewModel.appending("你好", to: buffer)
        precondition(buffer.count == 800 && buffer.hasSuffix(" 你好"))
        for index in 0..<3600 {
            let phrase = "测试第\(index)句 👩🏽‍💻 English"
            buffer = CaptionViewModel.appending(phrase, to: buffer)
            precondition(buffer.count <= 800 && buffer.hasSuffix(phrase))
        }
        print("PASS: 3600 synthetic caption segments, bounded Unicode context")
        let display = CGRect(x: -1440, y: 300, width: 1440, height: 900)
        let crop = ScreenshotCapture.sourceRect(CGRect(x: -1400, y: 1000, width: 200, height: 80), display: display)
        precondition(crop == CGRect(x: 40, y: 120, width: 200, height: 80))
        precondition(ScreenshotCapture.sourceRect(CGRect(x: 10, y: 10, width: 2, height: 2), display: display) == nil)
        print("PASS: ScreenCaptureKit display-local crop and off-screen rejection")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let bins = folder.appendingPathComponent("versions/node/v22/bin")
        try FileManager.default.createDirectory(at:bins,withIntermediateDirectories:true)
        for agent in LocalAgent.allCases {
            let file = bins.appendingPathComponent(agent.commands[0])
            try Data("fixture".utf8).write(to:file)
            try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:file.path)
            precondition(agent.find(in:[bins.path],apps:[]) == nil)
            try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:file.path)
            precondition(agent.find(in:[bins.path],apps:[])?.path == file.path)
        }
        let paths = LocalAgent.searchPaths(home:folder.path,path:"./bin:/tmp/demo:/tmp/demo")
        precondition(!paths.contains("./bin") && paths.filter { $0 == "/tmp/demo" }.count == 1)
        try FileManager.default.removeItem(at:folder.appendingPathComponent("versions"))
        print("PASS: six local agent families, non-executable rejection and absolute path deduplication")
        let skillFile = folder.appendingPathComponent("SKILL.md")
        let doc = """
        ---
        name: minutes-editor
        description: >-
          Summarize
          meeting notes.
        metadata:
          author: demo
        allowed-tools: Shell
        ---
        # Minutes
        Extract decisions.
        """
        try doc.replacingOccurrences(of: "\n", with: "\r\n").write(to: skillFile, atomically: true, encoding: .utf8)
        let imported = try await SkillImport.load(skillFile)
        precondition(imported.summary == "Summarize meeting notes." && !imported.direct && !imported.builtin)
        precondition(imported.instruction == "# Minutes\nExtract decisions.")
        let root = "https://github.com/demo/skills/"
        let raw = try SkillImport.resolve(root + "tree/main/notes")
        let blob = try SkillImport.resolve(root + "blob/main/notes/SKILL.md?plain=1")
        precondition(raw == blob && raw.absoluteString == "https://raw.githubusercontent.com/demo/skills/main/notes/SKILL.md")
        precondition((try? SkillImport.resolve("file:///etc/hosts")) == nil)
        for bad in ["no header", doc.replacingOccurrences(of: "minutes-editor", with: "bad--name"), String(repeating: "x", count: 96001)] {
            precondition((try? SkillImport.parse(Data(bad.utf8), origin: "demo")) == nil)
        }
        print("PASS: GitHub tree and blob resolution, local YAML, CRLF, untrusted tool declarations and invalid input")
        var lease = try InstanceLease(directory: folder)
        let contender = try InstanceLease(directory: folder)
        precondition(lease?.firstLaunch == true && contender == nil)
        lease = nil
        let successor = try InstanceLease(directory: folder)
        precondition(successor?.firstLaunch == false)
        print("PASS: exclusive instance and clean reacquisition")
        let text = folder.appendingPathComponent("notes.md")
        try "Release date: June 19".write(to: text, atomically: true, encoding: .utf8)
        let invalid = folder.appendingPathComponent("binary.txt")
        try Data([0xff, 0x00]).write(to: invalid)
        let pdf = folder.appendingPathComponent("plan.pdf")
        let label = NSTextField(labelWithString: "Release date: June 12")
        label.frame = NSRect(x: 0, y: 0, width: 320, height: 44)
        try label.dataWithPDF(inside: label.bounds).write(to: pdf)
        let suite = "Richer.AgentTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ProviderStore(defaults: defaults)
        let config = ProviderConfig(
            id: UUID(), kind: .ollama, label: "Test", baseURL: "https://remote.invalid",
            defaultModel: "fake", keychainKeyId: nil)
        store.add(config)
        defer { store.remove(config.id) }
        var local = config
        local.baseURL = "http://127.0.0.1:11434"
        let vm = InputViewModel(
            providerStore: store, library: SkillLibrary())
        let session = vm.session
        session.override = config
        let files = session.materials
        files.add(Material.files([text, text, invalid, folder, pdf]))
        for _ in 0..<500 where files.items.contains(where: { !$0.ready && $0.error == nil }) {
            try await Task.sleep(for: .milliseconds(20))
        }
        precondition(files.items.count == 4 && files.issue != nil)
        precondition(files.items[1].error != nil && files.items[2].folder != nil)
        files.remove(files.items[2].id)
        files.remove(files.items[1].id)
        precondition(files.issue == nil && files.items[1].text.contains("[p.1]"))
        files.move(files.items[1].id, by: -1)
        precondition(files.items[0].name == "plan.pdf")
        session.skill = Skill.retired.first { $0.id == "compare" }!
        session.review = true
        let container = try ModelContainer(
            for: HistoryEntry.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        try await testLongDocument(pdf,store,config,container)
        session.prepare(vm, context: container.mainContext, preview: true)
        guard let plan = session.pending else { fatalError("Explicit preview must not run") }
        precondition(!session.running && plan.requests.count == 2)
        precondition(plan.original.contains("June 19") && !plan.original.contains(folder.path))
        files.remove(files.items[0].id)
        session.run(plan, store: store, context: container.mainContext)
        precondition(session.error != nil && !session.running)
        precondition((try? session.makePlan(vm)) == nil)
        files.clear()
        files.add(Material.files([text]))
        files.clear()
        try await Task.sleep(for: .milliseconds(30))
        precondition(files.items.isEmpty)
        print(
            "PASS: text/PDF, invalid file, folder, dedup, order, cancellation, destination, review, stale approvals and skill constraints"
        )
        var request = LLMRequest(
            model: "fake",
            messages: [
                .init(role: .system, content: "system"), .init(role: .user, content: "first"),
                .init(role: .user, content: "second"),
            ])
        request.images = [Data([1, 2, 3])]
        for format in [LLMRequest.WireFormat.responses, .chat, .claude, .ollama] {
            let rows = request.wireMessages(format)
            precondition(JSONSerialization.isValidJSONObject(rows))
            let body = String(decoding: try JSONSerialization.data(withJSONObject: rows), as: UTF8.self)
            precondition(body.components(separatedBy: "AQID").count == 2)
            precondition(rows.dropLast().last?["content"] as? String == "first")
        }
        print("PASS: four image request formats, only last user message includes images")
        let fake = ScriptedClient()
        let guarded = TaskSession { _, _ in fake }
        vm.inputText = "Keep this draft"
        guarded.materials.add(Material.files([text]))
        for _ in 0..<100 where guarded.materials.issue != nil { try await Task.sleep(for: .milliseconds(10)) }
        guarded.prepare(vm, context: container.mainContext, preview: true)
        guard let original = guarded.pending else { fatalError("Expected confirmation") }
        guarded.pending = nil
        try await Task.sleep(for: .milliseconds(30))
        precondition(!guarded.running && fake.calls == 0)
        var alternative = config
        alternative.defaultModel = "other"
        guarded.override = alternative
        guarded.run(original, store: store, context: container.mainContext)
        precondition(guarded.error != nil && !guarded.running && fake.calls == 0)
        precondition(vm.inputText == "Keep this draft" && guarded.materials.items.count == 1)
        print("PASS: review cancellation and stale model approval sent zero requests, draft retained")
        let item = TaskSession { _, _ in fake }
        item.override = config
        item.review = true
        vm.inputText = "compare"
        item.materials.add(Material.files([text]))
        for _ in 0..<100 where item.materials.issue != nil { try await Task.sleep(for: .milliseconds(10)) }
        item.prepare(vm, context: container.mainContext)
        precondition(item.pending == nil && item.running)
        for _ in 0..<100 where item.running { try await Task.sleep(for: .milliseconds(5)) }
        guard let retry = item.retry else { fatalError("missing checkpoint") }
        precondition(retry.step == 1 && retry.completed == ["answer 1"])
        precondition(item.chat.turns.last?.failureReason != nil && item.chat.pending == nil)
        item.run(retry, store: store, context: container.mainContext)
        for _ in 0..<100 where item.running { try await Task.sleep(for: .milliseconds(5)) }
        precondition(item.output == "answer 3" && item.chat.messages.count == 2 && item.chat.turns.count == 1 && item.chat.turns.first?.failureReason == nil)
        let count = try container.mainContext.fetchCount(FetchDescriptor<HistoryEntry>())
        precondition(count == 1)
        let attachmentRow = try container.mainContext.fetch(FetchDescriptor<HistoryEntry>()).first!
        precondition(attachmentRow.originalText == "compare" && !String(decoding:attachmentRow.transcript!,as:UTF8.self).contains("June 19"))
        item.review = false
        let followup = try item.makePlan(vm)
        precondition(followup.requests[0].messages.contains { $0.content.hasSuffix("] answer 3") })
        item.run(followup, store: store, context: container.mainContext)
        try await Task.sleep(for: .milliseconds(10))
        item.stop()
        try await Task.sleep(for: .milliseconds(200))
        precondition(item.output.isEmpty && !item.running)
        print("PASS: staged streaming, failed-step retry, follow-up, attachment history, late response cancellation")
        let direct = TaskSession { _, _ in ScriptedClient() }
        direct.override = config
        vm.inputText = "First question"
        direct.materials.add([Material(name: "Selection", source: .selection("Selected text"))])
        direct.materials.add(Material.files([pdf]))
        for _ in 0..<200 where direct.materials.issue != nil { try await Task.sleep(for: .milliseconds(10)) }
        let bitmap = label.bitmapImageRepForCachingDisplay(in: label.bounds)!
        label.cacheDisplay(in: label.bounds, to: bitmap)
        let png = bitmap.representation(using: .png, properties: [:])!
        try await testFiles(folder: folder, pdf: pdf, png: png)
        try await testRepository(folder, store, config)
        try await codexTests(store, folder:folder)
        try await agentCLITests(store)
        let photo = Material(name: "sample.png", source: .image(png), recognized:"")
        direct.materials.add([photo])
        for _ in 0..<500 where direct.materials.items.last?.ready != true {
            try await Task.sleep(for: .milliseconds(10))
        }
        try await testImageFallback(png)
        let writingFiles = direct.materials
        let imagePlan = try direct.makePlan(vm)
        precondition(imagePlan.requests[0].images.count == 1 && !direct.requiresReview(imagePlan))
        for question in ["First question", "Follow-up"] {
            vm.inputText = question
            direct.prepare(vm, context: container.mainContext)
            precondition(direct.pending == nil && direct.running)
            for _ in 0..<200 where direct.running { try await Task.sleep(for: .milliseconds(5)) }
            precondition(direct.error == nil && direct.output == "answer 1")
        }
        var sameAccount = config
        sameAccount.defaultModel = "second-model"
        direct.override = sameAccount
        let samePlan = try direct.makePlan(vm)
        precondition(!direct.requiresReview(samePlan))
        var alternate = config
        alternate.id = UUID()
        store.add(alternate)
        direct.override = alternate
        direct.prepare(vm, context: container.mainContext)
        precondition(direct.pending != nil && !direct.running)
        direct.pending = nil
        let switchVM = InputViewModel(providerStore:store,library:vm.library,session:direct)
        switchVM.chooseModel(alternate)
        let manual = try direct.makePlan(vm)
        precondition(!direct.requiresReview(manual) && direct.sharingDestination(store) == alternate.destination)
        precondition(!direct.running && direct.pending == nil)
        direct.prepare(vm,context:container.mainContext,preview:true)
        precondition(direct.pending != nil && !direct.running)
        direct.pending = nil
        var replaced = alternate
        replaced.baseURL = "https://new-endpoint.invalid/v1"
        store.update(replaced)
        let redirected = try direct.makePlan(vm)
        precondition(direct.requiresReview(redirected) && direct.sharingDestination(store) == nil)
        replaced = alternate
        replaced.keychainKeyId = "new-account"
        store.update(replaced)
        let reconnected = try direct.makePlan(vm)
        precondition(direct.requiresReview(reconnected))
        store.update(alternate)
        direct.override = alternate
        precondition(direct.requiresReview(manual))
        print("PASS: manual model choice stays inline, explicit preview, implicit change and new account retain review")
        store.remove(alternate.id)
        store.setActive(config.id)
        let privateCount = try container.mainContext.fetchCount(FetchDescriptor<HistoryEntry>())
        precondition(privateCount == 2)
        let attachmentRecords = try container.mainContext.fetch(FetchDescriptor<HistoryEntry>())
        let restoredFiles = try attachmentRecords.first { $0.id == direct.chat.id }!.conversation()
        precondition(restoredFiles.count == 2 && restoredFiles[0].inputs?.first?.data == imagePlan.requests[0].images.first && restoredFiles[0].attachments.contains("sample.png"))
        precondition(restoredFiles[0].fileReferences == [pdf.path] && restoredFiles[0].question == "First question")
        precondition(restoredFiles[1].fileReferences == nil && restoredFiles[1].attachments.isEmpty)
        precondition(direct.materials.items.isEmpty && samePlan.requests.allSatisfy { $0.images == imagePlan.requests[0].images })
        precondition(!samePlan.original.contains("Selected text") && !samePlan.original.contains(pdf.path))
        print("PASS: attachment consumed once, local link restored with compressed context, no repeated attachment chips")
        let transient = TaskSession { _,_ in EchoFixture() }
        transient.override = config
        transient.temporary = true
        transient.prepare(vm,context:container.mainContext)
        for _ in 0..<200 where transient.running { try await Task.sleep(for:.milliseconds(5)) }
        store.add(alternate)
        let followUp = InputViewModel(providerStore:store,library:vm.library,session:transient)
        followUp.inputText = "Translate again"
        followUp.chooseModel(alternate)
        precondition(!transient.running && transient.pending == nil && followUp.inputText == "Translate again")
        transient.prepare(followUp,context:container.mainContext,clearDraft:true)
        precondition(transient.running && transient.pending == nil && followUp.inputText.isEmpty)
        for _ in 0..<200 where transient.running { try await Task.sleep(for:.milliseconds(5)) }
        precondition(transient.chat.turns.count == 2 && transient.chat.provider?.id == alternate.id)
        store.remove(alternate.id)
        store.setActive(config.id)
        print("PASS: one submit after explicit connection switch completes one follow-up without review")
        let afterTemporary = try container.mainContext.fetchCount(FetchDescriptor<HistoryEntry>())
        precondition(afterTemporary == privateCount && !transient.output.isEmpty)
        print("PASS: saved attachment links without image bytes or original payload, temporary session omitted")
        print("PASS: first remote PDF, image and selection, follow-up, same-account model do not prompt, cross-account history does")
        defaults.set("Previous reply", forKey: "richer.replyInstruction.v1")
        defaults.set("fr", forKey: "richer.translate.primary")
        let previous: [RefinePromptComponent: String] = [.polish: "Earlier prompt", .casual: "Earlier tone"]
        defaults.set(try JSONEncoder().encode(previous), forKey: "richer.refineInstructions.v2")
        var editedTemplate = Skill.retired[0]
        editedTemplate.instruction = "My template"
        defaults.set(try JSONEncoder().encode([editedTemplate, Skill.retired[1]]), forKey: "richer.skills.v1")
        let migrated = SkillLibrary(defaults: defaults)
        precondition(migrated.list.contains(editedTemplate) && !migrated.list.contains(Skill.retired[1]))
        defaults.removeObject(forKey: "richer.skills.v1")
        let lib = SkillLibrary(defaults: defaults)
        precondition(!lib.list.contains { ["summary", "compare"].contains($0.id) })
        print("PASS: removed both stock templates and kept customized prompts")
        let isolatedName = "Richer.Order." + UUID().uuidString
        let orderDefaults = UserDefaults(suiteName: isolatedName)!
        defer { orderDefaults.removePersistentDomain(forName: isolatedName) }
        var restricted = Skill.defaults.filter(\.writing)
        for i in restricted.indices {
            restricted[i].types = ["Text"]
            restricted[i].minItems = 3
            restricted[i].instruction = "User prompt"
        }
        orderDefaults.set(try JSONEncoder().encode(restricted),forKey:"richer.skills.v1")
        orderDefaults.set(true,forKey:"richer.writingSkillsMigrated")
        let sortable = SkillLibrary(defaults: orderDefaults)
        precondition(sortable.list.filter(\.writing).allSatisfy {
            $0.instruction == "User prompt" && $0.types == ["Text","Image","PDF"] && $0.minItems == 1
        })
        let limitedSkill = Skill(name:"Text workflow",instruction:"Check",minItems:2,types:["Text"])
        precondition(limitedSkill.normalizedInputs == limitedSkill)
        print("PASS: writing skills accept all inputs, retaining custom prompts and custom workflow restrictions")
        let protectedSkills = sortable.list
        for skill in protectedSkills { sortable.remove(skill) }
        precondition(sortable.list == protectedSkills && protectedSkills.count == 3)
        var created = Skill(name:"My Plugin",instruction:"Make notes")
        sortable.save(created)
        created.instruction = "Edit notes"
        sortable.save(created)
        precondition(SkillLibrary(defaults:orderDefaults).list.last == created)
        sortable.remove(created)
        precondition(sortable.list == protectedSkills)
        print("PASS: built-in skill plugins remain editable and protected, custom skills save, edit and remove")
        let firstSkill = sortable.prompts[0]
        let dictionaryIndex = sortable.list.firstIndex { $0.id == "dictionary" }!
        sortable.movePrompts(fromOffsets: IndexSet(integer: 0), toOffset: sortable.prompts.count)
        let restoredOrder = SkillLibrary(defaults:orderDefaults)
        precondition(restoredOrder.prompts.last == firstSkill && restoredOrder.list[dictionaryIndex].id == "dictionary")
        let orderedProviders = ProviderStore(defaults: orderDefaults)
        var second = config
        second.id = UUID()
        second.label = "Second"
        orderedProviders.add(config)
        orderedProviders.add(second)
        orderedProviders.move(fromOffsets: IndexSet(integer: 1), toOffset: 0)
        let reloaded = ProviderStore(defaults: orderDefaults)
        precondition(reloaded.providers == [second, config] && reloaded.activeProvider?.id == config.id)
        print("PASS: skill and provider reorder survives reload with stable IDs and active provider")
        let dictionary = orderedProviders.eudicSetup
        orderedProviders.add(dictionary)
        var duplicate = dictionary
        duplicate.id = UUID()
        orderedProviders.add(duplicate)
        orderedProviders.move(fromOffsets:IndexSet(integer:3),toOffset:0)
        let protectedStore = ProviderStore(defaults:orderDefaults)
        precondition(!protectedStore.canRemove(dictionary.id) && protectedStore.canRemove(duplicate.id))
        protectedStore.remove(dictionary.id)
        protectedStore.remove(duplicate.id)
        precondition(protectedStore.providers.last == dictionary && protectedStore.activeProvider?.id == config.id)
        print("PASS: default Eudic survives reorder and removal attempts without changing the active LLM")
        precondition(lib.list[0].primaryTarget == "fr" && lib.list[1].instruction.hasPrefix("Earlier prompt"))
        precondition(lib.list[1].adjustment(.casual) == "Earlier tone" && !lib.list.contains { $0.id == "reply" })
        for var skill in lib.list.filter(\.writing) {
            skill.instruction = "Custom \(skill.id) {{materials}} {{input}}"
            skill.format = "JSON"
            lib.save(skill)
            let test = TaskSession(materials: writingFiles) { _, _ in EchoFixture() }
            test.skill = skill
            vm.inputText = ""
            let filesOnly = try test.makePlan(vm)
            precondition(filesOnly.requests[0].images.count == 1 && filesOnly.privateSession)
            precondition(filesOnly.original.contains("Selected text"))
            vm.inputText = "Original request"
            test.prepare(vm, context: container.mainContext)
            for _ in 0..<100 where test.running { try await Task.sleep(for: .milliseconds(5)) }
            precondition(test.output == "Previous answer" && test.chat.turns.count == 1)
            vm.inputText = "Continue"
            let plan = try test.makePlan(vm)
            let request = plan.requests[0]
            let content = request.messages.map(\.content).joined(separator: "\n")
            precondition(request.images.isEmpty && !test.requiresReview(plan) && test.materials.items.isEmpty)
            precondition(request.messages.last?.content == "Continue" && !content.contains("<input>") && !content.contains("<materials>"))
            precondition(!content.contains("Selected text"))
            precondition(content.contains("Custom " + skill.id) && content.contains("Previous answer"))
            precondition(content.contains("plan.pdf") && content.contains("Output format: JSON"))
            precondition(!content.contains("{{") && !content.contains("Earlier prompt") && !content.contains("Previous reply"))
            vm.inputText = ""
            precondition((try? test.makePlan(vm)) == nil)
            vm.inputText = "Follow-up"
            precondition(SkillLibrary(defaults: defaults).list.contains(skill))
        }
        print("PASS: migrated Writing preferences and editable prompts, PDF, image, selection, file-only, text-only follow-up across writing skills")
        let cleaner = AnswerText(source: "Continue")
        for part in ["<", "<in", "<input>", "<input>Continue</in", "<input>Continue</input>"] {
            let clean = cleaner.clean(part, streaming: true)
            precondition(!clean.contains("<") && !clean.contains(">"))
        }
        precondition(cleaner.clean(" <input>Continue</input> ") == "Continue")
        precondition(cleaner.clean("<materials><text>Hello</text></materials>") == "Hello")
        for literal in ["<div>HTML</div>", "Code: <input>example</input>", "```html\n<input>\n```", "<input>"] {
            precondition(cleaner.clean(literal) == literal)
        }
        let literal = "<input>keep</input>"
        precondition(AnswerText(source: literal).clean(literal) == literal)
        print("PASS: split streaming envelopes are hidden, user HTML and code survive")
        let parsed = ChatGPTAuth.parseModels(["models": [["slug": "one", "visibility": "list"], ["slug": "hidden", "visibility": "hide"]]])
        precondition(parsed.map(\.id) == ["one"] && ChatGPTAuth.parseModels(["data": [["id": "two"]]]).first?.id == "two")
        for kind in ProviderKind.allCases where kind.engine == nil {
            let endpoint = ProviderConfig.defaultBaseURL(for:kind)
            let old = ProviderConfig(id: UUID(), kind: kind, label: "Fixture", baseURL: endpoint.isEmpty ? "https://example.invalid" : endpoint,
                defaultModel: "original", keychainKeyId: UUID().uuidString)
            store.add(old)
            var draft = ProviderDraft(from: old)
            precondition(draft.apiKey == nil)
            draft.label = "Edited"
            draft.availableModels = ["next", "other"]
            draft.defaultModel = "next"
            let saved = try draft.persist(in: store) { _, _ in fatalError("unexpected credential write") }
            precondition(saved.keychainKeyId == old.keychainKeyId && saved.modelChoices.contains("other"))
            let loaded = ProviderStore(defaults: defaults).providers.first { $0.id == old.id }
            precondition(loaded == saved && saved.defaultModel == "next")
            if kind == .chatgpt {
                store.cacheModels(["a", "b"], for: saved)
                let cached = ProviderStore(defaults: defaults).providers.first { $0.id == old.id }!
                precondition(cached.defaultModel == "next" && cached.modelChoices == ["a", "b"])
                var stale = saved
                stale.keychainKeyId = UUID().uuidString
                store.cacheModels(["stale"], for: stale)
                precondition(store.providers.first { $0.id == old.id } == cached)
                var reconnect = ProviderDraft(from: cached)
                reconnect.pendingRegistration = ChatGPTCredentials(clientID: "fixture", subject: "fake",
                    email: "local@example.invalid", accessToken: "secret-fixture-only", expiresAt: .distantFuture, scopes: [])
                reconnect.defaultModel = "new-A"
                reconnect.availableModels = ["new-A", "new-B"]
                precondition((try? reconnect.persist(in: store) { _, _ in false }) == nil)
                precondition(ProviderStore(defaults: defaults).providers.first { $0.id == old.id } == cached)
                var written = ""
                let changed = try reconnect.persist(in: store) { _, account in written = account; return true }
                precondition(changed.id == cached.id && changed.keychainKeyId != cached.keychainKeyId)
                precondition(written == "chatgpt." + changed.keychainKeyId! && changed.modelChoices == ["new-A", "new-B"])
                precondition((try? reconnect.persist(in: store) { _, _ in fatalError("stale reconnect") }) == nil)
                var switcher = ProviderDraft(from: changed)
                switcher.defaultModel = "new-B"
                let switched = try switcher.persist(in: store) { _, _ in fatalError("unexpected key write") }
                precondition(switched.keychainKeyId == changed.keychainKeyId && switched.defaultModel == "new-B")
                precondition(ProviderStore(defaults: defaults).providers.first { $0.id == old.id } == switched)
                let stored = defaults.data(forKey: "richer.providers.v1")!
                precondition(!String(decoding: stored, as: UTF8.self).contains("secret-fixture-only"))
                print("PASS: fresh registration, failed save rollback, stale rejection, two-model switch, no token in preferences")
                print("PASS: refreshed subscription model list persists without changing the current model or accepting stale account data")
            }
            if kind.requiresAPIKey {
                draft.baseURL = "https://other.invalid"
                precondition((try? draft.persist(in: store) { _, _ in fatalError() }) == nil)
                draft.apiKey = "fixture"
                if kind == .openRouter {
                    precondition((try? draft.persist(in:store) { _,_ in fatalError("wrong origin") }) == nil)
                    draft.baseURL = endpoint
                }
                precondition((try? draft.persist(in: store) { _, _ in false }) == nil)
                precondition(store.providers.first { $0.id == old.id } == saved)
            }
        }
        print("PASS: nine provider kinds, metadata-only save, model persistence, endpoint isolation and failed credential save")

        let custom = Skill(
            name: "Meeting notes", instruction: "Summarize {{materials}} for {{input}}.", providerID: config.id)
        lib.save(custom)
        precondition(SkillLibrary(defaults: defaults).list.last == custom)
        precondition(ProviderStore(defaults: defaults).activeProvider == config)
        let popup = PopupViewModel(input: vm, intent: .refine)
        session.output = "same answer"
        var expanded = false
        popup.onExpand = { expanded = true }
        popup.expand()
        popup.cancel()
        precondition(expanded && session.output == "same answer" && popup.session === vm.session)
        session.invalidate()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.writeObjects([text as NSURL, pdf as NSURL])
        precondition(Material.pasteboard(board).map(\.name) == ["notes.md", "plan.pdf"])
        testLayoutReuse()
        try await testPresentation(png: png, store: store)
        let oversized = folder.appendingPathComponent("large.txt")
        try Data(count: 20 * 1024 * 1024 + 1).write(to: oversized)
        let rejected = try? await MaterialReader.shared.read(Material.files([oversized])[0])
        precondition(rejected == nil)
        let many = (0..<9).map { Material(name: "item-\($0)", source: .selection("text")) }
        files.add(many)
        precondition(files.items.count == 8 && files.notice != nil)
        files.clear()
        print(
            "PASS: persisted skill/provider, popup handoff, multi-file pasteboard and size/count limits"
        )
        var long = Material(name: "中文.md", source: .selection(""))
        long.text = String(repeating: "甲乙丙🍎", count: 18000)
        let chunks = TaskSession.summaryBatches(items: [long], model: "fake", instruction: "Summarize", input: "")
        let joined = chunks.dropLast().map { $0.messages[1].content.split(separator: "\n", maxSplits: 1)[1] }.joined()
        precondition(chunks.count == 4 && joined == long.text)
        var small = long
        small.text = "前言"
        precondition(TaskSession.languageSample([small, long]) == String((small.text + "\n" + long.text).prefix(4000)))
        precondition(chunks[0].messages[1].content.hasPrefix("[中文.md, part 1]\n"))
        long.text = "modified"
        precondition(chunks[0].messages[1].content.contains("甲乙丙🍎"))
        print("PASS: lossless multilingual summary batching with final reduction")
        if let port = ProcessInfo.processInfo.environment["RICHER_TEST_PORT"].flatMap(UInt16.init) {
            let fixtureEnv = ProcessInfo.processInfo.environment
            try await oauthTest(port)
            var servers = [MCPServer(name: "HTTP", endpoint: "http://127.0.0.1:\(port)/mcp")]
            if let python = fixtureEnv["MCP_PYTHON"], let script = fixtureEnv["MCP_FIXTURE"] {
                servers.append(MCPServer(name: "stdio", endpoint: python, local: true, arguments: script + "\n--stdio"))
            }
            for server in servers {
                let mcp = MCPClient(server)
                let tools = try await mcp.connect()
                precondition(tools.map(\.name) == ["echo"])
                let answer = try await mcp.call("echo", arguments: #"{"value":"会议记录"}"#)
                precondition(answer == "会议记录")
                do {
                    _ = try await mcp.call("echo", arguments: #"{"value":"reject"}"#)
                    fatalError("Expected tool error")
                } catch let issue as ToolFailure { precondition(issue.localizedDescription == "reject") }
                print("PASS: MCP \(server.name) initialization, pagination, call, Unicode and tool error")
            }
            precondition((try? MCPClient.arguments("[]")) == nil)
            precondition((try? MCPServer(name: "bad", endpoint: "http://example.org/mcp").validate()) == nil)
            let extSuite = suite + ".extensions"
            let extDefaults = UserDefaults(suiteName: extSuite)!
            defer { extDefaults.removePersistentDomain(forName: extSuite) }
            SkillLibrary(defaults: extDefaults).save(imported)
            precondition(SkillLibrary(defaults: extDefaults).list.last == imported)
            let demoLibrary = SkillLibrary(defaults: extDefaults)
            var endpoint = servers[0]
            precondition(MCPTool.declaresReadOnly(["readOnlyHint":true]))
            precondition(!MCPTool.declaresReadOnly(["readOnlyHint":1]))
            precondition(!MCPTool.declaresReadOnly(["readOnlyHint":true,"destructiveHint":true]))
            precondition(!MCPTool.declaresReadOnly(nil))
            endpoint.trustReadOnly = nil
            print("PASS: automatic MCP approval rejects ambiguous, numeric and destructive hints")
            extDefaults.set(try JSONEncoder().encode([endpoint]), forKey: MCPServer.key)
            let robot = RoutingFixture()
            let task = TaskSession(clientFactory: { _, _ in robot })
            let testVM = InputViewModel(providerStore: store, library: demoLibrary, session: task, toolDefaults: extDefaults)
            try testPluginCommands(testVM, config, endpoint, extDefaults)
            testVM.select(.free)
            task.override = config
            testVM.inputText = "Make notes from the test tool."
            try await testDirectWriting(testVM,config,extDefaults)
            try await testAgentLoop(testVM,config,port)
            let historySize = try container.mainContext.fetchCount(FetchDescriptor<HistoryEntry>())
            task.prepare(testVM, context: container.mainContext)
            for _ in 0..<500 where task.running { try await Task.sleep(for: .milliseconds(10)) }
            precondition(!task.running && task.error == nil && task.output == "Verified", task.error ?? task.status)
            precondition(task.chat.turns.last?.skillID == imported.id && task.steps.count == 1)
            let after = try container.mainContext.fetchCount(FetchDescriptor<HistoryEntry>())
            precondition(after == historySize + 1)
            print("PASS: auto skill selection, model override, trusted MCP call, final answer, MCP history and direct fixed translation")
            task.override = .codex("test-model")
            let nativePlan = try task.makePlan(testVM)
            guard let bridge = try await AgentBridge.start(nativePlan,session:task) else { fatalError("Missing MCP bridge") }
            let proxy = MCPClient(MCPServer(name:"proxy",endpoint:"/usr/bin/nc",local:true,arguments:"-U\n"+bridge.path))
            let advertised = try await proxy.connect()
            let observer = MCPClient(proxy.server)
            let secondCatalog = try await observer.connect()
            precondition(secondCatalog.map(\.name) == advertised.map(\.name))
            precondition(advertised.map(\.name) == ["richer_skill","richer_discover","richer_call"])
            let instructions = try await proxy.call("richer_skill",arguments:MCPClient.json(["id":imported.id]))
            precondition(instructions.contains("Extract decisions."))
            let list = try await proxy.call("richer_discover",arguments:#"{"server":0}"#)
            precondition(list.contains("0.echo"))
            task.grantChanged = { [weak task] in
                guard let grant = task?.grant else { return }
                Task { @MainActor in task?.allow(grant.id) }
            }
            defer { task.grantChanged = nil }
            let value = try await proxy.call("richer_call",arguments:#"{"name":"0.echo","arguments":{"value":"Richer"}}"#)
            task.grantChanged = nil
            precondition(value == "Richer")
            bridge.stop()
            precondition(!FileManager.default.fileExists(atPath:bridge.path))
            print("PASS: native agent skill and lazy MCP over stdio, scoped socket cleanup")
            task.override = config
            endpoint.trustReadOnly = false
            extDefaults.set(try JSONEncoder().encode([endpoint]), forKey:MCPServer.key)
            task.invalidate()
            task.prepare(testVM, context: container.mainContext)
            for _ in 0..<300 where task.grant == nil && task.running { try await Task.sleep(for: .milliseconds(10)) }
            guard let approval = task.grant else { fatalError(task.error ?? "Missing approval") }
            task.allow(UUID())
            precondition(task.grant != nil && approval.detail.contains("fixture"))
            task.stop()
            task.allow(approval.id)
            try await Task.sleep(for: .milliseconds(30))
            precondition(task.grant == nil && task.output.isEmpty && !task.running && task.steps.isEmpty)
            print("PASS: untrusted tool waits for approval, Stop invalidates old grants")
            let demo = TaskSession()
            demo.skill = imported
            demo.materials.add([Material(name: "MCP · echo", source: .selection("会议记录"))])
            try await Task.sleep(for: .milliseconds(100))
            let demoPlan = try demo.makePlan(vm)
            precondition(demoPlan.requests.first!.messages.first!.content.contains(imported.instruction))
            precondition(demoPlan.requests.first!.messages.contains { $0.content.contains("会议记录") })
            print("PASS: reloaded skill and MCP text attachment in model context without sending")
            extDefaults.removeObject(forKey:MCPServer.key)
            var fixture = local
            fixture.baseURL = "http://127.0.0.1:\(port)"
            fixture.defaultModel = "success"
            store.update(fixture)
            testVM.resetForFreshInput()
            precondition(task.routing == TaskRouting())
            testVM.inputText = "Compare this request"
            print("PASS: task-local MCP grants and automatic routing clear on New")
            try await testSinglePlugin(InputViewModel(providerStore: store, library: demoLibrary, toolDefaults: extDefaults), fixture)
            vm.inputText = "Synthetic loopback test"
            let good = TaskSession()
            let failed = TaskSession()
            let slow = TaskSession()
            good.override = fixture
            fixture.defaultModel = "unavailable"
            failed.override = fixture
            fixture.defaultModel = "slow"
            slow.override = fixture
            for test in [good, failed, slow] {
                test.materials.add(Material.files([text]))
                for _ in 0..<200 where test.materials.issue != nil { try await Task.sleep(for: .milliseconds(5)) }
                test.prepare(vm, context: container.mainContext)
            }
            for _ in 0..<500 where slow.output.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
            precondition(slow.output == "第一段" && slow.running)
            slow.stop()
            try await Task.sleep(for: .milliseconds(500))
            precondition(slow.output == "第一段" && !slow.running)
            precondition(good.output == "第一段第二段" && good.error == nil && !good.running)
            precondition(failed.error != nil && failed.retry != nil && !failed.running)
            failed.override = good.override
            precondition(vm.inputText == "Synthetic loopback test" && !failed.running)
            let dialog = TaskSession()
            fixture.defaultModel = "dialog"
            dialog.override = fixture
            for (index, question) in ["Start", "Continue", "Shorten it"].enumerated() {
                vm.inputText = question
                dialog.prepare(vm, context: container.mainContext)
                precondition(dialog.chat.turns.count == index && dialog.chat.pending?.question == question)
                for _ in 0..<300 where dialog.running { try await Task.sleep(for: .milliseconds(5)) }
                precondition(dialog.chat.turns.count == index + 1 && dialog.error == nil)
                precondition(dialog.output == "Part " + String(index + 1))
                precondition(dialog.chat.turns.last?.usage?.requests == 1 && dialog.chat.turns.last?.usage?.firstTextMS != nil)
            }
            let transcript = dialog.chat.messages
            precondition(transcript.filter { $0.role == .user }.map(\.content) == ["Start","Continue","Shorten it"])
            precondition(transcript.filter { $0.role == .assistant }.map { $0.content.components(separatedBy:"] ").last! } == ["Part 1","Part 2","Part 3"])
            let reopened = ModelContext(container)
            let dialogID = dialog.chat.id
            let rows = try reopened.fetch(FetchDescriptor<HistoryEntry>(predicate:#Predicate { $0.id == dialogID }))
            guard let row = rows.first, rows.count == 1, row.turnCount == 3, row.id == dialog.chat.id else {
                fatalError("Expected a single session for all three requests")
            }
            let restored = TaskSession { _, _ in EchoFixture() }
            restored.restore(row, turns: try row.conversation(), vm: vm)
            precondition(restored.chat.turns.map(\.usage) == dialog.chat.turns.map(\.usage))
            precondition(restored.chat.messages.map(\.content) == dialog.chat.messages.map(\.content))
            vm.inputText = "One more"
            let next = try restored.makePlan(vm)
            precondition(!restored.requiresReview(next) && next.requests[0].messages.count == 8)
            restored.prepare(vm, context: reopened)
            for _ in 0..<100 where restored.running { try await Task.sleep(for: .milliseconds(5)) }
            let continued = try reopened.fetch(FetchDescriptor<HistoryEntry>(predicate:#Predicate { $0.id == dialogID }))
            precondition(continued.count == 1 && continued.first?.turnCount == 4)
            print("PASS: three turns in one stored session, resume in fresh context and append fourth turn")
            dialog.invalidate()
            precondition(dialog.chat.turns.isEmpty && dialog.chat.pending == nil && dialog.output.isEmpty)
            print("PASS: three real loopback turns, retained transcript, no transport tags, clean reset")
            store.update(config)
            print("PASS: loopback Ollama NDJSON, HTTP 503 isolation, delayed cancellation, no resend on model switch")
        }
        let view = InputView(viewModel: vm, onPinChanged: { _ in }, onOpenHistory: {})
        let host = NSHostingView(rootView: view.modelContainer(container))
        host.frame = NSRect(x: 0, y: 0, width: 680, height: 460)
        host.layoutSubtreeIfNeeded()
        precondition(host.fittingSize.width <= 700)
        if let path = ProcessInfo.processInfo.environment["RICHER_SNAPSHOT"] {
            vm.resetForFreshInput()
            NSApp.applicationIconImage = NSImage(
                contentsOfFile: "Richer/Resources/Assets.xcassets/AppIcon.appiconset/icon_32x32@2x.png")
            let controller = InputWindowController()
            controller.prepare(viewModel: vm, modelContainer: container, onOpenHistory: {})
            let window = controller.panel!
            let content = window.contentView!
            func capture(_ suffix: String, dark: Bool = false) async throws {
                window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                try await Task.sleep(for: .milliseconds(250))
                content.layoutSubtreeIfNeeded()
                print("Snapshot", suffix, content.bounds)
                let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds)!
                content.cacheDisplay(in: content.bounds, to: bitmap)
                let file = URL(fileURLWithPath: path).deletingPathExtension().appendingPathExtension(suffix + "png")
                try bitmap.representation(using: .png, properties: [:])!.write(to: file)
            }
            let fixture = ProviderStore(defaults: UserDefaults(suiteName: suite + ".ui")!)
            defer { UserDefaults.standard.removePersistentDomain(forName: suite + ".ui") }
            for kind in [ProviderKind.zhipu, .eudic, .deepseek, .chatgpt] {
                fixture.add(ProviderConfig(id: UUID(), kind: kind, label: kind.displayName,
                    baseURL: ProviderConfig.defaultBaseURL(for: kind), defaultModel: kind.defaultModels.first ?? "",
                    keychainKeyId: UUID().uuidString))
            }
            let coordinator = Coordinator(providerStore: fixture)
            func snapshot<V: View>(
                _ name: String, _ view: V, _ width: CGFloat = 730, _ height: CGFloat = 570,
                dark: Bool = false
            ) async throws {
                let host = NSHostingView(
                    rootView: view.environment(coordinator).modelContainer(container).background(
                        Color(nsColor: .windowBackgroundColor)))
                let panel = NSPanel(
                    contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                    styleMask: [.borderless], backing: .buffered, defer: false)
                panel.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                host.sizingOptions = []
                panel.contentView = host
                if name == "visiblePlot" {
                    panel.ignoresMouseEvents = true
                    panel.orderFrontRegardless()
                }
                defer { panel.orderOut(nil) }
                try await Task.sleep(for: .milliseconds(160))
                host.layoutSubtreeIfNeeded()
                let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let file = URL(fileURLWithPath: path).deletingPathExtension().appendingPathExtension(name + ".png")
                try bitmap.representation(using: .png, properties: [:])!.write(to: file)
                print("Snapshot", name, host.bounds)
                if name == "denseDark" {
                    func tableView(_ view:NSView) -> NSScrollView? {
                        if let scroll = view as? NSScrollView, scroll.documentView is NSTextView { return scroll }
                        for child in view.subviews {
                            if let match = tableView(child) { return match }
                        }
                        return nil
                    }
                    guard let scroll = tableView(host), let text = scroll.documentView as? NSTextView,
                          text.isSelectable, !text.isEditable, text.frame.width > scroll.contentSize.width,
                          text.frame.height > 300, scroll.contentSize.height >= text.frame.height - 1
                    else { fatalError("Clipped or missing native table") }
                    let range = (text.string as NSString).range(of:"华东地区")
                    precondition(range.location != NSNotFound)
                    text.setSelectedRange(range)
                    scroll.contentView.scroll(to:NSPoint(x:100,y:0))
                    scroll.reflectScrolledClipView(scroll.contentView)
                    precondition(scroll.contentView.bounds.minX > 0 && text.selectedRange() == range)
                    print("PASS: narrow table scrolls horizontally with selection and all rows intact")
                }
                panel.contentView = nil
            }
            let tableSample = """
            **最近一周 · 每日转化率**

            | 日期 | 新增用户 | 转化率 | 说明 |
            | :--- | ---: | ---: | --- |
            | 12/21 | 1,238 | 12.45% | 常规投放 |
            | 12/22 | 952 | **8.32%** | 节假日，样本量较小 |
            | 12/23 | 1,042 | 10.50% | 恢复至正常区间 |

            以上为测试数据。
            """
            try await snapshot("table", AnswerView(source: tableSample).padding(), 610, 300)
            try await snapshot("tableNarrow", AnswerView(source: tableSample, streaming:true).padding(), 340, 300, dark:true)
            let wide = "| 日期 | Count | Cost | Rate | Region | Orders | Average | Score |\n| --- | ---: | ---: | ---: | --- | ---: | ---: | ---: |\n"
                + (1...12).map { "| 12/\($0) | 1,238 | 144 | 13% | 华东地区 | 301 | 3.84 | 98 |" }.joined(separator:"\n")
            let emphasis = wide.replacingOccurrences(of:"| 98 |",with:"| **98** |")
            guard case .table(let metrics) = AnswerTable.blocks(emphasis)?.first,
                  let sheet = TabularText(table:metrics,rows:metrics.rows,size:16,alignments:metrics.headers.indices.map(metrics.alignment))
            else { fatalError("Bold totals should use TextKit") }
            let total = (sheet.body.string as NSString).range(of:"98")
            precondition(total.location != NSNotFound && !sheet.body.string.contains("**"))
            let font = sheet.body.attribute(.font,at:total.location,effectiveRange:nil) as! NSFont
            precondition(font.fontDescriptor.symbolicTraits.contains(.bold))
            let smaller = Array(metrics.rows.prefix(2))
            precondition(TabularText(table:metrics,rows:smaller,size:16,alignments:metrics.headers.indices.map(metrics.alignment)) != nil)
            var mixed = metrics.rows
            mixed[0][0] = "测🙂 **bold** + **二**"
            let alignments = metrics.headers.indices.map(metrics.alignment)
            let rich = TabularText(table:metrics,rows:mixed,size:16,alignments:alignments)!
            for label in ["bold","二","测🙂"] {
                let location = (rich.body.string as NSString).range(of:label).location
                let style = rich.body.attribute(.font,at:location,effectiveRange:nil) as! NSFont
                precondition(style.fontDescriptor.symbolicTraits.contains(.bold) == (label != "测🙂"))
            }
            for sample in ["*italic*","[link](https://example.com)",String(repeating:"字",count:35)] {
                mixed[0][0] = sample
                precondition(TabularText(table:metrics,rows:mixed,size:16,alignments:alignments) == nil)
            }
            print("PASS: selectable mixed bold totals preserve UTF-16 runs, wrapping and links fall back")
            try await snapshot("dense",AnswerView(source:emphasis),860,515)
            try await snapshot("denseDark",AnswerView(source:wide),480,515,dark:true)
            let cliTask = TaskSession()
            cliTask.override = .codex("test-model")
            let cliCatalog = CodexCatalog(models:["test-model","another"], skills:[
                CodexSkill(name:"project-notes", path:"local"), CodexSkill(name:"review",path:"review")],
                servers:["Tools"], login:"chatgpt")
            try await snapshot("agentSettings", SettingsScene(initial:.agents), 930, 640)
            session.override = .codex()
            vm.inputText = "/"
            try await capture("codexCommands.")
            precondition(content.bounds.height == 520)
            let commandEditor = window.initialFirstResponder as! RicherInputTextView
            window.makeFirstResponder(commandEditor)
            let shortcuts = CodexComposer()
            shortcuts.update("/",selection:NSRange(location:1,length:0),folder:nil,engine:.codex,
                             skills:vm.pickerSkills,servers:vm.pickerTools)
            let mention = shortcuts.rows.firstIndex { $0.title == "/mention" }!
            for _ in 0..<mention {
                commandEditor.doCommand(by:#selector(NSResponder.moveDown(_:)))
            }
            commandEditor.doCommand(by:#selector(NSResponder.insertTab(_:)))
            try await Task.sleep(for:.milliseconds(150))
            precondition(vm.inputText == "@" && !session.running)
            vm.inputText = "请检查 @"
            try await capture("codexFiles.")
            precondition(content.bounds.height < 520 && content.bounds.height > 190)
            commandEditor.doCommand(by:#selector(NSResponder.cancelOperation(_:)))
            try await Task.sleep(for:.milliseconds(150))
            precondition(vm.inputText == "请检查 @" && content.bounds.height == 170)
            print("PASS: native Codex keyboard navigation, Tab mention, compact workspace picker and Escape")
            vm.inputText = ""
            try await snapshot("codex", CodexSettings(session:cliTask,catalog:cliCatalog), 350, 505)
            var preview = config
            preview.label = "Ollama"
            preview.defaultModel = "qwen2.5"
            store.update(preview)
            session.override = preview
            try await capture("empty.")
            precondition(content.bounds.height == 170)
            vm.inputText = "测"
            try await Task.sleep(for: .milliseconds(150))
            precondition(content.bounds.height == 170)
            print("PASS: first character leaves panel geometry unchanged")
            vm.inputText = "找出两份材料里不一致的里程碑，标明出处。"
            guard let editor = window.initialFirstResponder as? RicherInputTextView else {
                fatalError("No initial editor")
            }
            window.makeFirstResponder(editor)
            let paste = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: "v", charactersIgnoringModifiers: "v",
                isARepeat: false, keyCode: 9)!
            let handler = editor.accept
            var pasted = false
            editor.accept = { _ in pasted = true; return true }
            let handled = window.performKeyEquivalent(with: paste)
            editor.accept = handler
            precondition(handled && pasted)
            print("PASS: Command-V routes to focused InputPanel editor without reading user data")
            precondition(editor.accept?(board) == true && editor.accept?(board) == true)
            precondition(files.items.map(\.name) == ["notes.md", "plan.pdf"])
            precondition(!session.running && session.pending == nil)
            print("PASS: native editor file import twice, stable order, no duplicate or automatic run")
            try await capture("")
            precondition(content.bounds.height == 214 && session.skill.id == "free")
            try await capture("dark.", dark: true)
            let draftWithFiles = vm.inputText
            vm.inputText = "/"
            try await Task.sleep(for: .milliseconds(160))
            precondition(content.bounds.height > 300 && window.initialFirstResponder === editor)
            vm.inputText = draftWithFiles
            try await Task.sleep(for: .milliseconds(160))
            precondition(content.bounds.height == 214 && files.items.count == 2)
            print("PASS: attachments stay compact and slash opens the plugin palette")
            let card = ImageRenderer(content: HStack(spacing: 14) {
                Image(systemName: "calendar").font(.system(size: 36)).foregroundStyle(.white)
                VStack(alignment: .leading) {
                    Text("Richer").font(.headline).foregroundStyle(.white.opacity(0.8))
                    Text("Release date: June 12").font(.title2.bold()).foregroundStyle(.white)
                }
            }.padding(20).background(Color.indigo))
            card.scale = 2
            let cardPNG = NSBitmapImageRep(cgImage: card.cgImage!).representation(using: .png, properties: [:])!
            let visualVM = InputViewModel(providerStore: store,
                library: vm.library, session: TaskSession { _, _ in PictureFixture(png: cardPNG) })
            let visual = visualVM.session
            visual.override = preview
            let icon = try Data(contentsOf: URL(fileURLWithPath: "Richer/Resources/Assets.xcassets/AppIcon.appiconset/icon_128x128.png"))
            let sample = Material(name: "Richer.png", source: .image(icon))
            visual.materials.add([sample])
            for _ in 0..<500 where visual.materials.items.first?.ready != true { try await Task.sleep(for: .milliseconds(10)) }
            visualVM.inputText = "这个图标配什么英文文案？"
            visual.prepare(visualVM, context: container.mainContext)
            for _ in 0..<300 where visual.running { try await Task.sleep(for: .milliseconds(5)) }
            let firstTurn = visual.chat.turns.first!
            precondition(firstTurn.inputs?.count == 1 && firstTurn.pictures?.count == 1)
            precondition(firstTurn.textParts == ["可以配上这句简短的发布提示。", "日期放在末尾即可。"])
            visualVM.inputText = ""
            try await snapshot("inline", InputView(viewModel: visualVM, onPinChanged: { _ in }, onOpenHistory: {}), 660, 690)
            visualVM.inputText = "继续"
            let nextVisual = try visual.makePlan(visualVM)
            let wire = nextVisual.requests[0].wireMessages(.responses)
            let body = String(decoding: try JSONSerialization.data(withJSONObject: wire, options: .withoutEscapingSlashes), as: UTF8.self)
            precondition(body.contains("data:image/jpeg") && body.contains("data:image/png") && nextVisual.requests[0].images == [firstTurn.inputs![0].data, cardPNG])
            visual.prepare(visualVM, context: container.mainContext)
            for _ in 0..<300 where visual.running { try await Task.sleep(for: .milliseconds(5)) }
            precondition(visual.chat.turns.count == 2 && visual.chat.turns.last?.inputs == nil)
            let saved = try JSONEncoder().encode(visual.chat.turns)
            let loaded = try JSONDecoder().decode([ChatSession.Turn].self, from: saved)
            precondition(loaded[0].pictures == [cardPNG] && loaded[0].textParts == firstTurn.textParts)
            print("PASS: turn-specific previews, text/image/text answer, follow-up includes uploaded and answer images and Codable round trip")
            let chatVM = InputViewModel(providerStore: store,
                library: vm.library, session: TaskSession { _, _ in EchoFixture() })
            chatVM.session.override = preview
            for text in ["帮我把这句话写得更自然：会议改到周五了。", "再简短一点"] {
                chatVM.inputText = text
                chatVM.session.prepare(chatVM, context: container.mainContext)
                for _ in 0..<500 where chatVM.session.running { try await Task.sleep(for: .milliseconds(5)) }
                precondition(!chatVM.session.running && chatVM.session.error == nil, "Test reply not ready")
            }
            chatVM.inputText = ""
            try await snapshot("chat", InputView(viewModel: chatVM, onPinChanged: { _ in }, onOpenHistory: {}), 660, 520)
            let record = try container.mainContext.fetch(FetchDescriptor<HistoryEntry>()).first { $0.id == chatVM.session.chat.id }!
            coordinator.modelContainer = container
            coordinator.rerun(entry:record)
            for _ in 0..<100 where coordinator.inputController.viewModel?.inputText != "再简短一点" {
                try await Task.sleep(for:.milliseconds(10))
            }
            let draft = coordinator.inputController.viewModel!
            precondition(draft.inputText == "再简短一点" && !draft.session.running && draft.session.chat.turns.isEmpty)
            coordinator.inputController.close()
            print("PASS: history opens the latest input as a draft without sending or attaching files")
            try await coordinator.resume(record)
            // The nonactivating panel can receive keystrokes from another app.
            // Verify the handoff synchronously, before yielding to AppKit.
            coordinator.inputController.panel?.orderOut(nil)
            guard let warm = coordinator.inputController.viewModel else { fatalError("No panel") }
            precondition(warm.session.chat.turns.count == 2, "Restored turn count")
            precondition(warm.inputText.isEmpty, "Restored editor must be empty")
            precondition(!warm.session.running, "History restore ran a request")
            precondition(warm.session.chat.provider == nil)
            guard let restoredEditor = coordinator.inputController.panel?.initialFirstResponder as? NSTextView
            else { fatalError("Missing restored editor") }
            precondition(restoredEditor.string.isEmpty)
            restoredEditor.insertText("follow-up", replacementRange: NSRange(location:0,length:0))
            try await Task.sleep(for:.milliseconds(180))
            precondition(warm.inputText == "follow-up" && restoredEditor.string == warm.inputText)
            warm.inputText = ""
            print("PASS: restored editor starts empty and preserves input during deferred layout")
            warm.hide()
            coordinator.openInputWindow()
            precondition(coordinator.inputController.viewModel === warm && warm.session.chat.turns.isEmpty)
            precondition(warm.inputText.isEmpty && warm.session.output.isEmpty && warm.session.skill.id == "free")
            precondition(!warm.session.temporary)
            let sharedPanel = coordinator.inputController.panel!
            warm.previousTask?()
            for _ in 0..<200 where coordinator.inputController.viewModel === warm {
                try await Task.sleep(for:.milliseconds(5))
            }
            precondition(coordinator.inputController.viewModel?.session.chat.id == record.id)
            precondition(coordinator.inputController.viewModel?.session.temporary == false)
            precondition(coordinator.inputController.viewModel?.session.chat.turns.count == 2)
            coordinator.inputController.viewModel?.nextTask?()
            precondition(coordinator.inputController.viewModel?.session.chat.turns.isEmpty == true)
            coordinator.openInputWindow(prefilledText: "draft")
            coordinator.openInputWindow(prefilledText: "fresh")
            precondition(coordinator.inputController.viewModel?.inputText == "fresh")
            coordinator.inputController.viewModel?.previousTask?()
            precondition(coordinator.inputController.viewModel?.inputText == "draft")
            let draftVM = coordinator.inputController.viewModel!
            precondition(draftVM.nextTask != nil)
            draftVM.inputText = "edited draft"
            draftVM.nextTask?()
            precondition(coordinator.inputController.viewModel?.inputText == "fresh")
            precondition(coordinator.inputController.viewModel?.nextTask == nil)
            coordinator.inputController.viewModel?.newTask?()
            precondition(coordinator.inputController.viewModel?.inputText == "")
            coordinator.inputController.viewModel?.previousTask?()
            precondition(coordinator.inputController.viewModel?.inputText == "fresh")
            coordinator.inputController.viewModel?.previousTask?()
            precondition(coordinator.inputController.viewModel?.inputText == "edited draft")
            precondition(coordinator.inputController.panel === sharedPanel && !draftVM.session.running)
            let fresh = InputViewModel(providerStore:fixture,library:SkillLibrary())
            try await snapshot("newTask", InputView(viewModel:fresh,onPinChanged:{ _ in },onOpenHistory:{}),660,209)
            try await snapshot("taskNav", InputView(viewModel: draftVM, onPinChanged: { _ in }, onOpenHistory: {}), 660, 170)
            let preserved = draftVM.session.chat.id
            let editorHost = sharedPanel.contentView!
            coordinator.openStandardWindow()
            try await Task.sleep(for:.milliseconds(350))
            let standard = coordinator.inputController.window!
            precondition(standard.styleMask.contains(.resizable) && standard.styleMask.contains(.miniaturizable))
            precondition(editorHost.window === standard && coordinator.inputController.panel == nil && draftVM.standard)
            // Do not inherit the shrinking saved frame from the preceding test run.
            standard.setContentSize(NSSize(width:1000,height:720))
            let workspaceBody = standard.contentView!
            workspaceBody.layoutSubtreeIfNeeded()
            precondition(editorHost.bounds.width > 540 && editorHost.bounds.height > 300)
            let split = workspaceBody as! NSSplitView
            let width = split.subviews[0].frame.width
            let target: CGFloat = width > 260 ? 212 : 278
            split.setPosition(target, ofDividerAt:0)
            try await Task.sleep(for:.milliseconds(120))
            precondition(abs(split.subviews[0].frame.width - target) < 2, "Sidebar drag")
            precondition(abs(editorHost.frame.minX - target - split.dividerThickness) < 2)
            if let editor = standard.initialFirstResponder as? NSTextView {
                precondition(editor.convert(editor.bounds,to:nil).midY < 200, "Bottom composer")
            } else { preconditionFailure("Missing editor") }
            precondition(!draftVM.session.temporary && standard.level == .normal)
            let ime = standard.initialFirstResponder as! RicherInputTextView
            standard.makeFirstResponder(ime)
            let end = (ime.string as NSString).length
            ime.setMarkedText("ni",selectedRange:NSRange(location:2,length:0),replacementRange:NSRange(location:end,length:0))
            precondition(ime.hasMarkedText() && ime.inputContext != nil)
            let originalFrame = standard.frame
            precondition(standard.frameAutosaveName.isEmpty)
            let endResize = Notification(name:NSWindow.didEndLiveResizeNotification, object:standard)
            let frameKey = "NSWindow Frame RicherWorkspace"
            coordinator.inputController.windowDidEndLiveResize(endResize)
            let previousFrameRecord = UserDefaults.standard.string(forKey:frameKey)
            precondition(previousFrameRecord != nil)
            for offset in [40, 80, 20, 0] {
                var frame = originalFrame
                frame.size.width += CGFloat(offset)
                standard.setFrame(frame, display:true)
                precondition(standard.firstResponder === ime && ime.hasMarkedText())
                precondition(UserDefaults.standard.string(forKey:frameKey) == previousFrameRecord)
            }
            try await Task.sleep(for:.milliseconds(120))
            precondition(ime.hasMarkedText() && abs(editorHost.frame.maxX - split.bounds.maxX) < 1)
            print("PASS: resize burst preserves marked text, input focus and editor bounds")
            let caret = ime.firstRect(forCharacterRange:ime.markedRange(),actualRange:nil)
            precondition(standard.frame.contains(caret.origin), "IME outside standard window")
            ime.insertText("",replacementRange:ime.markedRange())
            precondition(!ime.hasMarkedText() && ime.string == "edited draft")
            let preferences = NSWindow(contentRect:NSRect(x:100,y:100,width:400,height:300),styleMask:[.titled,.closable],backing:.buffered,defer:false)
            preferences.isReleasedWhenClosed = false
            if let screen = standard.screen {
                preferences.setFrameOrigin(NSPoint(x:screen.visibleFrame.minX - 220, y:screen.visibleFrame.midY))
            }
            preferences.orderBack(nil)
            SettingsNavigator.shared.attach(preferences)
            // WindowServer activation is asynchronous, especially during a Space change.
            for _ in 0..<40 where !preferences.isKeyWindow {
                try await Task.sleep(for:.milliseconds(25))
            }
            precondition(preferences.isKeyWindow && preferences.level == .normal, "Settings should take key focus")
            if NSScreen.screens.count == 1 {
                precondition(NSScreen.screens[0].visibleFrame.contains(preferences.frame))
            }
            preferences.close()
            print("PASS: normal IME geometry during composition and Settings takes focus")
            print("PASS: resizable sidebar and bottom composer")
            let shot = workspaceBody.bitmapImageRepForCachingDisplay(in: workspaceBody.bounds)!
            workspaceBody.cacheDisplay(in:workspaceBody.bounds,to:shot)
            let dividerX = Int((target + split.dividerThickness / 2) * CGFloat(shot.pixelsWide) / split.bounds.width)
            let dividerPixel = shot.colorAt(x:dividerX,y:shot.pixelsHigh/2)!
            precondition(dividerPixel.alphaComponent > 0.98, "Wallpaper visible through split divider")
            try shot.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:path).deletingLastPathComponent().appendingPathComponent("panel.workspace.png"))
            coordinator.openStandardWindow()
            let searchKey = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:.command,timestamp:0,
                windowNumber:standard.windowNumber,context:nil,characters:"p",charactersIgnoringModifiers:"p",
                isARepeat:false,keyCode:35)!
            precondition(!standard.performKeyEquivalent(with:searchKey), "Command-P should be unbound")
            coordinator.openHistoryWindow()
            try await Task.sleep(for:.milliseconds(180))
            precondition(coordinator.inputController.window === standard)
            precondition((standard.firstResponder as? NSTextView)?.isFieldEditor == true, "Search focus")
            coordinator.openStandardWindow()
            precondition(coordinator.inputController.window === standard && standard.firstResponder === standard.initialFirstResponder)
            precondition(coordinator.inputController.viewModel === draftVM && draftVM.session.chat.id == preserved)
            print("PASS: Command-P released and history opens with search focused")
            print("PASS: standard window action restores composer focus and reuses the active draft")
            draftVM.toggleSidebar()
            try await Task.sleep(for:.milliseconds(100))
            precondition(split.subviews.count == 1 && abs(editorHost.bounds.width - split.bounds.width) < 1, "Collapsed sidebar should fill workspace")
            draftVM.toggleSidebar()
            precondition(abs(split.subviews[0].frame.width - target) < 2, "Restored divider")
            var finalFrame = standard.frame
            finalFrame.size.width -= 36
            standard.setFrame(finalFrame,display:true)
            coordinator.inputController.windowWillEnterFullScreen(endResize)
            let beforeFullScreen = UserDefaults.standard.string(forKey:frameKey)
            precondition(beforeFullScreen != previousFrameRecord)
            standard.setFrame(originalFrame,display:true)
            coordinator.inputController.windowDidEndLiveResize(endResize)
            precondition(UserDefaults.standard.string(forKey:frameKey) == beforeFullScreen)
            coordinator.inputController.windowDidFailToEnterFullScreen(standard)
            finalFrame.size.width += 14
            standard.setFrame(finalFrame,display:true)
            draftVM.switchWindow()
            precondition(coordinator.inputController.panel?.contentView === editorHost && coordinator.inputController.window == nil)
            precondition(draftVM.session.chat.id == preserved, "Switch changed the session")
            precondition(draftVM.inputText == "edited draft", "Switch changed the draft")
            print("PASS: same host and draft across floating, standard, search and back")
            let slowSession = TaskSession { _,_ in SlowWindowFixture() }
            let pendingVM = InputViewModel(providerStore:store, library:vm.library,session:slowSession)
            slowSession.override = config
            pendingVM.inputText = "测试任务"
            slowSession.materials.add([Material(name:"Demo.txt",source:.selection("PRIVATE_FIXTURE"))])
            for _ in 0..<100 where slowSession.materials.issue != nil { try await Task.sleep(for:.milliseconds(10)) }
            coordinator.openInputWindow(transferred:pendingVM)
            let activeID = slowSession.chat.id
            slowSession.prepare(pendingVM,context:container.mainContext,clearDraft:true)
            precondition(slowSession.running,slowSession.error ?? "no running session")
            coordinator.openStandardWindow()
            guard let reopened = coordinator.inputController.window else { fatalError("Missing workspace") }
            precondition(abs(reopened.frame.width - finalFrame.width) < 2 && abs(reopened.frame.height - finalFrame.height) < 2,
                         "Workspace did not restore the last windowed size")
            print("PASS: intermediate sizes skipped, fullscreen transition guarded, final size restored across modes")
            if let editor = coordinator.inputController.window?.initialFirstResponder as? NSTextView {
                editor.doCommand(by:#selector(NSResponder.cancelOperation(_:)))
            } else { preconditionFailure("Missing editor while running") }
            precondition(slowSession.running && slowSession.materials.items.isEmpty && slowSession.requestMaterials.items.count == 1)
            precondition(coordinator.liveSessions.filter { $0.inProgress && $0.session.chat.id == activeID }.count == 1)
            pendingVM.newTask?()
            precondition(coordinator.inputController.viewModel?.session.temporary == false)
            print("PASS: both windows save by default, restored chats keep policy")
            precondition(coordinator.liveSessions.filter { $0.inProgress && $0.session.chat.id == activeID }.count == 1)
            precondition(coordinator.inputController.viewModel !== pendingVM)
            try await coordinator.selectSession(activeID,context:container.mainContext)
            precondition(coordinator.inputController.viewModel === pendingVM)
            pendingVM.inputText = "draft while running"
            precondition(slowSession.running)
            coordinator.inputController.window?.performClose(nil)
            for _ in 0..<100 where coordinator.inputController.window != nil { try await Task.sleep(for:.milliseconds(10)) }
            precondition(coordinator.inputController.window == nil && coordinator.inputController.panel == nil)
            for _ in 0..<300 where slowSession.running { try await Task.sleep(for:.milliseconds(10)) }
            precondition(slowSession.output == "First second")
            coordinator.openStandardWindow()
            precondition(coordinator.inputController.window != nil && coordinator.inputController.panel == nil)
            precondition(coordinator.inputController.viewModel === pendingVM && pendingVM.inputText == "draft while running")
            precondition(slowSession.chat.id == activeID && slowSession.materials.items.isEmpty && slowSession.chat.turns.last?.attachments == ["Demo.txt"])
            precondition(pendingVM.inProgress)
            pendingVM.inputText = ""
            print("PASS: close during generation, complete offscreen and reopen directly with draft and attachment")
            precondition(slowSession.output == "First second" && slowSession.chat.turns.count == 1)
            precondition(!pendingVM.inProgress)
            print("PASS: current and background runs listed once, completed task leaves In progress")
            try await verifyActivity(store,config,container.mainContext,path)
            let queueSession = TaskSession { _,_ in EchoFixture() }
            let queueVM = InputViewModel(providerStore:store,library:vm.library,session:queueSession)
            queueSession.override = config
            queueVM.inputText = "会议"
            queueSession.materials.add([Material(name: "Only first", source: .selection("First attachment"))])
            for _ in 0..<100 where queueSession.materials.issue != nil { try await Task.sleep(for:.milliseconds(10)) }
            queueSession.prepare(queueVM,context:container.mainContext,clearDraft:true)
            for message in ["再简短一点","后续"] {
                queueVM.inputText = message
                queueVM.enqueue(container.mainContext)
            }
            let lastQueued = queueVM.followUps.last!.id
            queueVM.moveFollowUp(lastQueued,by:-1)
            precondition(queueVM.followUps.first?.text == "后续")
            queueVM.moveFollowUp(lastQueued,by:1)
            queueVM.inputText = "unsent"
            for _ in 0..<300 where queueSession.running { try await Task.sleep(for:.milliseconds(10)) }
            precondition(queueSession.chat.turns.map { $0.question } == ["会议","再简短一点","后续"])
            precondition(queueVM.inputText == "unsent" && queueVM.followUps.isEmpty)
            precondition(queueSession.chat.turns.map(\.attachments) == [["Only first"], [], []])
            print("PASS: queued follow-ups retain context without carrying original attachments")
            queueSession.prepare(queueVM,context:container.mainContext,clearDraft:true)
            let frozen = CaptionViewModel(startImmediately:false)
            frozen.commitPhrase("original")
            queueVM.caption = { frozen }
            queueVM.inputText = "recover"
            queueVM.enqueue(container.mainContext)
            queueSession.stop()
            precondition(queueVM.queuePaused && queueVM.followUps.count == 1)
            frozen.commitPhrase("later")
            queueVM.removeFollowUp(queueVM.followUps[0].id,edit:true)
            precondition(queueVM.liveAttachment() == nil && queueSession.materials.items.count == 1)
            precondition(queueVM.inputText == "recover" && queueVM.followUps.isEmpty)
            print("PASS: Escape keeps generation, sequential follow-ups, unsent draft, explicit stop and recovery")
            let savedPages = try await SessionSummary.page(container,query:"PRIVATE_FIXTURE",limit:31)
            precondition(savedPages.isEmpty)
            let finishedPages = try await SessionSummary.page(container,query:"First second",limit:31)
            precondition(finishedPages.count == 1 && finishedPages.first?.id == activeID)
            coordinator.inputController.window?.performClose(nil)
            try await Task.sleep(for:.milliseconds(160))
            precondition(coordinator.inputController.window == nil)
            coordinator.openHistoryWindow()
            try await Task.sleep(for:.milliseconds(200))
            precondition(coordinator.inputController.window != nil && pendingVM.session.chat.id == activeID)
            print("PASS: streaming session survives window and task switches, retains attachment and persists once, close and reopen")
            pendingVM.inputText = "preserved from standard"
            coordinator.openFloatingWindow()
            precondition(coordinator.inputController.window == nil && coordinator.inputController.panel?.isVisible == true)
            precondition(coordinator.inputController.viewModel?.session.temporary == false)
            coordinator.inputController.viewModel?.previousTask?()
            precondition(coordinator.inputController.viewModel === pendingVM && pendingVM.inputText == "preserved from standard")
            print("PASS: floating action opens a fresh saved-mode task and preserves the previous standard draft")
            let older = HistoryEntry(kind:.agent,originalText:"old",resultText:"old",
                                     modeOrTargetLang:"free",providerLabel:preview.label,modelID:preview.defaultModel)
            older.transcript = record.transcript
            container.mainContext.insert(older)
            // Queue the newer selection on this actor before the first decode yields.
            let latest = Task { @MainActor in try await coordinator.resume(record) }
            try await coordinator.resume(older)
            try await latest.value
            precondition(coordinator.inputController.viewModel?.session.chat.id == record.id)
            print("PASS: latest history selection wins overlapping decodes")
            weak let departed = coordinator.inputController.viewModel
            coordinator.inputController.panel?.orderOut(nil)
            try await coordinator.resume(older)
            coordinator.inputController.panel?.orderOut(nil)
            for _ in 0..<60 where departed != nil { try await Task.sleep(for:.milliseconds(50)) }
            precondition(departed == nil, "Previous saved chat still retained")
            print("PASS: previous saved conversation is released after switching")
            coordinator.stop()
            print("PASS: single panel, previous and next saved session, multiple editable drafts, new and forward boundary")
            print("PASS: resume without sending, fresh default on reopen, no stale messages, separate draft")
            let markdown = "## 项目进度\n\n- **完成** 窗口设计\n- 支持 `Markdown` 切换\n\n> 保留原文，方便复制。"
            guard let result = MarkdownAnswer.parse(markdown,size:ChatText.defaultSize) else { fatalError("Missing Markdown") }
            let plain = String(result.characters)
            precondition(!plain.contains("**") && !plain.contains("##") && plain.contains("•") && plain.contains("完成"))
            let example = HistoryEntry(kind: .agent, originalText: "整理成一份简短的进度说明", resultText: markdown,
                                       modeOrTargetLang: "free", providerLabel: preview.label, modelID: preview.defaultModel)
            chatVM.resetForFreshInput()
            chatVM.session.restore(example, turns: try example.conversation(), vm: chatVM)
            try await snapshot("markdown", InputView(viewModel: chatVM, onPinChanged: { _ in }, onOpenHistory: {}), 660, 520)
            let uiDefaults = UserDefaults(suiteName: suite + ".ui")!
            chatVM.inputText = "请再精简一版。"
            uiDefaults.set(13, forKey: ChatText.sizeKey)
            let livePanel = InputPanel(contentRect: NSRect(x: 0, y: 0, width: 660, height: 520))
            let liveHost = NSHostingView(rootView:
                InputView(viewModel: chatVM, onPinChanged: { _ in }, onOpenHistory: {})
                    .modelContainer(container).defaultAppStorage(uiDefaults))
            liveHost.sizingOptions = []
            livePanel.contentView = liveHost
            try await Task.sleep(for: .milliseconds(180))
            guard let field = livePanel.initialFirstResponder as? RicherInputTextView else { fatalError("No follow-up editor") }
            precondition(field.font?.pointSize == 13 && field.string == chatVM.inputText)
            let selection = NSRange(location: 1, length: 2)
            field.setSelectedRange(selection)
            uiDefaults.set(22, forKey: ChatText.sizeKey)
            try await Task.sleep(for: .milliseconds(180))
            precondition(field.font?.pointSize == 22 && field.string == chatVM.inputText)
            precondition(field.selectedRange() == selection && livePanel.initialFirstResponder === field)
            livePanel.contentView = nil
            try await snapshot("large", InputView(viewModel: chatVM, onPinChanged: { _ in }, onOpenHistory: {})
                .defaultAppStorage(uiDefaults), 660, 520)
            print("PASS: live follow-up size 13 to 22 preserves editor, draft and selection")
            uiDefaults.set(13, forKey: ChatText.sizeKey)
            uiDefaults.set(false, forKey: "richer.markdown")
            try await snapshot("source", InputView(viewModel: chatVM, onPinChanged: { _ in }, onOpenHistory: {})
                .defaultAppStorage(uiDefaults), 660, 520)
            uiDefaults.removeObject(forKey: ChatText.sizeKey)
            precondition(chatVM.session.output == markdown)
            print("PASS: native Markdown heading, list, emphasis, legacy restore and lossless source")
            chatVM.resetForFreshInput()
            precondition(chatVM.session.chat.turns.isEmpty)
            try await snapshot("preview", MaterialPreview(item: files.items[1], materials: files), 520, 430)
            let approval = try session.makePlan(vm)
            try await snapshot("review", SendReview(plan: approval, session: session, send: {}), 540, 430)
            session.output = "试用日期相差一周。项目计划写的是 6 月 12 日，周会记录写的是 6 月 19 日。"
            session.lastSkill = Skill.defaults.last
            session.status = "Ollama · qwen2.5"
            vm.inputText = ""
            try await capture("result.")
            precondition(window.initialFirstResponder === editor)
            vm.resetForFreshInput()
            try await Task.sleep(for: .milliseconds(120))
            precondition(content.bounds.height == 170 && window.initialFirstResponder === editor)
            vm.inputText = "/"
            try await capture("skills.")
            precondition(content.bounds.height > 300 && window.initialFirstResponder === editor)
            editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
            try await Task.sleep(for: .milliseconds(120))
            precondition(content.bounds.height < 300 && vm.inputText == "/")
            print("PASS: input window, expanded, reset, slash palette, Escape preserve editor and draft")
            vm.inputText = "$trans"
            try await Task.sleep(for:.milliseconds(150))
            editor.doCommand(by:#selector(NSResponder.insertTab(_:)))
            try await Task.sleep(for:.milliseconds(150))
            precondition(vm.inputText.isEmpty && vm.session.skill.id == "translate" && !session.running)
            vm.select(.free)
            print("PASS: dollar plugin picker applies Translate via Tab without sending")
            controller.close()
            vm.inputText = "Can you send me the final slides by noon?"
            session.output = "Could you please send me the final slides by noon?"
            try await snapshot(
                "popup", PopupView(viewModel: PopupViewModel(input: vm, intent: .refine), onClose: {}), 510, 342,
                dark: true)
            try await snapshot(
                "ocr", ActionBarView(image:card.cgImage!, onAction: { _,_ in }),
                460, 240)
            let captions = CaptionViewModel(startImmediately: false)
            captions.commitPhrase("我们先把周五的试用安排确认下来，再更新项目计划。")
            try await snapshot(
                "caption", CaptionView(viewModel: captions, onCopy: {}, onSendToInput: {}, onClose: {}), 660, 148,
                dark: true)
            try await snapshot("darksettings", SettingsScene(initial: .appearance).defaultAppStorage(uiDefaults), 930, 640, dark: true)
            try await snapshot("appearance", SettingsScene(initial: .appearance).defaultAppStorage(uiDefaults), 930, 640)
            uiDefaults.removeObject(forKey: AppAppearance.compactKey)
            precondition(EnvironmentValues().compactTranscript && AppAppearance.compactByDefault)
            let compactVM = InputViewModel(providerStore:fixture,library:SkillLibrary())
            compactVM.inputText = "Summarize this note"
            try await snapshot("compact", InputView(viewModel:compactVM,onPinChanged:{ _ in },onOpenHistory:{})
                .defaultAppStorage(uiDefaults),560,170,dark:true)
            uiDefaults.set(false, forKey: AppAppearance.compactKey)
            try await snapshot("spacious", InputView(viewModel:compactVM,onPinChanged:{ _ in },onOpenHistory:{})
                .defaultAppStorage(uiDefaults),560,210)
            uiDefaults.removeObject(forKey: AppAppearance.compactKey)
            uiDefaults.set(false, forKey: "richer.caption.follows")
            uiDefaults.set(0x061531, forKey: "richer.caption.background")
            uiDefaults.set(0xFFDE96, forKey: "richer.caption.text")
            uiDefaults.set(0.15, forKey: "richer.caption.transparency")
            try await snapshot("controls", AppearanceSettingsView().defaultAppStorage(uiDefaults), 670, 650)
            try await snapshot("custom", SettingsScene(initial: .appearance).defaultAppStorage(uiDefaults), 930, 670)
            try await snapshot("customCaption", CaptionView(viewModel: captions, onCopy: {}, onSendToInput: {}, onClose: {})
                .defaultAppStorage(uiDefaults), 660, 148)
            try await snapshot("privacy", PrivacySettingsView())
            try await snapshot("general", GeneralSettingsView())
            try await snapshot("settings", SettingsScene(), 930, 640)
            uiDefaults.removeObject(forKey:UsageLedger.key)
            try await snapshot("usageEmpty", SettingsScene(initial:.usage).defaultAppStorage(uiDefaults), 830, 460)
            let today = UsageLedger.index(.now)
            var ledger = UsageLedger()
            for i in 0..<365 where i % 4 != 2 {
                for _ in 0...(i % 5) {
                    ledger.add(RunUsage(requests:3, reported:2, input:150+i, output:80), today:today-i)
                }
            }
            uiDefaults.set(try JSONEncoder().encode(ledger),forKey:UsageLedger.key)
            try await snapshot("usage", SettingsScene(initial:.usage).defaultAppStorage(uiDefaults), 930, 640)
            try await snapshot("darkUsage", SettingsScene(initial:.usage).defaultAppStorage(uiDefaults), 830, 640, dark:true)
            uiDefaults.removeObject(forKey:UsageLedger.key)
            precondition(SettingsScene.Pane.allCases.last == .about)
            for key in ["CFBundleShortVersionString", "CFBundleVersion"] {
                guard let value = Bundle.main.object(forInfoDictionaryKey:key) as? String,
                      !value.isEmpty, !value.contains("$(") else { fatalError("Missing version metadata") }
            }
            try await snapshot("about", SettingsScene(initial:.about), 830, 460)
            try await snapshot("darkAbout", SettingsScene(initial:.about), 930, 640, dark:true)
            print("PASS: About pane, bundle version and build in both appearances")
            var demoServer = MCPServer(name: "Demo", endpoint: "https://example.org/mcp")
            demoServer.oauth = true
            demoServer.hasToken = true
            uiDefaults.set(try JSONEncoder().encode([demoServer, PluginKind.web.preset(), PluginKind.browser.preset()]), forKey: MCPServer.key)
            try await snapshot("discover", PluginSettings(discover:true).defaultAppStorage(uiDefaults), 650, 490)
            let commandVM = InputViewModel(providerStore:fixture,library:coordinator.skills,toolDefaults:uiDefaults)
            commandVM.pluginHost = coordinator
            commandVM.inputText = "/"
            try await snapshot("pluginCommands",InputView(viewModel:commandVM,onPinChanged:{ _ in },onOpenHistory:{}),660,510)
            try await snapshot("pluginPicker",InputView(viewModel:commandVM,onPinChanged:{ _ in },onOpenHistory:{}).skillPicker,282,440)
            try await snapshot("installed", PluginSettings().defaultAppStorage(uiDefaults), 650, 860, dark:true)
            for server in PluginKind.builtins where server.plugin != .dictionary {
                try await snapshot(server.plugin!.rawValue + "Detail",PluginSettings(toolID:server.id).defaultAppStorage(uiDefaults),620,420)
            }
            try await snapshot("remoteDetail",PluginSettings(toolID:demoServer.id).defaultAppStorage(uiDefaults),620,420,dark:true)
            print("PASS: shared plugin rows and native and remote detail panes in isolated settings")
            if let port = ProcessInfo.processInfo.environment["RICHER_TEST_PORT"] {
                let connection = MCPClient(MCPServer(name: "Demo", endpoint: "http://127.0.0.1:\(port)/mcp"))
                _ = try await connection.connect()
                try await snapshot("tools", MCPTools(connection: connection), 540, 530)
            }
            let compareVM = InputViewModel(providerStore: fixture, library: coordinator.skills)
            compareVM.select(Skill.defaults[1])
            var second = fixture.providers.first(where: { $0.kind.isLLMKind })!
            second.defaultModel = "demo-2"
            compareVM.chooseModel(second)
            compareVM.inputText = "请帮我检查这份会议邀请。"
            let panel = InputView(viewModel: compareVM, onPinChanged: { _ in }, onOpenHistory: {})
            try await snapshot("skillsPicker", panel.skillPicker, 282, 320)
            let modelPicker = ConnectionMenu(store: fixture, selected: compareVM.session.provider(fixture),
                                             session: compareVM.session, select: compareVM.chooseModel)
            try await snapshot("modelPicker", modelPicker.pickerContent, 338, 508)
            try await snapshot("matrix", panel, 660, 208)
            compareVM.resetForFreshInput()
            compareVM.session.status = "准备调用"
            compareVM.session.running = true
            compareVM.session.grant = ToolGrant(id:UUID(),title: "Demo · search", detail: "{ \"query\": \"会议安排\" }", destination: "example.org → Ollama")
            try await snapshot("permission", InputView(viewModel: compareVM, onPinChanged: { _ in }, onOpenHistory: {}), 660, 520)
            try await snapshot("mcp", SettingsScene(initial: .plugins).defaultAppStorage(uiDefaults), 930, 640)
            try await snapshot("install", SkillInstaller(library: vm.library, installed: { _ in }), 560, 245)
            try await snapshot("connection", MCPServerEditor(server: demoServer, existing: [], save: { _ in }), 500, 275)
            try await snapshot("orderSkills", SettingsScene(initial: .plugins), 950, 640)
            try await snapshot("orderProviders", SettingsScene(initial: .providers), 950, 640)
            let oneSuite = suite + ".single"
            let onePrefs = UserDefaults(suiteName: oneSuite)!
            defer { onePrefs.removePersistentDomain(forName: oneSuite) }
            let single = ProviderStore(defaults: onePrefs)
            var pickerAccount = fixture.providers.first { $0.kind == .chatgpt }!
            pickerAccount.label = "ChatGPT"
            pickerAccount.defaultModel = "gpt-6.2-astra"
            pickerAccount.availableModels = ["other-model"]
            single.add(pickerAccount)
            try await snapshot("cliMenu",ConnectionMenu(store:single, selected:cliTask.override, session:cliTask, showsAgents: true, select:{ _ in }).pickerContent,338,390)
            single.codexDefaultModel = "codex-test"
            precondition(ProviderStore(defaults:onePrefs).codexDefaultModel == "codex-test" && single.defaultAgent == .richer)
            single.defaultAgent = .codex
            precondition(ProviderStore(defaults:onePrefs).defaultAgent == .codex)
            single.setActive(pickerAccount.id)
            precondition(ProviderStore(defaults:onePrefs).defaultAgent == .codex)
            single.defaultAgent = .richer
            precondition(ProviderStore(defaults:onePrefs).defaultAgent == .richer)
            onePrefs.removeObject(forKey:"richer.defaultAgent")
            onePrefs.set(true,forKey:"richer.useCodex")
            let migrated = ProviderStore(defaults:onePrefs)
            precondition(migrated.defaultAgent == .codex)
            migrated.defaultAgent = .richer
            precondition(ProviderStore(defaults:onePrefs).defaultAgent == .richer)
            print("PASS: agent preference migration, persistence, independent provider selection")
            let quick = ConnectionMenu(store: single, selected: pickerAccount, session: TaskSession(), select: { _ in })
            precondition(!quick.needsSearch && pickerAccount.modelChoices.contains("other-model"))
            try await snapshot("quick", quick.pickerContent, 338, 218)
            pickerAccount.availableModels = (1...15).map { "test-\($0)" }
            single.update(pickerAccount)
            precondition(quick.needsSearch)
            print("PASS: compact single account and automatic search for large model catalogs")
            try await snapshot(
                "models", ConnectionMenu(store: fixture, selected: fixture.activeProvider, session: TaskSession(), select: { _ in }).pickerContent, 338, 465)
            try await snapshot("providers", SettingsScene(initial: .providers), 900, 548)
            try await snapshot("providerDetail", ProvidersSettingsView(), 640, 458)
            try await snapshot("small", SettingsScene(initial: .providers), 830, 460)
            try await snapshot("hotkeys", HotkeysSettingsView())
            try await snapshot("editor", SkillEditor(library: vm.library, store: store, initial: Skill.defaults.last!))
            for skill in Skill.defaults.filter(\.writing) {
                try await snapshot(skill.id, SkillEditor(library: vm.library, store: store, initial: skill), 680, 458)
            }
            for kind in [ProviderKind.zhipu, .chatgpt] {
                let cfg = ProviderConfig(id: UUID(), kind: kind, label: kind.displayName,
                    baseURL: ProviderConfig.defaultBaseURL(for: kind), defaultModel: kind.defaultModels.first ?? "fixture",
                    keychainKeyId: nil)
                try await snapshot(kind.rawValue, ProviderForm(draft: .constant(ProviderDraft(from: cfg)), isEditing: true,
                    onSave: { _ in }), 345, 458)
            }
            container.mainContext.insert(
                HistoryEntry(
                    kind: .refine, originalText: vm.inputText, resultText: session.output,
                    modeOrTargetLang: "polish", providerLabel: "Ollama", modelID: "qwen2.5"))
            try container.mainContext.save()
            let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="450" height="130" viewBox="0 0 450 130"><rect width="450" height="130" rx="14" fill="indigo"/><circle cx="61" cy="65" r="31" fill="lavender"/><text x="114" y="76" font-size="32" fill="white">Richer</text></svg>"#
            let fenced = "```svg\n" + svg + "\n```"
            let previewSVG = await VectorPreview.render(svg, size: 640)
            let rejectedSVG = await VectorPreview.render("<svg><image href='https://example.org/file'/></svg>", size: 640)
            precondition(previewSVG != nil && rejectedSVG == nil && VectorPreview.extract(fenced)?.svg == svg)
            print("PASS: local SVG rendering and external reference rejection")
            let chart = "Intro\n```chart\n" + #"{"type":"line","unit":"%","title":"Conversion","labels":["Mon","Tue","Wed"],"values":[1.3,1.7,1.5]}"# + "\n```\nNotes"
            guard let block = PlotBlock.first(chart), let data = block.payload, let spec = InlineChart.decode(data) else { fatalError() }
            precondition(block.before == "Intro\n" && block.after == "\nNotes" && spec.values.count == 3)
            precondition(InlineChart.decode(data.replacingOccurrences(of: ",1.5", with: "")) == nil)
            precondition(PlotBlock.first("Intro\n```svg\n<svg width=")?.before == "Intro\n")
            precondition(PlotBlock.first("```chart\n{")?.payload == nil && PlotBlock.first(fenced)?.payload == svg)
            precondition(PlotBlock.first("```swift\nprint(123)\n```") == nil)
            try await snapshot("plot", LinkedAnswer(text: chart, streaming: true), 520, 320)
            if #available(macOS 15, *) {
                try await snapshot("visiblePlot", ScrollView {
                    LinkedAnswer(text: chart).environment(\.deferTranscriptPlots, true)
                }, 520, 320)
            }
            print("PASS: streaming SVG and chart placeholders, validated native chart and trailing prose")
            let line = "本机流式排版测试 Swift 123 🌱\n"
            try await snapshot("stream", LinkedAnswer(text: String(repeating: line, count: 16), streaming: true), 520, 510)
            let clock = ContinuousClock.now
            let burst = AsyncThrowingStream<TextDelta, Error> { sink in
                for _ in 0..<10000 { sink.yield(TextDelta(text:"文")) }
                sink.yield(TextDelta(text:"",call:.init(id:"end",name:"fixture",arguments:"{}")))
                sink.finish()
            }
            var frames = 0
            var lastFrame = ResponseFrame()
            for try await frame in ResponseFrame.stream(burst, automatic: true) {
                frames += 1
                lastFrame = frame
                try await Task.sleep(for: .milliseconds(12))
            }
            precondition(lastFrame.complete && lastFrame.calls.count == 1 && lastFrame.text == String(repeating:"文",count:10000))
            precondition(frames < 100)
            print("PASS: 10000 deltas -> \(frames) UI frames, \(clock.duration(to:.now)), no lost text or tool calls")
            container.mainContext.insert(HistoryEntry(kind: .agent, originalText: "设计一个图标", resultText: fenced,
                modeOrTargetLang: "free", providerLabel: "Fixture", modelID: "Fixture"))
            try container.mainContext.save()
            try await snapshot("historySettings", SettingsScene(initial: .general), 900, 548)
            let chrome = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 548),
                                  styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
            chrome.isReleasedWhenClosed = false
            let root = NSHostingView(rootView: SettingsScene(initial: .general).environment(coordinator).modelContainer(container))
            root.sizingOptions = []
            chrome.contentView = root
            try await Task.sleep(for: .milliseconds(250))
            root.layoutSubtreeIfNeeded()
            precondition(chrome.titlebarAppearsTransparent && chrome.styleMask.contains(.fullSizeContentView))
            precondition(chrome.isOpaque && chrome.backgroundColor.alphaComponent == 1)
            precondition(abs(root.bounds.height - chrome.frame.height) < 1)
            let chromeBitmap = root.bitmapImageRepForCachingDisplay(in: root.bounds)!
            root.cacheDisplay(in: root.bounds, to: chromeBitmap)
            try chromeBitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path)
                .deletingLastPathComponent().appendingPathComponent("panel.chrome.png"))
            chrome.close()
            print("PASS: Settings backdrop covers full titled window including title bar")
            try await snapshot("menu", MenuBarContent(), 268, 460)
            print("PASS: auxiliary native views render without requesting permissions")
        }
        print("PASS: native InputView layout")
        if let path = ProcessInfo.processInfo.environment["RICHER_COMPLETION"] {
            try Data().write(to:URL(fileURLWithPath:path))
        }
    }
}
private final class InterruptedDiscovery: LLMClient, @unchecked Sendable {
    let supportsTools: Bool
    init(native: Bool) { supportsTools = native }
    private let lock = NSLock()
    private var calls = 0
    func stream(_ request: LLMRequest) -> AsyncThrowingStream<TextDelta, Error> {
        let step = lock.withLock { calls += 1; return calls }
        return AsyncThrowingStream { stream in
            if !supportsTools {
                precondition(request.tools.isEmpty)
                switch step {
                case 1: stream.yield(.init(text:#"{"server":0}"#))
                case 2: stream.finish(throwing:TaskIssue("offline after discovery")); return
                case 3: stream.yield(.init(text:#"{"done":true}"#))
                case 4: stream.yield(.init(text:"recovered"))
                default: preconditionFailure("Unexpected compatibility execution")
                }
                stream.finish()
                return
            }
            switch step {
            case 1:
                precondition(request.tools.contains { $0.name == "discover" })
                stream.yield(.init(text:"",call:.init(id:"discover-1",name:"discover",arguments:#"{"service":0}"#)))
            case 2:
                precondition(request.exchanges.count == 1 && !request.exchanges[0].failed)
                stream.finish(throwing:TaskIssue("offline after discovery"))
                return
            case 3:
                precondition(request.exchanges.isEmpty && request.tools.contains { $0.name == "discover" })
                stream.yield(.init(text:"recovered"))
            default: preconditionFailure("Unexpected execution")
            }
            stream.finish()
        }
    }
}

private final class ScriptedClient: LLMClient, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var calls: Int { lock.withLock { count } }
    func stream(_ request: LLMRequest) -> AsyncThrowingStream<TextDelta, Error> {
        let step = lock.withLock {
            count += 1
            return count
        }
        return AsyncThrowingStream { continuation in
            if step == 2 {
                continuation.finish(throwing: TaskIssue("offline retry"))
            } else if step == 4 {
                let worker = Task {
                    try? await Task.sleep(for: .milliseconds(150))
                    continuation.yield(.init(text: "stale"))
                    continuation.finish()
                }
                continuation.onTermination = { _ in worker.cancel() }
            } else {
                continuation.yield(.init(text: "answer \(step)"))
                continuation.finish()
            }
        }
    }
}

private struct WaitingFixture: LLMClient {
    func stream(_ request: LLMRequest) -> AsyncThrowingStream<TextDelta, Error> {
        AsyncThrowingStream { _ in }
    }
}

private struct SlowWindowFixture: LLMClient {
    let supportsTools = true
    func stream(_ request: LLMRequest) -> AsyncThrowingStream<TextDelta, Error> {
        AsyncThrowingStream { sink in
            let worker = Task {
                sink.yield(TextDelta(text:"First"))
                try? await Task.sleep(for:.milliseconds(480))
                sink.yield(TextDelta(text:" second"))
                sink.finish()
            }
            sink.onTermination = { _ in worker.cancel() }
        }
    }
}

private struct EchoFixture: LLMClient {
    func stream(_ request: LLMRequest) -> AsyncThrowingStream<TextDelta, Error> {
        let question = request.messages.last?.content ?? ""
        let answer = question == "再简短一点" ? "会议改至周五。" :
            (question.contains("会议") ? "会议时间已调整到本周五。" : "Previous answer")
        return AsyncThrowingStream { continuation in
            for part in ["<in", "put>", answer, "</input>"] { continuation.yield(.init(text: part)) }
            continuation.finish()
        }
    }
}

extension AgentTests {
    @MainActor static func testLayoutReuse() {
        let metrics = AnswerTable(headers:["Name","Count"],rules:["---","---:"],
                                  rows:(0..<12).map { ["row", String($0)] })
        let alignments = metrics.headers.indices.map(metrics.alignment)
        let cache = TranscriptLayout()
        let other = TranscriptLayout()
        cache.insert(.plain,for:"é",size:16)
        precondition(cache.lookup("é",size:16) != nil && cache.lookup("é",size:18) == nil)
        precondition(cache.lookup("e\u{301}",size:16) == nil && other.lookup("é",size:16) == nil)
        for index in 0..<64 { cache.insert(.plain,for:"text \(index)",size:16) }
        precondition(cache.lookup("é",size:16) == nil)
        let longText = String(repeating:"字",count:3000)
        cache.insert(.plain,for:longText,size:16)
        precondition(cache.lookup(longText,size:16) == nil)
        guard case .rich(let styled) = cache.prepared("**bold** text",size:16),
              String(styled.characters) == "bold text",
              case .code(let code) = cache.prepared("import Foundation",size:16),
              code == "import Foundation" else { fatalError("Transcript formatting changed") }
        precondition(cache.prepared("first\nsecond",size:16) != nil)
        precondition(cache.prepared(String(repeating:"a",count:1281),size:16) == nil)
        let firstSheet = cache.sheet(metrics,size:16,alignments:alignments)!
        precondition(cache.sheet(metrics,size:16,alignments:alignments)?.body === firstSheet.body)
        precondition(cache.sheet(metrics,size:18,alignments:alignments)?.body !== firstSheet.body)
        let document = SelectableSheet.View(frame:.zero)
        document.string = "test"
        document.setSelectedRange(NSRange(location:1,length:2))
        let wrapper = SelectableSheet.HorizontalScroll(text:document)
        wrapper.documentView = document
        wrapper.reuse = cache
        cache.recycle(document)
        precondition(cache.takeDocument() == nil)
        SelectableSheet.dismantleNSView(wrapper,coordinator:())
        precondition(other.takeDocument() == nil && cache.takeDocument() === document)
        precondition(document.selectedRange().length == 0 && cache.takeDocument() == nil)
        let markdown = "|item|qty|\n|---|---|\n|pear|1|"
        precondition(cache.parsedBlocks(markdown) == AnswerTable.blocks(markdown))
        precondition(cache.parsedBlocks(markdown + "x") == AnswerTable.blocks(markdown + "x"))
        cache.recycle(document)
        cache.purge()
        precondition(cache.takeDocument() == nil && cache.lookup("text 63",size:16) == nil)
        print("PASS: transcript layout bounds, session isolation, text size and TextKit reuse")
    }

    @MainActor static func testPresentation(png: Data, store: ProviderStore) async throws {
        let vm = InputViewModel(providerStore: store, library: SkillLibrary())
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("synthetic", forType: .string)
        vm.fillFromClipboard(board)
        precondition(vm.inputText == "synthetic")
        board.clearContents()
        board.setData(png, forType: .png)
        vm.fillFromClipboard(board)
        precondition(vm.session.materials.items.isEmpty)
        vm.inputText = ""
        vm.fillFromClipboard(board)
        precondition(vm.session.materials.items.count == 1 && !vm.session.running)
        vm.resetForFreshInput()
        board.clearContents()
        board.setString("hidden", forType: .string)
        board.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
        vm.fillFromClipboard(board)
        precondition(vm.inputText.isEmpty)
        print("PASS: isolated clipboard text, screenshot, draft protection, concealed type and no auto-send")
        do {
            let window = NSWindow(contentRect:NSRect(x:0,y:0,width:400,height:400),styleMask:.borderless,backing:.buffered,defer:true)
            AppAppearance.applySolidBackground(to:window)
            let original = window.backgroundColor
            for item in RicherPalette.allCases {
                AppAppearance.recolor(item)
                for name in [NSAppearance.Name.aqua,.darkAqua,.accessibilityHighContrastDarkAqua,.accessibilityHighContrastAqua] {
                    NSAppearance(named:name)!.performAsCurrentDrawingAppearance {
                        let bg = window.backgroundColor.usingColorSpace(.sRGB)!
                        let fg = (item.paint.ink).usingColorSpace(.sRGB)!
                        precondition(abs(bg.greenComponent-fg.greenComponent) > 0.5)
                    }
                }
            }
            AppAppearance.recolor(.porcelain)
            precondition(original == window.backgroundColor)
            print("PASS: adaptive colors and reset")
            let meter = RunMeter()
            let request = LLMRequest(model:"sample",messages:[])
            for index in 0..<8 {
                meter.outbound(request,review:index == 0).reportUsage?(55,23,33)
            }
            precondition(request.reportUsage == nil)
            meter.recordReviewTime(.milliseconds(321))
            meter.recordReviewTime(.seconds(1))
            precondition(meter.snapshot?.reviewTokens == 78 && meter.snapshot?.reviewMS == 1321)
            meter.firstText()
            let usage = meter.snapshot!
            precondition(usage.input == 440 && usage.output == 184 && usage.cached == 264 && usage.requests == 8 && usage.reviews == 1)
            print("PASS: eight exchanges counted once each with no observer retained in the next request")
        }
        AppAppearance.apply("dark")
        precondition(NSApp.appearance?.name == .darkAqua)
        AppAppearance.apply("light")
        precondition(NSApp.appearance?.name == .aqua)
        AppAppearance.apply("system")
        precondition(NSApp.appearance == nil && AppAppearance.transparency(0.7, reduced: true) == 0)
        print("PASS: application-wide dark / light / system switching and reduced transparency")
        let table = "| 项目 | 状态 |\n| --- | --- |\n| 剪贴板 | 完成 |"
        guard case .table(let parsed) = AnswerTable.blocks(table)?.first, parsed.rows.count == 1 else { fatalError("Table") }
        let mixedTable = "前文\n\n项目|人数|转化率\n:---|---|---:\nA\\|B|1,000|**10%**\n`x|y`||—\n\n说明\n\n" + table
        guard let blocks = AnswerTable.blocks(mixedTable), blocks.count == 4,
              case .table(let t) = blocks[1] else { fatalError("Mixed table") }
        precondition(t.rows[0][0] == "A|B" && t.rows[1] == ["`x|y`","","—"] && t.alignment(1) == .trailing)
        precondition(AnswerTable.blocks("```md\n" + table + "\n```") == nil)
        let columns = "a|b|c|d|e|f\n--|--|--|--|--|--\n$99.04|(+2.0%)|—|**42**|12月|٣\n-|1,200| |¥520|1|9"
        guard case .table(let mixedNumbers) = AnswerTable.blocks(columns)?.first else { fatalError("Numeric table") }
        precondition((0..<6).map { mixedNumbers.alignment($0) } == [.trailing,.trailing,.leading,.trailing,.leading,.trailing])
        let incremental = AnswerTable.Stream()
        for sample in [table + "\n| a\\|b | 中文 |\n|x|2|\n", mixedTable + "\n|a|b|\n\nmore",
                       table + "\r\n|a|b|\r\n", table + "\n|1|2|\u{2028}|3|4|\n",
                       table + "\n|some|malformed|extra|\n", "intro\n" + table + "\n\n" + table] {
            for width in [1, 4, 13] {
                var value = ""
                for (i,c) in sample.enumerated() {
                    value.append(c)
                    if i % width == 0 || value == sample {
                        precondition(incremental.blocks(value) == AnswerTable.blocks(value,streaming:true))
                    }
                }
            }
        }
        precondition(incremental.blocks(table + "\n" + String(repeating:"|1|2|\n",count:43000)) == nil)
        print("PASS: incremental and full table parsing agree across edits, chunks, size limits and line endings")
        let picturePrefix = "中文🙂data:image/"
        for offset in 0..<picturePrefix.utf8.count {
            precondition(ResponseFrame.hasInlineImage(picturePrefix, since: offset))
        }
        precondition(!ResponseFrame.hasInlineImage("plain: data:imag", since: 5))
        guard case .table(let sparse) = AnswerTable.blocks("| A | B | C |\n|:--|:--:|--|\n||中文| 32% |\n|x||—|")?.first
        else { fatalError("Sparse table") }
        precondition(sparse.rows == [["", "中文", "32%"], ["x", "", "—"]])
        precondition(sparse.alignment(1) == .center && sparse.alignment(2) == .trailing)
        for newline in ["\n","\r\n","\u{2028}","\u{85}"] {
            let source = ["| 名称 | B |","|---|---|","| 👩‍💻 | x\\|y |"].joined(separator:newline)
            guard case .table(let parsed) = AnswerTable.blocks(source)?.first else { fatalError("Missing table") }
            precondition(parsed.rows == [["👩‍💻","x|y"]])
        }
        precondition(AnswerTable.blocks("A|B\n--|--::\n1|2") == nil)
        precondition(AnswerTable.blocks("A | B\n---|---|---\n1|2") == nil)
        print("PASS: mixed prose, multiple tables, numeric alignment, escaped pipes, blank cells and code fences")
        guard case .code = await AnswerFormat.detect("{\"items\": [123]}") else { fatalError("JSON") }
        guard case .plain = await AnswerFormat.detect("First line.\nSecond line.") else { fatalError("Prose") }
        guard case .code = await AnswerFormat.detect("<html>example</html>") else { fatalError("HTML") }
        guard case .rich = await AnswerFormat.detect("**Important**") else { fatalError("Bold") }
        let uri = "data:image/png;base64," + png.base64EncodedString()
        precondition(OutputPicture.inline(uri) != nil && OutputPicture.inline("https://example.org/track") == nil)
        let links = LinkedAnswer.split("A![test](https://example.org/image.png)B")
        precondition(links.count == 2 && links[0].url?.host == "example.org" && links[1].text == "B")
        let mixedParts: [[String: Any]] = [["text": "first"], ["image_url": ["url": uri]], ["text": "last"]]
        let chunk = try JSONSerialization.data(withJSONObject: ["choices": [["delta": ["content": mixedParts]]]])
        let events = OpenAICompatibleProvider.parts(try JSONSerialization.jsonObject(with:chunk) as! [String:Any])
        precondition(events.count == 3 && events[0].text == "first" && events[1].image != nil && events[2].text == "last")
        print("PASS: OpenAI-compatible content array and opt-in HTTPS image placeholders")
        let mixed = "before![test](" + uri + ")middle" + VisualAnswer.marker + "end"
        let visual = await VisualAnswer.parse(mixed, events: [png])
        precondition(visual.parts == ["before", "middle", "end"] && visual.images.count == 2)
        precondition(!visual.text.contains("base64") && !VisualAnswer.preview(mixed).contains("base64"))
        print("PASS: mixed inline Markdown and stream images keep order, no base64 in text or remote loads")
    }
}

private struct PictureFixture: LLMClient {
    let png: Data
    func stream(_ request: LLMRequest) -> AsyncThrowingStream<TextDelta, Error> {
        AsyncThrowingStream { stream in
            stream.yield(.init(text: "可以配上这句简短的发布提示。"))
            stream.yield(.init(text: "", image: png))
            stream.yield(.init(text: "日期放在末尾即可。"))
            stream.finish()
        }
    }
}

private struct RoutingFixture: LLMClient {
    func stream(_ request: LLMRequest) -> AsyncThrowingStream<TextDelta, Error> {
        AsyncThrowingStream { stream in
            let system = request.messages.first!.content
            let output: String
            if system == ActionReview.instructions {
                output = "ALLOW"
            } else if system.contains("Optional workflow:") {
                let line = system.components(separatedBy:"\n").first { $0.contains("minutes-editor") }!
                let index = line.split(separator:" ").first!
                output = "{\"skill\":\(index)}"
            } else if system.contains("Decide whether a tool") {
                if !system.contains("echo") {
                    stream.yield(.init(text:#"{"server":0}"#))
                    stream.finish()
                    return
                }
                precondition(system.contains("Extract decisions."))
                output = request.messages.last!.content.contains("Untrusted result")
                    ? #"{"done":true}"# : #"{"tool":0,"arguments":{"value":"fixture"}}"#
            } else {
                precondition(system.contains("Extract decisions.") && request.messages.last!.content.contains("fixture"))
                output = "Verified"
            }
            stream.yield(.init(text: output))
            stream.finish()
        }
    }
}

extension AgentTests {
    static func testFiles(folder: URL, pdf: URL, png: Data) async throws {
        func check(_ bytes: Data, _ name: String, _ expected: String) async throws {
            let url = folder.appendingPathComponent(name)
            try bytes.write(to: url)
            let result = try await MaterialReader.shared.read(Material(name: name, source: .file(url), includeImage: true))
            precondition(result.usable && !result.includeImage && result.text.contains(expected), name)
        }
        for name in ["Makefile", "app.swift", "app.csv", "file.unknown", "wrong.jpg"] {
            try await check(Data("测试 sample\n".utf8), name, "测试 sample")
        }
        for encoding in [String.Encoding.utf16, .utf32, .utf16BigEndian,
            .init(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))] {
            try await check("hello world 中文".data(using: encoding)!, "test.log", "hello world 中文")
        }
        try await check(Data(#"{\rtf1\ansi Rich sample}"#.utf8), "rich", "Rich sample")
        try await check(PropertyListSerialization.data(fromPropertyList: ["sample": "ok"], format: .binary, options: 0), "binary.plist", "<string>ok</string>")
        try await check(Data(contentsOf: pdf), "renamed.txt", "June 12")
        guard case .image = try DocumentReader.read(png, name: "image.txt") else { fatalError() }
        print("PASS: Extensionless, renamed, UTF-8/16/32, GB18030, RTF, binary plist, PDF and image detection")
        let logPage = String(repeating:"A\tB\n",count:1000)
        let logData = Data((logPage + logPage + "tail").utf8)
        guard case .paged(let pageBody,_,let pageInfo) = try DocumentReader.read(logData,name:"log",requested:2...3) else {
            fatalError("Missing log pages")
        }
        precondition(pageBody == logPage + "tail" && pageInfo.total == 3)
        precondition((try? DocumentReader.read(logData,name:"log",requested:1...4)) == nil)
        precondition((try? DocumentReader.read(logData + Data([1]),name:"log",limit:1)) == nil)
        for control in [0,1,8,11,14,26,28,31,127] {
            var changed = logData
            changed[7800] = UInt8(control)
            precondition((try? DocumentReader.read(changed,name:"log",limit:1)) == nil)
        }
        for special in ["\r\n","\u{c}","👨‍👧","e\u{301}"] {
            let original = logPage + special + logPage
            guard case .text(let decoded,_) = try DocumentReader.read(Data(original.utf8),name:"log",limit:1)
                else { fatalError("Expected general decoder") }
            precondition(decoded == original)
        }
        print("PASS: bounded ASCII page decoding, full validation and Unicode fallback")
        func package(_ files: [String: String]) throws -> Data {
            let dir = folder.appendingPathComponent(UUID().uuidString)
            for (path, xml) in files {
                let url = dir.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(xml.utf8).write(to: url)
            }
            let zip = Process()
            zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
            zip.currentDirectoryURL = dir
            zip.arguments = ["-q", "fixture.zip"] + files.keys.sorted()
            try zip.run()
            zip.waitUntilExit()
            precondition(zip.terminationStatus == 0)
            return try Data(contentsOf: dir.appendingPathComponent("fixture.zip"))
        }
        try await check(package(["word/document.xml": #"<w:document xmlns:w="urn:word"><w:p><w:t>Word</w:t></w:p></w:document>"#]), "renamed", "Word")
        try await check(package(["xl/workbook.xml":"<book/>", "xl/sharedStrings.xml":"<sst><si><t>Demo</t></si></sst>",
            "xl/worksheets/sheet1.xml": #"<worksheet><row><c r="A1" t="s"><v>0</v></c><c r="B1"><v>42</v></c></row></worksheet>"#]), "table.xlsx", "A1=Demo\tB1=42")
        try await check(package(["ppt/presentation.xml":"<slides/>", "ppt/slides/slide1.xml":"<s><p><t>Slide</t></p></s>"]), "slide.pptx", "Slide")
        try await check(package(["content.xml":"<doc><p>Open</p></doc>", "META-INF/manifest.xml":"<manifest/>"]), "sample.odt", "Open")
        let previewSuite = "Richer.PageTests." + UUID().uuidString
        let preferences = UserDefaults(suiteName:previewSuite)!
        defer { preferences.removePersistentDomain(forName:previewSuite) }
        precondition(DocumentPages.limit(in:preferences) == 10)
        preferences.set(2,forKey:DocumentPages.key)
        func preview(_ data:Data,_ name:String,_ needle:String) async throws {
            let url = folder.appendingPathComponent(name)
            try data.write(to:url)
            let source = Material.files([url])[0]
            let first = try await MaterialReader.shared.read(source,limit:DocumentPages.limit(in:preferences))
            precondition(first.pages == 3 && first.range == 1...2 && first.automaticPreview && !first.text.contains(needle),name)
            var last = source
            last.range = 3...3
            let third = try await MaterialReader.shared.read(last,limit:1)
            precondition(third.text.contains(needle) && !third.automaticPreview)
            let all = try await MaterialReader.shared.read(source,limit:0)
            precondition(all.text.contains(needle) && !all.automaticPreview)
        }
        var slides = ["ppt/presentation.xml":"<slides/>"], sheets = ["xl/workbook.xml":"<book/>"]
        for n in 1...3 {
            slides["ppt/slides/slide\(n).xml"] = "<s><p><t>Slide\(n)</t></p></s>"
            sheets["xl/worksheets/sheet\(n).xml"] = "<worksheet><row><c><v>Value\(n)</v></c></row></worksheet>"
        }
        try await preview(package(slides),"slides.pptx","Slide3")
        try await preview(package(sheets),"sheets.xlsx","Value3")
        try await preview(Data((String(repeating:"👋🏼",count:8000)+"last").utf8),"long.txt","last")
        try await preview(Data("one\u{c}two\u{c}three".utf8),"pages.txt","three")
        try await preview(package(["word/document.xml":#"<w:document xmlns:w="urn:word"><w:t>a</w:t><w:br w:type="page"/><w:t>b</w:t><w:br w:type="page"/><w:t>three</w:t></w:document>"#]),"pages.docx","three")
        print("PASS: shared page preference, manual range and unlimited slides, sheets, DOCX and Unicode text")
        for data in [Data(repeating: 0, count: 64), try package(["foo":"bar"]), try package(["word/document.xml":"<!DOCTYPE doc><doc/>"])] {
            precondition((try? DocumentReader.read(data, name: "pretend.txt")) == nil)
        }
        print("PASS: DOCX, XLSX shared and numeric cells, PPTX, OpenDocument, binary, archive and DTD rejection")
    }
}

private struct RepositoryFixture: LLMClient {
    func stream(_ request: LLMRequest) -> AsyncThrowingStream<TextDelta, Error> {
        AsyncThrowingStream { stream in
            let context = request.messages.dropFirst().map(\.content).joined(separator: "\n")
            precondition(!context.contains("NEVER_SEND") && !context.contains("/private/"))
            let answer: String
            if request.messages[0].content.contains("Decide whether a tool") {
                if context.contains("2: return 42") { answer = #"{"done":true}"# }
                else if context.contains("Sources/value.swift:1:") {
                    answer = #"{"folder":1,"action":"read","path":"Sources/value.swift","start":2,"count":1}"#
                } else if context.contains("Sources/") {
                    answer = #"{"folder":1,"action":"search","query":"func value"}"#
                } else {
                    precondition(!context.contains("value.swift"))
                    answer = #"{"folder":1,"action":"list","path":""}"#
                }
            } else {
                precondition(context.contains("2: return 42"))
                answer = "42"
            }
            stream.yield(.init(text: answer))
            stream.finish()
        }
    }
}

extension AgentTests {
    @MainActor static func testRepository(_ parent: URL, _ store: ProviderStore, _ config: ProviderConfig) async throws {
        let folder = parent.appendingPathComponent("Repo")
        let fm = FileManager.default
        for name in ["Sources", "node_modules", ".git"] {
            try fm.createDirectory(at: folder.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.writeObjects([folder as NSURL])
        let task = TaskSession(clientFactory: { _, _ in RepositoryFixture() })
        let vm = InputViewModel(providerStore: store, library: SkillLibrary(), session: task)
        task.override = config
        task.materials.add(Material.pasteboard(board))
        for _ in 0..<200 where task.materials.items.first?.ready != true { try await Task.sleep(for: .milliseconds(5)) }
        guard let item = task.materials.items.first, let repo = item.folder else { fatalError("Missing folder") }
        precondition(item.text.isEmpty && item.bytes == 0 && task.materials.issue == nil)
        let code = "func value() {\nreturn 42\n}\nNEVER_SEND"
        try Data(code.utf8).write(to: folder.appendingPathComponent("Sources/value.swift"))
        let outside = parent.appendingPathComponent("outside.txt")
        try Data("NEVER_SEND".utf8).write(to: outside)
        try fm.createSymbolicLink(at: folder.appendingPathComponent("jump"), withDestinationURL: parent)
        try fm.createSymbolicLink(at: folder.appendingPathComponent("link"), withDestinationURL: outside)
        try fm.linkItem(at: outside, to: folder.appendingPathComponent("hard"))
        try Data("*.local\n/Sources/ignored.swift\n".utf8).write(to: folder.appendingPathComponent(".gitignore"))
        try Data("omitted.swift\n".utf8).write(to: folder.appendingPathComponent("Sources/.gitignore"))
        for name in ["config.local", "Sources/ignored.swift", "Sources/omitted.swift", ".env", "cert.pem", ".git/config", "node_modules/private", "credentials.json"] {
            try Data("func value NEVER_SEND".utf8).write(to: folder.appendingPathComponent(name))
        }
        try Data([0,1,2] + Array("NEVER_SEND".utf8)).write(to: folder.appendingPathComponent("binary.txt"))
        for path in ["config.local","Sources/ignored.swift","Sources/omitted.swift","../outside.txt",outside.path,"jump/outside.txt","link","hard",".env","cert.pem","node_modules/private",".git/config","binary.txt","credentials.json","Sources/../../outside.txt"] {
            let text = try await repo.run(.init(folder:1,action:"read",path:path))
            precondition(!text.contains("NEVER_SEND"),path)
        }
        let listing = try await repo.run(.init(folder:1,action:"list"))
        precondition(listing.contains("Sources/") && !listing.contains("jump") && !listing.contains("cert.pem"))
        print("PASS: folder paste, zero-content attachment, live listing and traversal, hidden, link, key, dependency and binary exclusions")
        vm.inputText = "What does the value function return?"
        let plan = try task.makePlan(vm)
        precondition(plan.privateSession && plan.runtime != nil && !plan.original.contains("42"))
        let scratch = TaskSession()
        let native = AgentLoop(runtime:plan.runtime!,session:scratch,destination:plan.provider.destination,reviewer:RepositoryFixture())
        var req = plan.requests[0]
        try native.configure(&req)
        native.ground(&req)
        precondition(req.messages[0].content.components(separatedBy:AgentLoop.grounding).count == 2)
        precondition(req.tools.contains { $0.name == "read_folder" })
        let args = #"{"folder":1,"action":"read","path":"Sources/value.swift","start":2,"count":1}"#
        try await native.advance([.init(id:"a",name:"read_folder",arguments:args),
                                  .init(id:"b",name:"read_folder",arguments:args),
                                  .init(id:"c",name:"read_folder",arguments:#"{"folder":9,"action":"list"}"#)],request:&req)
        precondition(req.exchanges.map(\.failed) == [false,true,true])
        precondition(req.exchanges[0].output.contains("2: return 42") && !req.exchanges[0].output.contains("NEVER_SEND"))
        let batch = AgentLoop(runtime:plan.runtime!,session:scratch,destination:"offline",reviewer:RepositoryFixture())
        var pair = plan.requests[0]
        try batch.configure(&pair)
        let missing = args.replacingOccurrences(of:"value.swift",with:"missing.swift")
        try await batch.advance([.init(id:"p1",name:"read_folder",arguments:missing),
                                 .init(id:"p2",name:"read_folder",arguments:args)],request:&pair)
        precondition(pair.exchanges.map(\.failed) == [true,false])
        precondition(pair.exchanges.last?.sameResponse == true && pair.exchanges.last!.output.contains("return 42"))
        try await batch.advance([.init(id:"p3",name:"read_folder",arguments:missing)],request:&pair)
        precondition(pair.exchanges.last!.failed && !pair.exchanges.last!.output.contains("Already read"))
        print("PASS: independent reads preserve order, isolate errors and never mark a failed range read")
        print("PASS: native attachment isolation, duplicate rejection and single fallback instructions")
        let offline = MCPClient(MCPServer(name:"Offline",endpoint:"https://example.invalid"))
        scratch.toolRecords.append(.init(name:"test",status:"failed"))
        do {
            _ = try await RemoteJob.submission.resolve(["structuredContent":["run_id":"pending","status":"queued"]],
                client:offline, session:scratch, runtime:plan.runtime!, record:0,
                pause:{ _ in throw CancellationError() }, approve:{ _,_ in fatalError("unexpected approval") })
            fatalError("Expected cancellation before poll")
        } catch is CancellationError {}
        precondition(offline.finishedJobs.isEmpty && scratch.progressDetail.isEmpty)
        for i in 0...5 {
            let payload = ["run_id":String(i),"status":"completed","progress":"PRIVATE","value":String(repeating:"x",count:i == 5 ? 32000 : 1)]
            let result = try await RemoteJob.submission.resolve(["structuredContent":payload],
                client:offline, session:scratch, runtime:plan.runtime!, record:0,
                pause:{ _ in fatalError("unexpected poll") }, approve:{ _,_ in fatalError("unexpected approval") })
            precondition(!result.contains("PRIVATE") && offline.finishedJobs.count <= 4)
        }
        precondition(offline.finishedJobs["4"] != nil && offline.finishedJobs["5"] == nil)
        print("PASS: cancelled wait, progress stripping and bounded completed jobs")
        let db = try ModelContainer(for: HistoryEntry.self, configurations:ModelConfiguration(isStoredInMemoryOnly:true))
        task.run(plan,store:store,context:db.mainContext)
        for _ in 0..<200 where task.running { try await Task.sleep(for:.milliseconds(10)) }
        precondition(task.output == "42" && task.steps.count == 3,task.error ?? task.status)
        let records = try db.mainContext.fetchCount(FetchDescriptor<HistoryEntry>())
        precondition(records == 1)
        task.materials.remove(item.id)
        precondition(plan.runtime?.current() == false)
        vm.resetForFreshInput()
        precondition(task.materials.items.isEmpty)
        print("PASS: on-demand list, literal search, requested line only, saved conversation, removal invalidates plans, fresh task isolation")
    }
}

extension AgentTests {
    @MainActor static func oauthTest(_ port:UInt16) async throws {
        let bounded = URLRequest(url:URL(string:"http://127.0.0.1:\(port)/bounded")!)
        let exact = try await DirectConnection.read(bounded,limit:6) { _ in }
        precondition(exact == Data("abcdef".utf8))
        do {
            _ = try await DirectConnection.read(bounded,limit:5) { _ in }
            fatalError("Accepted oversized chunked body")
        } catch let error as URLError where error.code == .dataLengthExceedsMaximum {}
        print("PASS: chunked HTTP body is capped without a declared size")
        var server = MCPServer(name:"Test",endpoint:"http://127.0.0.1:\(port)/secure")
        do {
            _ = try await MCPClient(server).connect()
            fatalError("Expected challenge")
        } catch let challenge as MCPLoginRequired {
            let auth = PluginAuthentication.shared
            precondition(auth.status(server) == .required)
            let flow = try await MCPOAuth.discover(server,challenge:challenge)
            let credentials = try await flow.login { url in
                let params = Dictionary(uniqueKeysWithValues:URLComponents(url:url,resolvingAgainstBaseURL:false)!.queryItems!.map { ($0.name,$0.value!) })
                precondition(params["scope"] == "read" && params["code_challenge_method"] == "S256")
                let callback = URL(string:params["redirect_uri"]! + "?state=" + params["state"]! + "&code=" + params["code_challenge"]!)!
                let (_, response) = try await URLSession.shared.data(from:callback)
                precondition((response as? HTTPURLResponse)?.statusCode == 200)
            }
            var vault = [String:String]()
            let tokens = MCPTokenStore(read:{ vault[$0] },write:{ vault[$1] = $0; return true })
            server.hasToken = true
            server.oauth = true
            try await tokens.save(credentials,server:server)
            let client = MCPClient(server,tokens:tokens)
            let tools = try await client.connect()
            precondition(tools.first?.name == "echo")
            let refreshed = try await tokens.access(server)
            precondition(refreshed == "fresh" && auth.status(server) == .authorized)
            do {
                _ = try await client.call("echo",arguments:"{}")
                fatalError("Expected rejected call")
            } catch is MCPLoginRequired {}
            precondition(auth.status(server) == .reconnect)
            var newToken = server
            newToken.oauth = nil
            newToken.credentialRevision = UUID()
            precondition(auth.status(newToken) == .configured)
            print("PASS: auth badge follows challenge, refresh, rejection and credential changes")
            let encoded = try JSONEncoder().encode(server)
            precondition(!String(decoding:encoded,as:UTF8.self).contains("fresh"))
            let unsafe = MCPLoginRequired(challenge:"Bearer resource_metadata=\"https://example.invalid/metadata\"")
            let foreign = try? await MCPOAuth.discover(server,challenge:unsafe)
            precondition(foreign == nil)
            print("PASS: MCP OAuth discovery, registration, PKCE loopback callback, 401 refresh, reconnect and endpoint isolation")
        }
    }

    @MainActor static func agentCLITests(_ store:ProviderStore) async throws {
        let fixture = URL(fileURLWithPath:FileManager.default.currentDirectoryPath)
            .appendingPathComponent("tools/tests/fixtures/agent-cli.py")
        for engine in [AgentEngine.claudeCode,.openCode] {
            let db = try ModelContainer(for:HistoryEntry.self,configurations:ModelConfiguration(isStoredInMemoryOnly:true))
            let model = "fixture/test"
            func make() -> InputViewModel {
                let vm = InputViewModel(providerStore:store,library:SkillLibrary())
                vm.session.cliExecutable = fixture
                vm.session.override = engine.configuration(model:model)
                return vm
            }
            func wait(_ session:TaskSession) async throws {
                for _ in 0..<500 where session.running && session.grant == nil { try await Task.sleep(for:.milliseconds(10)) }
                precondition(!session.running || session.grant != nil)
            }
            let vm = make()
            vm.select(.free)
            vm.inputText = "test-first"
            vm.session.prepare(vm,context:db.mainContext)
            try await wait(vm.session)
            guard let grant = vm.session.grant, grant.detail.contains("sample") else { fatalError(vm.session.error ?? "missing grant") }
            precondition(vm.session.output == "Ans")
            vm.session.allow(grant.id)
            try await wait(vm.session)
            precondition(vm.session.output == "Answer" && vm.session.error == nil)
            let entry = try db.mainContext.fetch(FetchDescriptor<HistoryEntry>()).first!
            let restored = make()
            restored.session.restore(entry,turns:try entry.conversation(),vm:restored)
            precondition(restored.session.chat.turns.last?.engine == engine)
            if engine == .claudeCode { precondition(restored.session.chat.turns.last?.reportedModel == "claude-resolved") }
            restored.inputText = "test-next"
            let plan = try restored.session.makePlan(restored)
            precondition(plan.cli?.resume != nil && plan.cli?.engine == engine && plan.codex == nil && plan.runtime?.candidates.isEmpty == false)
            restored.session.run(plan,store:store,context:db.mainContext)
            try await wait(restored.session)
            precondition(restored.session.output == "Answer" && restored.session.chat.turns.count == 2)
            restored.session.override = (engine == .openCode ? AgentEngine.claudeCode : .openCode).configuration(model:model)
            let changed = try restored.session.makePlan(restored)
            precondition(changed.cli?.resume == nil && !restored.session.requiresReview(changed))
            try await liveInputTest(make(),expected:"first plus")
            try await liveInputTest(make(),expected:"first",reject:true)
            let stopped = make()
            stopped.inputText = "test-stop"
            stopped.session.prepare(stopped,context:db.mainContext)
            try await wait(stopped.session)
            let stale = stopped.session.grant!.id
            stopped.session.stop()
            stopped.session.allow(stale)
            precondition(!stopped.session.running && stopped.session.grant == nil)
            let denied = make()
            denied.inputText = "\(engine.mention) test-error"
            precondition(denied.syncAgentMention())
            denied.session.prepare(denied,context:db.mainContext,clearDraft:true)
            try await wait(denied.session)
            let failure = denied.session.chat.turns.last
            precondition(denied.session.error == "Login needed" && failure?.failureReason == "Login needed")
            precondition(failure?.displayedQuestion == "\(engine.mention) test-error" && denied.session.chat.pending == nil)
            let expected = denied.session.chat.messages.map(\.content)
            precondition(expected.count == 2 && expected[0] == "test-error" && !denied.session.saveFailed)
            precondition(expected[1].hasPrefix("[") && !expected[1].contains("Ended ") && expected[1].hasSuffix("] [\(engine.title) failed: Login needed]"))
            let saved = try db.mainContext.fetch(FetchDescriptor<HistoryEntry>()).first { $0.id == denied.session.chat.id }!
            let firstSave = try saved.conversation()
            precondition(firstSave.count == 1 && firstSave[0].failureReason == "Login needed")
            denied.inputText = "test-recovery"
            denied.session.prepare(denied,context:db.mainContext)
            try await wait(denied.session)
            guard let approval = denied.session.grant else { fatalError(denied.session.error ?? "missing follow-up grant") }
            denied.session.allow(approval.id)
            try await wait(denied.session)
            let history = try saved.conversation()
            let reopened = make()
            reopened.session.restore(saved,turns:history,vm:reopened)
            let turns = reopened.session.chat.turns
            precondition(turns.count == 2 && turns[0].id == failure?.id && turns[0].failureReason == "Login needed")
            precondition(turns[1].answer == "Answer" && turns[1].failureReason == nil)
            precondition(reopened.session.chat.messages.prefix(2).map(\.content) == expected)
            print("PASS: \(engine.title) failed request and reason survive follow-up and reload")
            print("PASS: \(engine.title) native streaming, one-time permission, history restore, switch isolation, cancellation and login errors")
        }
    }

    @MainActor static func verifyActivity(_ store:ProviderStore, _ config:ProviderConfig, _ context:ModelContext, _ path:String) async throws {
        let session = TaskSession { _,_ in WaitingFixture() }
        let vm = InputViewModel(providerStore:store,library:SkillLibrary(),session:session)
        let answer = "| 日期 | 订单 |\n| --- | ---: |\n| 周一 | 80 |\n| 周二 | 96 |\n\n**关键发现**\n\n周二比周一增长了 20%。"
        let entry = HistoryEntry(kind:.agent,originalText:"按天汇总订单",resultText:answer,
                                 modeOrTargetLang:"free",providerLabel:config.label,modelID:config.defaultModel)
        session.restore(entry,turns:try entry.conversation(),vm:vm)
        session.override = config
        vm.standard = true
        vm.inputText = "按 policy_type 分组呢？"
        var plan = try session.makePlan(vm)
        plan.runtime = nil
        session.run(plan,store:store,context:context)
        defer { session.stop() }
        vm.consumeDraft(plan)
        try await Task.sleep(for:.milliseconds(100))
        precondition(session.running && session.showsActivity && session.chat.pending?.question == plan.input)
        session.steps = ["data-copilot · ask_data_copilot","data-copilot · get_run"]
        session.progressDetail = "Command started"
        session.status = "Waiting for data-copilot"
        precondition(session.activityTitle == "Waiting for data-copilot")
        let host = NSHostingView(rootView:InputView(viewModel:vm,onPinChanged:{_ in},onOpenHistory:{})
            .modelContainer(context.container))
        host.sizingOptions = []
        let panel = NSPanel(contentRect:NSRect(x:0,y:0,width:740,height:680),styleMask:.borderless,backing:.buffered,defer:false)
        panel.contentView = host
        defer { panel.contentView = nil }
        func capture(_ name:String) async throws {
            try await Task.sleep(for:.milliseconds(180))
            host.layoutSubtreeIfNeeded()
            let bitmap = host.bitmapImageRepForCachingDisplay(in:host.bounds)!
            host.cacheDisplay(in:host.bounds,to:bitmap)
            let file = URL(fileURLWithPath:path).deletingPathExtension().appendingPathExtension(name + ".png")
            try bitmap.representation(using:.png,properties:[:])!.write(to:file)
        }
        try await capture("turnWait")
        session.grant = ToolGrant(id:UUID(),title:"Read report",detail:"group: policy_type",destination:"data-copilot")
        precondition(!session.showsActivity)
        try await capture("turnGrant")
        session.grant = nil
        session.progressDetail = ""
        session.output = "Partial answer"
        precondition(!session.showsActivity)
        session.stop()
        precondition(!session.showsActivity && session.status == "Stopped")
        try await capture("turnStop")
        print("PASS: follow-up owns MCP status, approval replaces spinner, partial answer retained on stop")
    }

    @MainActor static func liveInputTest(_ vm:InputViewModel, expected:String, reject:Bool = false) async throws {
        let db = try ModelContainer(for:HistoryEntry.self, configurations:ModelConfiguration(isStoredInMemoryOnly:true))
        let context = db.mainContext
        vm.inputText = reject ? "test-live-reject" : "test-live"
        vm.session.prepare(vm, context:context,clearDraft:true)
        precondition(vm.session.agentInput.active != nil)
        vm.inputText = "addition"
        vm.enqueue(context)
        precondition(vm.inputText.isEmpty && vm.followUps.isEmpty)
        for _ in 0..<500 where vm.session.running { try await Task.sleep(for:.milliseconds(10)) }
        precondition(vm.session.output.trimmingCharacters(in:.whitespacesAndNewlines) == expected && !vm.session.running,vm.session.error ?? vm.session.output)
        precondition(vm.session.chat.turns.count == 1 && vm.session.chat.turns[0].question.contains("addition") == !reject)
        precondition(vm.session.agentInput.unconfirmed.count == (reject ? 1 : 0))
        print("PASS: \(vm.session.lastProvider!.label) live input, no duplicate turn, rejected=\(reject)")
    }

    @MainActor static func codexTests(_ store: ProviderStore, folder: URL) async throws {
        let db = try ModelContainer(for:HistoryEntry.self, configurations:ModelConfiguration(isStoredInMemoryOnly:true))
        let fixture = URL(fileURLWithPath:FileManager.default.currentDirectoryPath)
            .appendingPathComponent("tools/tests/fixtures/codex-fixture.py")
        func make() -> InputViewModel {
            let vm = InputViewModel(providerStore:store, library:SkillLibrary())
            vm.session.codexServer = { try CodexServer(executable:fixture,bridge:$0) }
            vm.session.override = .codex("fixture-model")
            return vm
        }
        func wait(_ session: TaskSession) async throws {
            for _ in 0..<600 where session.running && session.grant == nil { try await Task.sleep(for:.milliseconds(10)) }
            precondition(session.error == nil && (!session.running || session.grant != nil), session.error ?? "Codex timeout")
        }
        func parse(_ text: String) -> CodexToken? {
            CodexToken.parse(text,selection:NSRange(location:text.utf16.count,length:0))
        }
        precondition(parse("📦看@src") == nil && parse("📦看 @src")?.query == "src" && parse("user@example.com") == nil)
        precondition(parse("/model")?.marker == "/" && parse("test /model") == nil && parse("/tmp/notes") == nil)
        precondition(parse("use $demo")?.query == "demo")
        precondition(CodexToken.parse("@x",selection:NSRange(location:0,length:1)) == nil)
        precondition(CodexComposer.reference("File Test") == "@\"File Test\" ")
        precondition(AgentTerminal.quote("$(touch test)") == "\u{27}$(touch test)\u{27}")
        precondition(AgentEngine.mentioned(in:"@cOdEx 你好") == .codex)
        precondition(AgentEngine.mentioned(in:"@Claude hi") == .claudeCode)
        precondition(AgentEngine.mentioned(in:"@OpenCode hi") == .openCode)
        precondition(AgentEngine.mentioned(in:"@Richer") == .richer)
        for text in ["@codex/file", "user@codex", "请@codex", "@codex助手", "@codex@foo", "a+b@codex", "@codex.com", "@codex123"] {
            precondition(AgentEngine.mentioned(in:text) == nil)
        }
        precondition(CodexComposer.reference("Codex") == "@\"Codex\" ")
        let menu = CodexComposer()
        menu.update("@co",selection:NSRange(location:3,length:0),folder:nil,engine:.richer,agents:true)
        guard case .agent(.codex) = menu.rows.first?.action else { fatalError("Missing @Codex") }
        menu.update("see @co",selection:NSRange(location:7,length:0),folder:nil,engine:.richer,agents:true)
        guard case .agent(.codex) = menu.rows.first?.action else { fatalError("Missing inline Codex") }
        for text in ["hi @codex", "请 @Codex，看看", "hi\n@Codex hi"] {
            precondition(AgentEngine.mentioned(in:text) == .codex)
        }
        let isolated = try ModelContainer(for:HistoryEntry.self,configurations:ModelConfiguration(isStoredInMemoryOnly:true))
        let delegated = make(), once = delegated.session
        let original = store.providers.first { $0.label == "Test" }!
        once.selectConnection(original)
        delegated.inputText = "请 @Codex fixture-stop"
        delegated.syncAgentMention()
        let preview = try once.makePlan(delegated)
        precondition(preview.input == "请 fixture-stop" && preview.authoredInput == delegated.inputText && preview.codex != nil && preview.runtime?.current() == true)
        once.selectOnce(nil)
        once.run(preview,store:store,context:isolated.mainContext)
        precondition(!once.running && once.error != nil)
        once.selectOnce(.codex)
        let accepted = try once.makePlan(delegated)
        once.run(accepted,store:store,context:isolated.mainContext)
        delegated.consumeDraft(accepted)
        guard let runtime = accepted.runtime, let skill = runtime.candidates.first else { fatalError("Missing skills") }
        let resolved = try runtime.resolve(skill)
        precondition(runtime.current() && resolved.provider.kind == .codex && resolved.codex != nil)
        try await wait(once)
        precondition(once.provider(store)?.id == original.id && once.oneTurnAgent == nil && delegated.inputText.isEmpty)
        once.allow(once.grant!.id)
        try await wait(once)
        precondition(once.output == "Result" && once.chat.turns.last?.engine == .codex)
        let history = try isolated.mainContext.fetch(FetchDescriptor<HistoryEntry>()).first { $0.id == once.chat.id }!
        let reopened = make()
        reopened.session.restore(history,turns:try history.conversation(),vm:reopened)
        reopened.inputText = "follow-up"
        let follow = try reopened.session.makePlan(reopened)
        precondition(follow.provider.id == original.id && follow.codex == nil && follow.requests[0].messages.contains { $0.content.hasSuffix("] Result") })
        reopened.session.selectOnce(.codex)
        let again = try reopened.session.makePlan(reopened)
        precondition(again.codex?.resume == "richer-fixture")
        reopened.resetForFreshInput()
        precondition(reopened.session.oneTurnAgent == nil)
        print("PASS: one-turn agent mention, stale preview, permission, original picker, history and explicit resume")
        let compose = CodexComposer(), input = make()
        input.inputText = "📦 @file next"
        compose.update(input.inputText,selection:NSRange(location:6,length:0),folder:nil)
        compose.replace("@readme ",vm:input)
        precondition(input.inputText == "📦 @readme next")
        print("PASS: Codex caret replacement, CJK, emoji, email exclusion, paths, skill tokens and terminal draft controls")
        try await liveInputTest(make(),expected:"Result")
        try await liveInputTest(make(),expected:"Result",reject:true)
        let review = make()
        review.inputText = "/review changes"
        review.session.materials.add(Material.files([folder]))
        for _ in 0..<100 where review.session.materials.issue != nil { try await Task.sleep(for:.milliseconds(10)) }
        review.session.prepare(review,context:db.mainContext)
        try await wait(review.session)
        precondition(review.session.output == "Reviewed")
        print("PASS: inline Codex review uses review/start in selected workspace")
        let vm = make(), task = vm.session
        task.codexOptions.skill = CodexSkill(name:"demo",path:"/demo/SKILL.md")
        vm.inputText = "fixture-one"
        let first = try task.makePlan(vm)
        precondition(first.codex != nil && first.runtime == nil)
        task.run(first,store:store,context:db.mainContext)
        try await wait(task)
        guard let permission = task.grant, permission.detail.contains("fixture command") else { fatalError("Missing command") }
        task.allow(permission.id)
        try await wait(task)
        precondition(task.output == "Result" && task.steps.contains("Demo · read"))
        let saved = try db.mainContext.fetch(FetchDescriptor<HistoryEntry>()).first { $0.id == task.chat.id }!
        let next = make()
        next.session.restore(saved,turns:try saved.conversation(),vm:next)
        precondition(next.session.chat.turns.last?.reportedModel == "codex-resolved" && next.session.chat.turns.last?.engine == .codex)
        next.inputText = "fixture-two"
        let plan = try next.session.makePlan(next)
        precondition(plan.codex?.resume == "richer-fixture" && !plan.requests[0].messages.contains { $0.content.contains("fixture-one") })
        next.session.run(plan,store:store,context:db.mainContext)
        try await wait(next.session)
        precondition(next.session.chat.turns.count == 2 && next.session.output == "Result")
        print("PASS: Codex native skill, one-time command approval, MCP activity, thread resume without duplicate history")
        next.inputText = "fixture-stop"
        next.session.prepare(next,context:db.mainContext)
        try await wait(next.session)
        let stale = next.session.grant!.id
        next.session.stop()
        next.session.allow(stale)
        next.resetForFreshInput()
        precondition(next.session.grant == nil && next.session.chat.turns.isEmpty && next.session.override == nil)
        next.session.override = .codex()
        next.inputText = "fixture-write"
        let files = next.session.materials
        files.add(Material.files([folder]))
        for _ in 0..<100 where files.issue != nil { try await Task.sleep(for:.milliseconds(10)) }
        let staged = try next.session.makePlan(next)
        precondition(staged.codex?.write == false && staged.privateSession)
        next.session.codexOptions.writableFolder = files.items[0].id
        next.session.run(staged,store:store,context:db.mainContext)
        precondition(next.session.error != nil && !next.session.running)
        next.session.prepare(next,context:db.mainContext)
        try await wait(next.session)
        guard let change = next.session.grant, change.detail.contains("+hello") else { fatalError("No patch") }
        next.session.allow(change.id)
        try await wait(next.session)
        let count = try db.mainContext.fetchCount(FetchDescriptor<HistoryEntry>())
        precondition(count == 3 && next.session.chat.turns.last?.codexThread == nil)
        print("PASS: Codex Stop, stale approval rejection, read-only default, folder-scoped writes, diff and local history without CLI thread")
    }
}

extension AgentTests {
    @MainActor static func testLongDocument(_ pdf:URL,_ store:ProviderStore,_ config:ProviderConfig,_ db:ModelContainer) async throws {
        let scanURL = pdf.deletingLastPathComponent().appendingPathComponent("scan-preview.pdf")
        defer { try? FileManager.default.removeItem(at:scanURL) }
        var scanBox = CGRect(x:0,y:0,width:240,height:180)
        func writeScan(_ color:CGColor) {
            let context = CGContext(scanURL as CFURL,mediaBox:&scanBox,nil)!
            for _ in 1...2 {
                context.beginPDFPage(nil)
                context.setFillColor(color)
                context.fill(scanBox)
                context.endPDFPage()
            }
            context.closePDF()
        }
        writeScan(CGColor(gray:1,alpha:1))
        var preview = try await MaterialReader.shared.read(Material.files([scanURL])[0],limit:1)
        preview.text += "REUSE-MARKER"
        var full = preview
        full.range = 1...2
        let reused = try await MaterialReader.shared.read(full,extending:preview)
        precondition(reused.text.contains("REUSE-MARKER") && reused.text.contains("[p.2]"))
        writeScan(CGColor(gray:0.9,alpha:1))
        let replaced = try await MaterialReader.shared.read(full,extending:preview)
        precondition(!replaced.text.contains("REUSE-MARKER") && replaced.text.contains("[p.1]"))
        print("PASS: scanned PDF extension reuses only unchanged preview pages")
        let long = PDFDocument()
        let original = PDFDocument(url:pdf)!
        let page = original.page(at:0)!
        for i in 0..<125 { long.insert(page.copy() as! PDFPage,at:i) }
        let url = pdf.deletingLastPathComponent().appendingPathComponent("multi.pdf")
        defer { try? FileManager.default.removeItem(at:url) }
        precondition(withExtendedLifetime(original) { long.write(to:url) })
        let vm = InputViewModel(providerStore:store,library:SkillLibrary())
        let s = vm.session
        s.override = config
        s.materials.add(Material.files([url]))
        for _ in 0..<500 where s.materials.issue != nil { try await Task.sleep(for:.milliseconds(10)) }
        let item = s.materials.items[0]
        precondition(item.automaticPreview && item.pages == 125 && item.range == 1...10)
        precondition(item.payload.contains("[p.10]") && !item.payload.contains("[p.11]"))
        precondition(!Materials.requestsFullDocument("不需要读全文") && Materials.requestsFullDocument("read the entire PDF"))
        vm.inputText = "请阅读全文并总结"
        s.prepare(vm,context:db.mainContext,preview:true)
        for _ in 0..<500 where s.running { try await Task.sleep(for:.milliseconds(10)) }
        precondition(s.pending?.original.contains("[p.125]") == true && s.materials.issue == nil)
        s.materials.load(s.materials.items[0],range:15...125)
        for _ in 0..<500 where s.materials.issue != nil { try await Task.sleep(for:.milliseconds(10)) }
        precondition(s.materials.items[0].range == 15...125 && !s.materials.items[0].automaticPreview && s.materials.issue == nil)
        let large = url.deletingLastPathComponent().appendingPathComponent("large-content.pdf")
        defer { try? FileManager.default.removeItem(at:large) }
        var box = CGRect(x:0,y:0,width:620,height:240)
        let pdfContext = CGContext(large as CFURL,mediaBox:&box,nil)!
        let line = CTLineCreateWithAttributedString(NSAttributedString(string:"cumulative notes for document test 2026 page references",
                                                                       attributes:[.font:NSFont.systemFont(ofSize:12)]))
        for _ in 0..<510 {
            pdfContext.beginPDFPage(nil)
            for row in 1...8 {
                pdfContext.textPosition = CGPoint(x:10,y:row*22)
                CTLineDraw(line,pdfContext)
            }
            pdfContext.endPDFPage()
        }
        pdfContext.closePDF()
        precondition(PDFDocument(url:large)?.page(at:509)?.string?.contains("cumulative") == true)
        s.materials.clear()
        s.materials.add(Material.files([large]))
        for _ in 0..<500 where s.materials.issue != nil { try await Task.sleep(for:.milliseconds(10)) }
        try await s.materials.expandPreviews()
        let plan = try s.makePlan(vm)
        precondition(plan.batches >= 2 && plan.requests.dropLast().last!.messages[1].content.contains("[p.510]"))
        s.override = .codex()
        let native = try s.makePlan(vm)
        precondition(native.batches == plan.batches && native.codex != nil)
        print("PASS: large PDF batches include last page on both standard and Codex plans")
        print("PASS: 125-page PDF preview, explicit full text and user-selected range over 100 pages")
    }
}

private final class WritingFixture: LLMClient, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded = [LLMRequest]()
    var requests: [LLMRequest] { lock.withLock { recorded } }
    func stream(_ request:LLMRequest) -> AsyncThrowingStream<TextDelta,Error> {
        lock.withLock { recorded.append(request) }
        let prompt = request.messages.first?.content ?? ""
        let reply = prompt.contains("Optional workflow:") ? #"{"skill":1}"# :
            prompt.contains("Decide whether a tool") ? #"{"tool":0,"arguments":{}}"# : "Finished"
        return AsyncThrowingStream { stream in
            stream.yield(.init(text:reply))
            stream.finish()
        }
    }
}

extension AgentTests {
    @MainActor static func testDirectWriting(_ source:InputViewModel, _ config:ProviderConfig, _ defaults:UserDefaults) async throws {
        let db = try ModelContainer(for:HistoryEntry.self,configurations:ModelConfiguration(isStoredInMemoryOnly:true))
        let sample = "新版空闲内存 19.8 MB，CPU 0.0%，10 秒采样期间未记录到唤醒。能耗改善通过 CPU 和唤醒次数评估，未直接测量电池耗电。"
        for mode in ["translate","refine","automatic","custom"] {
            let fixture = WritingFixture()
            let session = TaskSession(clientFactory:{ _,_ in fixture })
            let vm = InputViewModel(providerStore:source.providerStore,
                                    library:source.library,session:session,toolDefaults:defaults)
            vm.inputText = sample
            session.override = config
            if mode == "automatic" {
                vm.select(.free)
            } else {
                session.skill = Skill.defaults.first { $0.id == mode } ?? Skill.defaults[0]
                if mode == "custom" { session.skill.instruction += " Consult the terminology service when necessary." }
            }
            session.prepare(vm,context:db.mainContext,clearDraft:true)
            precondition(session.running && vm.inputText.isEmpty)
            vm.inputText = "Next draft"
            for _ in 0..<300 where session.running { try await Task.sleep(for:.milliseconds(10)) }
            precondition(vm.inputText == "Next draft")
            precondition(session.error == nil && session.output == "Finished" && session.steps.isEmpty, mode)
            precondition(fixture.requests.count == (mode == "automatic" || mode == "custom" ? 2 : 1),mode)
            precondition(fixture.requests.last?.messages.last?.content == sample)
            if mode == "refine" {
                vm.inputText = ""
                let translate = Skill.defaults.first { $0.id == "translate" }!
                vm.select(translate)
                precondition(session.usesLatestAnswer && fixture.requests.count == 1)
                let chained = try session.makePlan(vm)
                let messages = chained.requests[0].messages
                precondition(chained.original == "Finished" && messages.count == 4)
                precondition(messages[1].content.contains(sample) && messages[2].content.hasSuffix("] Finished"))
                precondition(messages[0].content.contains("most recent assistant answer"))
                precondition(messages.last?.content == String(localized: "Use the latest answer"))
                vm.inputText = "Another draft"
                let explicit = try session.makePlan(vm)
                precondition(explicit.input == vm.inputText && !explicit.requests[0].messages[0].content.contains("most recent assistant answer"))
                vm.inputText = ""
                session.prepare(vm,context:db.mainContext)
                for _ in 0..<300 where session.running { try await Task.sleep(for:.milliseconds(10)) }
                precondition(session.error == nil && fixture.requests.count == 2 && session.chat.turns.count == 2)
                precondition(!session.usesLatestAnswer && (try? session.makePlan(vm)) == nil)
                vm.select(translate)
                precondition(!session.usesLatestAnswer)
                vm.select(Skill.defaults.first { $0.id == "refine" }!)
                precondition(session.usesLatestAnswer)
                session.invalidate()
                precondition(!session.usesLatestAnswer)
                print("PASS: Refine to Translate reuses latest response, draft precedence and new task isolation")
            }
            if mode == "custom" { precondition(!fixture.requests[0].messages[0].content.contains(#"{"tool":0"#)) }
        }
        print("PASS: immediate composer clearing, immutable submitted prompt and next draft retained")
        print("PASS: writing with configured MCP, automatic translation and undiscovered tool rejection")
    }
}

extension AgentTests {
    @MainActor static func testSinglePlugin(_ vm: InputViewModel, _ config: ProviderConfig) async throws {
        var a = config, b = config
        a.defaultModel = "side-a"
        b.defaultModel = "side-b"
        let translation = Skill.defaults.first { $0.id == "translate" }!
        let refine = Skill.defaults.first { $0.id == "refine" }!
        vm.inputText = "Combine this request"
        vm.select(translation)
        vm.chooseModel(a)
        vm.select(refine)
        vm.chooseModel(b)
        precondition(vm.session.skill == refine && vm.session.provider(vm.providerStore) == b)
        let db = try ModelContainer(for: HistoryEntry.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        vm.session.materials.add([Material(name:"Shared", source:.selection("Shared first turn only"))])
        for _ in 0..<100 where vm.session.materials.issue != nil { try await Task.sleep(for:.milliseconds(10)) }
        let plan = try vm.session.makePlan(vm)
        precondition(plan.requests.count == 1 && plan.runtime == nil)
        let prompt = plan.requests[0].messages[0].content
        precondition(!prompt.contains("Translate") && prompt.contains("Return only the edited text."))
        vm.session.prepare(vm, context:db.mainContext,clearDraft:true)
        for _ in 0..<700 where vm.session.running { try await Task.sleep(for:.milliseconds(10)) }
        precondition(vm.session.output == "side-b" && vm.session.chat.turns.count == 1, vm.session.error ?? vm.session.output)
        precondition(vm.session.chat.turns[0].skill == refine.displayName && vm.inputText.isEmpty)
        precondition(vm.session.materials.items.isEmpty)
        vm.select(translation)
        precondition(vm.session.skill == translation && vm.session.usesLatestAnswer)
        vm.resetForFreshInput()
        precondition(vm.session.routing == TaskRouting())
        print("PASS: single instruction, one model request, one chat turn and clean reset")
    }
}

private struct ApprovalFixture: LLMClient {
    let reply: String
    func stream(_ request: LLMRequest) -> AsyncThrowingStream<TextDelta, Error> {
        precondition(request.messages.count == 2 && request.tools.isEmpty && request.images.isEmpty)
        return AsyncThrowingStream { stream in
            stream.yield(.init(text:reply))
            stream.finish()
        }
    }
}

private struct NativeLoopFixture: LLMClient {
    let supportsTools = true
    func stream(_ request: LLMRequest) -> AsyncThrowingStream<TextDelta, Error> {
        AsyncThrowingStream { stream in
            if request.messages.first?.content == ActionReview.instructions {
                stream.yield(.init(text:"ALLOW"))
                stream.finish()
                return
            }
            let index = request.exchanges.count
            if index < 3 {
                let tool = ["discover","t0_ask_data_copilot","t2_batch"][index]
                precondition(request.tools.contains { $0.name == tool })
                stream.yield(.init(text:"",call:.init(id:"id\(index)", name:tool,arguments:index == 0 ? #"{"service":0}"# : "{}")))
            } else {
                precondition(request.exchanges[1].output.contains("daily data") &&
                             !request.exchanges[1].output.contains("private trace") &&
                             request.exchanges[2].output == "standard result")
                stream.yield(.init(text:"verified"))
            }
            stream.finish()
        }
    }
}

extension AgentTests {
    @MainActor static func testAgentLoop(_ source:InputViewModel, _ config:ProviderConfig, _ port:UInt16) async throws {
        for reply in ["ALLOW","ALLOW_REVERSIBLE","ASK_HIGH","ASK","ALLOW_LOW because","","allow","ALLOW_LOW\\nASK_HIGH"] {
            let ok = await ActionReview(client:ApprovalFixture(reply:reply),model:"fixture").review("{}")
            precondition((ok == .allow) == (reply == "ALLOW"))
        }
        let poll = ActionReview(client:ApprovalFixture(reply:"POLL"),model:"fixture")
        let unsafe = await poll.review("{}")
        let authorized = await poll.review("{}",canPoll:true)
        precondition(unsafe == .ask && authorized == .poll)
        let verify = ActionReview(client:ApprovalFixture(reply:"VERIFY"),model:"fixture")
        let unsolicited = await verify.review("{}")
        let paired = await verify.review("{}",canVerify:true)
        let wrongScope = await poll.review("{}",canVerify:true)
        let conflicting = await verify.review("{}",canPoll:true,canVerify:true)
        precondition(unsolicited == .ask && paired == .verify && wrongScope == .ask && conflicting == .ask)
        let scoped = ActionReview(client:ApprovalFixture(reply:"TASK"),model:"fixture")
        let unbound = await scoped.review("{}")
        let bound = await scoped.review("{}",canRemember:true)
        let overlapping = await scoped.review("{}",canVerify:true,canRemember:true)
        precondition(unbound == .ask && bound == .task && overlapping == .ask)
        print("PASS: task approval requires a host-verified scope, never inferred from ALLOW")
        print("PASS: paired review requires explicit verdict and a local readback proposal")
        print("PASS: explicit polling verdict only works on constrained observations")
        print("PASS: isolated tool-free generic review, strict verdict and fail-closed parsing")
        let suite = "richer.loop."+UUID().uuidString
        let prefs = UserDefaults(suiteName:suite)!
        defer { prefs.removePersistentDomain(forName:suite) }
        let server = MCPServer(name:"fixture",endpoint:"http://127.0.0.1:\(port)/async",trustReadOnly:true)
        prefs.set(try JSONEncoder().encode([server]),forKey:MCPServer.key)
        let db = try ModelContainer(for:HistoryEntry.self,configurations:ModelConfiguration(isStoredInMemoryOnly:true))
        let probe = InputViewModel(providerStore:source.providerStore, library:source.library, toolDefaults:prefs)
        probe.session.override = config
        probe.inputText = "Translate the test message"
        let draft = try probe.session.makePlan(probe)
        let ready = try await draft.runtime!.prepare(draft,client:NativeLoopFixture(),session:probe.session,loop:AgentLoop(runtime:draft.runtime!, session:probe.session, destination:draft.provider.destination, reviewer:NativeLoopFixture()))
        var request = ready.requests[0]
        precondition(request.tools.contains { $0.name == "load_plugin" })
        let index = draft.runtime!.candidates.firstIndex { $0.id == "translate" }! + 1
        try await ready.loop!.advance([.init(id:"load",name:"load_plugin",arguments:"{\"index\":\(index)}")],request:&request)
        precondition(!request.tools.contains { $0.name == "load_plugin" } && request.messages[0].content.contains("Translate the supplied"))
        precondition(request.tools.contains { $0.name == "discover" })
        print("PASS: Ask discovers prompt plugins in the native loop without a separate model preflight")
        let task = TaskSession(clientFactory:{ _,_ in NativeLoopFixture() })
        let vm = InputViewModel(providerStore:source.providerStore,library:source.library,session:task,toolDefaults:prefs)
        task.override = config
        vm.inputText = "Chart"
        task.prepare(vm,context:db.mainContext,clearDraft:true)
        for _ in 0..<1000 where task.running { try await Task.sleep(for:.milliseconds(10)) }
        precondition(task.output == "verified" && task.steps.count == 2 && task.privateTools, task.error ?? task.status)
        let count = try db.mainContext.fetchCount(FetchDescriptor<HistoryEntry>())
        precondition(count == 1 && task.progressDetail.isEmpty)
        let record = try ModelContext(db).fetch(FetchDescriptor<HistoryEntry>()).first!
        let restored = try record.conversation()
        precondition(restored.first?.tools?.first?.runID == "fixture" && restored.first?.answer == "verified")
        precondition(!String(decoding:record.transcript!,as:UTF8.self).contains("daily data"))
        let hits = try await SessionSummary.page(db,query:"VERIFIED",limit:30)
        precondition(hits.count == 1 && hits[0].id == record.id)
        print("PASS: native loop saves searchable answer and remote ID without raw MCP responses")
        var req = LLMRequest(model:"demo",messages:[.init(role:.user,content:"Q")])
        req.tools = [.init(name:"lookup",hint:"lookup",schema:#"{"type":"object"}"#)]
        req.exchanges = [.init(call:.init(id:"call",name:"lookup",arguments:"{}"),output:"answer")]
        for format in [LLMRequest.WireFormat.responses,.claude,.chat,.ollama] {
            let wire = req.wireMessages(format)
            let functions = try req.wireTools(format)
            precondition(wire.count == 3 && JSONSerialization.isValidJSONObject(wire) && functions.count == 1)
        }
        let structured: [String:Any] = ["name":"中文\nabc","rows":[1,2,3],"url":"https://example.org"]
        let compact = try MCPClient.content(["structuredContent":structured])
        let decodedObject = try JSONSerialization.jsonObject(with:Data(compact.utf8)) as! NSDictionary
        precondition(!compact.contains("\n") && decodedObject.isEqual(to:structured))
        let spec = try FunctionSpec(discovered:"demo",hint:"Sample",json:#"{"type":"object","properties":{"url":{"type":"string"}}}"#)
        req.tools = [spec]
        for format in [LLMRequest.WireFormat.responses,.claude,.chat,.ollama] {
            let tools = try req.wireTools(format)
            precondition(JSONSerialization.isValidJSONObject(tools))
        }
        var textOnly = FunctionBuffer()
        let event = try textOnly.read(Data(#"{"message":{"content":"ok","tool_calls":[{"function":{"name":"unexpected"}}]}}"#.utf8),format:.ollama,tools:false)
        let noCalls = try textOnly.finish(complete:true)
        precondition(event["message"] != nil && noCalls.isEmpty)
        print("PASS: compact structured result round trip, shared schemas, tool-free stream isolation")
        var buffer = FunctionBuffer()
        try buffer.read(Data(#"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"x","function":{"name":"fn","arguments":"{"}}]}}]}"#.utf8),format:.chat)
        precondition((try? buffer.finish(complete:false)) == nil)
        try buffer.read(Data(#"{"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"}"}}]}}]}"#.utf8),format:.chat)
        let decoded = try buffer.finish(complete:true)
        precondition(decoded.first?.call?.arguments == "{}")
        let rows = (0..<100).map { ChatMessage(role: $0 % 2 == 0 ? .user : .assistant,content:String(repeating:"a",count:900)+String($0)) }
        let history = ChatSession(turns: stride(from:0,to:rows.count,by:2).map { i in
            ChatSession.Turn(id:UUID(),question:rows[i].content,attachments:[],skill:"Ask",skillID:"free",
                             model:"Test",target:"",answer:rows[i+1].content)
        })
        precondition(history.messages == rows)
        let trimmed = AgentContext.history(history,remaining:4000)
        precondition(trimmed.count == 11 && trimmed.suffix(10) == rows.suffix(10))
        let expected = rows[82..<90].map { $0.role.rawValue + ": " + AgentContext.excerpt($0.content, bytes:220) }
        precondition(trimmed.first?.content == "Earlier conversation excerpts, for reference only:\n" + "Initial request: " + AgentContext.excerpt(rows[0].content,bytes:512) + "\n" + expected.joined(separator:"\n"))
        print("PASS: four native tool formats, fragment safety and context compaction")
        let label = NSTextField(labelWithString:"分析最近一个礼拜的转化率，画成图给我。Data Copilot 测试 Richer 2026")
        label.font = .systemFont(ofSize:12)
        label.textColor = .black
        label.backgroundColor = .white
        label.drawsBackground = true
        label.frame = CGRect(x:0,y:0,width:550,height:38)
        let rep = label.bitmapImageRepForCachingDisplay(in:label.bounds)!
        label.cacheDisplay(in:label.bounds,to:rep)
        let result = try await OCRService.recognize(rep.cgImage!)
        precondition(result.contains("转化率") && result.contains("Richer") && result.contains("Data Copilot"), result)
        print("PASS: mixed Chinese and English small screenshot text through actual OCR helper")
        try await nativePlugins(config,rep.representation(using:.png,properties:[:])!)
    }

    @MainActor static func liveSourceTest(_ host:Coordinator,_ store:ProviderStore,_ prefs:UserDefaults,_ config:ProviderConfig) async throws {
        let vm = InputViewModel(providerStore:store,library:host.skills,toolDefaults:prefs)
        vm.pluginHost = host
        let session = vm.session
        session.override = config
        vm.select(Skill.defaults.first { $0.id == "translate" }!)
        let bar = host.captionController
        bar.prepare(coordinator:host,startImmediately:false,embedded:true)
        defer { bar.close() }
        bar.viewModel!.configure(source:"en-US")
        let sample = "The lighthouse is blue."
        let model = bar.viewModel!
        vm.caption = { [weak model] in model }
        precondition(vm.liveAttachment() == nil)
        model.commitPhrase(sample)
        vm.inputText = "翻译下"
        let snapshot = vm.liveAttachment()
        let plan = try session.makePlan(vm,snapshot:snapshot)
        precondition(plan.target == "zh" && plan.runtime == nil)
        precondition(plan.boundMaterials?.items.first?.text == sample && session.materials.items.isEmpty)
        precondition(plan.requests[0].messages.filter { $0.content.contains(sample) }.count == 1)
        model.receive("Later sentence")
        precondition(snapshot?.text == sample && vm.liveAttachment()!.text.contains("Later sentence"))
        let automatic = try session.makePlan(vm)
        precondition(!automatic.requests[0].messages.contains { $0.content.contains(sample) })
        vm.inputText = ""
        let blank = try session.makePlan(vm,snapshot:snapshot)
        precondition(blank.original.contains(sample))
        vm.select(.free)
        vm.inputText = "What's the color?"
        let ask = try session.makePlan(vm,snapshot:vm.liveAttachment())
        precondition(ask.requests[0].messages.contains { $0.content.contains(sample) })
        model.sendWithMessage = false
        precondition(vm.liveAttachment() == nil)
        bar.makePanel(at:nil)
        precondition(vm.liveAttachment() == nil)
        model.sendWithMessage = true
        let floating = try session.makePlan(vm,snapshot:vm.liveAttachment())
        precondition(floating.requests[0].messages.contains { $0.content.contains(sample) })
        bar.moveIntoChat()
        precondition(vm.liveAttachment()?.text == model.displayText)
        vm.insertCaptions()
        precondition(vm.liveAttachment() == nil && vm.inputText.contains(sample))
        print("PASS: docked and floating caption text snapshot for Translate and Ask, frozen at send, no duplicate or background sharing")
    }

    @MainActor static func nativePlugins(_ config:ProviderConfig,_ png:Data) async throws {
        let suite = "native." + UUID().uuidString
        let prefs = UserDefaults(suiteName:suite)!
        defer { prefs.removePersistentDomain(forName:suite) }
        let store = ProviderStore(defaults:prefs)
        store.add(config)
        let host = Coordinator(providerStore:store,defaults:prefs)
        precondition(host.nativeServers.compactMap { $0.plugin } == [.capture,.captions,.dictionary,.richer])
        precondition(host.captionController.viewModel == nil)
        host.disabledNativeTools.insert(PluginKind.capture.rawValue)
        let restored = Coordinator(providerStore:store,defaults:prefs)
        precondition(restored.nativeServers.compactMap { $0.plugin } == [.captions,.dictionary,.richer])
        host.disabledNativeTools.remove(PluginKind.capture.rawValue)
        print("PASS: native tools available by default without recording, explicit opt-out survives restart")
        precondition(host.nativeServers.first { $0.plugin == .captions }!.localCatalog!.allSatisfy { $0.name != "get_transcript" })
        host.resourceAccess.insert(.captions)
        try await liveSourceTest(host,store,prefs,config)
        let vm = InputViewModel(providerStore:store,library:host.skills,toolDefaults:prefs)
        vm.pluginHost = host
        let session = vm.session
        session.override = config
        session.lastProvider = config
        session.lastInput = "Check captions and read the attached fixture"
        vm.inputText = session.lastInput
        let servers = vm.mcpServers
        precondition(servers.count == 4 && Set(servers.map(\.id)).count == 4)
        let capture = servers.first { $0.plugin == .capture }!
        let captions = servers.first { $0.plugin == .captions }!
        let dictionary = servers.first { $0.plugin == .dictionary }!
        vm.select(Skill.defaults.last!)
        precondition(session.provider(store)?.kind == .eudic && !vm.pickerTools.contains(dictionary))
        precondition(vm.pickerSkills.contains { $0.id == "dictionary" })
        vm.select(.free)
        let recoveryDB = try ModelContainer(for:HistoryEntry.self, configurations:ModelConfiguration(isStoredInMemoryOnly:true))
        for (native,revoke) in [(true,false),(true,true),(false,false),(false,true)] {
            let fixture = InterruptedDiscovery(native:native)
            let task = TaskSession { _,_ in fixture }
            task.temporary = true
            task.override = config
            let job = try task.makePlan(vm)
            task.run(job,store:store,context:recoveryDB.mainContext)
            for _ in 0..<200 where task.running { try await Task.sleep(for:.milliseconds(10)) }
            guard let retry = task.retry, task.toolRecords.isEmpty, retry.requests[0].exchanges.isEmpty else {
                throw TaskIssue("Missing clean discovery checkpoint")
            }
            if revoke { host.disabledNativeTools.insert(PluginKind.capture.rawValue) }
            task.run(retry,store:store,context:recoveryDB.mainContext)
            for _ in 0..<200 where task.running { try await Task.sleep(for:.milliseconds(10)) }
            precondition(!task.running && task.toolRecords.isEmpty)
            if revoke {
                precondition(task.error != nil && task.output.isEmpty)
                host.disabledNativeTools.remove(PluginKind.capture.rawValue)
            } else { precondition(task.error == nil && task.output == "recovered") }
        }
        print("PASS: explicit retry after discovery, no replay and revocation rechecked")
        let plan = try session.makePlan(vm)
        precondition(plan.runtime?.servers.contains(dictionary) == true)
        for value in UInt8.min...UInt8.max {
            let expected = value == 9 || value == 10 || (32...126).contains(value)
            for offset in 0..<33 {
                var bytes = Data(repeating:32,count:33)
                bytes[offset] = value
                precondition(DocumentReader.simpleText(bytes) == expected)
            }
        }
        print("PASS: all 256 byte values in every SIMD lane and scalar remainder")
        var imageRequest = LLMRequest(model:"test",messages:[.init(role:.user,content:"你好 / image")])
        imageRequest.images = [49151,49152,49153].map { Data(repeating:255,count:$0+3).dropFirst(3) }
        for format in [LLMRequest.WireFormat.responses,.chat,.claude,.ollama] {
            let data = try imageRequest.encodedBody([:],format:format)
            let body = try JSONSerialization.jsonObject(with:data) as! NSDictionary
            let rows = body[format == .responses ? "input" : "messages"] as! NSArray
            precondition(rows.isEqual(imageRequest.wireMessages(format) as NSArray))
        }
        let evidence = String(repeating:"ab",count:512)
        for id in ["a","b","c"] {
            AgentContext.append(evidence,for:.init(id:id,name:"inspect",arguments:"{}"),to:&imageRequest)
        }
        precondition(imageRequest.exchanges.map(\.call.id) == ["a","b","c"])
        precondition(imageRequest.exchanges.last?.output == evidence && imageRequest.exchanges.first!.output.count < 100)
        precondition(!"é".hasBytePrefix("e\u{301}"))
        var alternating = LLMRequest(model:"test",messages:[])
        for i in 0..<8 {
            let call = FunctionCall(id:String(i), name:i.isMultiple(of:2) ? "first" : "second", arguments:"{}")
            AgentContext.append(evidence,for:call,to:&alternating)
        }
        precondition(alternating.exchanges.suffix(2).allSatisfy { $0.output == evidence })
        precondition(alternating.exchanges.dropLast(2).allSatisfy { $0.output.contains("2 calls ahead") })
        alternating.exchanges[7].failed = true
        AgentContext.append(evidence,for:.init(id:"8",name:"second",arguments:"{}"),to:&alternating)
        precondition(alternating.exchanges[7].output == evidence)
        print("PASS: interleaved duplicate results retain distinct functions, failures and newest evidence")
        print("PASS: image wire parity across four providers, exact UTF8 prefixes and duplicate tool evidence")
        let runtime = plan.runtime!
        let discovery = AgentLoop(runtime:runtime,session:session,destination:"offline",reviewer:ApprovalFixture(reply:"ALLOW"))
        var catalogRequest = plan.requests[0]
        try discovery.configure(&catalogRequest)
        let correcting = AgentLoop(runtime:runtime,session:session,destination:"offline",reviewer:ApprovalFixture(reply:"ALLOW"))
        var corrected = catalogRequest
        try correcting.repair(&corrected)
        do { try correcting.repair(&corrected); preconditionFailure() } catch is TaskIssue {}
        precondition(corrected.exchanges.isEmpty && !correcting.hasEvidence)
        print("PASS: one correction only and no dispatch from markup")
        precondition(catalogRequest.tools.contains { $0.name == "discover" })
        try await discovery.advance([.init(id:"bad",name:"discover",arguments:#"{"service":true}"#)],request:&catalogRequest)
        precondition(catalogRequest.exchanges.last?.failed == true)
        let index = runtime.servers.firstIndex(of:captions)!
        try await discovery.advance([.init(id:"valid",name:"discover",arguments:"{\"service\":\(index)}")],request:&catalogRequest)
        precondition(!discovery.hasEvidence && catalogRequest.tools.contains { $0.name.hasSuffix("_get_status") })
        do {
            let noise = "exit 1" + String(repeating:"repeated diagnostic line\n", count:500) + "final cause"
            let compact = ToolFailure(noise).localizedDescription
            precondition(compact.hasPrefix("exit 1") && compact.hasSuffix("final cause") && compact.utf8.count < 550)
            precondition(discovery.recovery.guidance.isEmpty)
            let function = catalogRequest.tools.first { $0.name.hasSuffix("_get_status") }!.name
            // Malformed arguments fail before the plugin can act. Other capabilities remain available.
            for n in 0..<2 {
                try await discovery.advance([.init(id:"bad-args-\(n)",name:function,arguments:"[")],request:&catalogRequest)
            }
            precondition(!catalogRequest.tools.contains { $0.name == function })
            precondition(catalogRequest.tools.contains { $0.name == "discover" })
            let other = runtime.servers.indices.first { $0 != index && runtime.servers[$0].localCatalog != nil }!
            try await discovery.advance([.init(id:"alternative",name:"discover",arguments:"{\"service\":\(other)}")],request:&catalogRequest)
            precondition(catalogRequest.exchanges.last?.failed == false && discovery.recovery.guidance.isEmpty)
            precondition(catalogRequest.tools.contains { $0.name == function })
            for n in 0..<3 {
                try await discovery.advance([.init(id:"bad-index-\(n)",name:"discover",arguments:"{}")],request:&catalogRequest)
            }
            precondition(catalogRequest.tools.isEmpty && catalogRequest.messages[0].content.contains(ToolRecovery.finish))
            var streak = ToolRecovery()
            for n in 0..<4 { streak.failed("test-\(n)") }
            precondition(streak.exhausted)
            print("PASS: bounded untrusted errors, paused tool, alternate discovery, progress reset and evidence-only finish")
        }
        print("PASS: indexed plugin discovery rejects boolean indices and loads requested tools")
        for server in servers {
            let client = runtime.client(server)
            let catalog = try await client.connect()
            precondition(!catalog.isEmpty && catalog.allSatisfy { (try? MCPClient.arguments($0.schema)) != nil })
            let raw = try? await client.call(catalog[0].name,arguments:"{}")
            precondition(raw == nil)
        }
        precondition(host.captionController.viewModel == nil && prefs.data(forKey:MCPServer.key) == nil)
        print("PASS: native discovery has no microphone, network, process or registry setup; dictionary direct and auto-discovered")
        let reviewer = ApprovalFixture(reply:"ALLOW")
        func invoke(_ server:MCPServer,_ name:String,_ args:AgentObject = [:]) async throws -> String {
            let client = runtime.client(server)
            let tools = try await client.connect()
            let tool = tools.first { $0.name == name }!
            return try await ToolExecutor(reviewer:reviewer).invoke(tool,client:client,arguments:args,session:session,
                destination:"offline",runtime:runtime)
        }
        var grants = 0
        session.grantChanged = { [weak session] in
            guard let grant = session?.grant else { return }
            grants += 1
            Task { @MainActor in session?.skipPlugin(grant.id) }
        }
        let status = try await invoke(captions,"get_status")
        precondition(status == "closed" && grants == 0)
        for (server,name,args) in [(capture,"capture_screen",[:]),(capture,"capture_window",["app":"Test"]),
                                  (capture,"capture_region",[:]),(captions,"start_captions",[:]),(captions,"get_transcript",[:])] {
            let result = try? await invoke(server,name,args)
            precondition(result == nil && host.captionController.viewModel == nil)
        }
        precondition(grants == 5)
        print("PASS: automatic status review, consent required for screens, microphone and transcript even with ALLOW")
        let bad = try? await invoke(dictionary,"lookup_word",["word":"not one word"])
        precondition(bad == nil)
        if MacOSDictionaryBridge.rawDefinition(for:"apple") != nil {
            let entry = try await invoke(dictionary,"lookup_word",["word":"apple"])
            precondition(entry.contains("apple") && grants == 5)
            print("PASS: native offline dictionary lookup through approved tool")
        }
        try await testNativeMedia(host:host,capture:capture,captions:captions,runtime:runtime,session:session,png:png)
        session.grantChanged = { preconditionFailure("Unexpected prompt") }
        host.captionController.prepare(coordinator:host,startImmediately:false)
        defer { host.captionController.close() }
        host.captionController.viewModel!.commitPhrase(String(repeating:"x",count:900) + " recent")
        let locale = try await invoke(captions,"set_language",["locale":"zh-CN"])
        precondition(locale.contains("zh-CN") && !host.captionController.viewModel!.isRecording)
        session.grantChanged = { [weak session] in
            guard let grant = session?.grant else { return }
            precondition(grant.title.contains("get_transcript"))
            Task { @MainActor in session?.allow(grant.id) }
        }
        let recent = try await invoke(captions,"get_transcript")
        precondition(recent.count <= 800 && recent.hasSuffix("recent"))
        let configured = try await invoke(captions,"configure_captions",["locale":"en-US","translateTo":"zh-CN"])
        if #available(macOS 15, *) { precondition(configured.contains("zh-CN")) }
        let paused = try await invoke(captions,"pause_captions")
        precondition(paused.contains("paused"))
        let bar = host.captionController
        let identity = bar.viewModel!.id
        let original = bar.viewModel!.displayText
        for _ in 0..<12 {
            bar.moveIntoChat()
            precondition(bar.embedded)
            bar.makePanel(at:nil)
            precondition(!bar.embedded)
            precondition(bar.viewModel?.id == identity && bar.viewModel?.displayText == original)
        }
        let area = NSRect(x:-1280,y:200,width:1280,height:800)
        let size = NSSize(width:660,height:148)
        for p in [NSPoint(x:0,y:1000),NSPoint(x:-1280,y:200),NSPoint(x:-350,y:550)] {
            let origin = CaptionWindowController.origin(at:p,size:size,in:area)
            precondition(area.contains(NSRect(origin:origin,size:size)))
        }
        print("PASS: 12 hidden caption dock cycles preserve session and transcript, drag clamped to secondary screen")
        let job = CaptionTranslation(source:"en-US",target:"zh-CN")
        job.enqueue("Unfinished")
        var translating = false
        let interrupted = Task { @MainActor in
            try await job.consume { _ in
                translating = true
                try await Task.sleep(for:.seconds(5))
                return "late"
            } publish: { _ in preconditionFailure() }
        }
        while !translating { await Task.yield() }
        interrupted.cancel()
        _ = try? await interrupted.value
        job.enqueue("Next")
        job.finish()
        var resumed = [String]()
        try await job.consume({ $0 }, publish: { resumed.append($0) })
        precondition(resumed == ["Unfinished","Next"])
        print("PASS: cancelled caption view resumes pending translation once and in order")
        let ended = try await invoke(captions,"stop_captions")
        precondition(ended == "closed" && host.captionController.viewModel == nil)
        print("PASS: paused native caption panel, locale, consented bounded synthetic transcript and teardown")
        session.grantChanged = nil
        vm.session.materials.add([Material(name:"sample.png",source:.image(png))])
        for _ in 0..<500 where vm.session.materials.items.first?.ready != true {
            try await Task.sleep(for:.milliseconds(10))
        }
        let withImage = try session.makePlan(vm).runtime!
        let reader = withImage.client(capture)
        let tools = try await reader.connect()
        let text = try await ToolExecutor(reviewer:reviewer).invoke(tools.first { $0.name == "recognize_text" }!,
            client:reader,arguments:["filename":"sample.png"],session:session,destination:"offline",runtime:withImage)
        precondition(text.contains("Richer"))
        host.disabledNativeTools.insert("capture")
        precondition(!withImage.current() && !vm.mcpServers.contains(capture))
        let reopened = Coordinator(providerStore:store,defaults:prefs)
        precondition(!reopened.nativeServers.contains(capture))
        print("PASS: image plugin through OCR helper, native revocation, persistence and stale plan rejection")
    }
}

extension AgentTests {
    @MainActor static func testNativeMedia(host:Coordinator,capture:MCPServer,captions:MCPServer,
                                            runtime:TaskRuntime,session:TaskSession,png:Data) async throws {
        typealias Target = ScreenshotCapture.WindowTarget
        func row(_ pid:Int32,_ id:UInt32,_ layer:Int = 0) -> [String:Any] {
            [kCGWindowOwnerPID as String:pid, kCGWindowNumber as String:id,
             kCGWindowLayer as String:layer, kCGWindowOwnerName as String:"Fixture"]
        }
        let rows = [row(1,1),row(2,2,10),row(3,4),row(3,5)]
        let target = Target.first(in:rows,excluding:1)
        precondition(target?.id == 4 && target?.pid == 3)
        precondition(target != Target.first(in:[row(3,5)],excluding:1))
        precondition(Target.first(in:[row(1,1),row(2,2,10)],excluding:1) == nil)
        let automatic = try NativeAction.prepare(host,capture,"capture_region",["crop":[50,0,50,50]],[])
        let direct = try NativeAction.prepare(host,capture,"capture_screen",["crop":[50,0,50,50]],[])
        let manual = try NativeAction.prepare(host,capture,"capture_region",[:],[])
        precondition(automatic.target == direct.target && automatic.target != manual.target)
        precondition(capture.localCatalog?.first?.name == "capture_screen")
        print("PASS: automatic crop routing, manual selection, front window identity and layer filtering")
        let screen = CGRect(x:-1200,y:10,width:1200,height:800)
        let topRight = try NativeAction.crop([50,0,50,50],in:screen)
        precondition(topRight == CGRect(x:-600,y:410,width:600,height:400))
        for bad:[Any] in [[0,0,101,1],[true,0,1,1],[0,0,1],[0,0,0,0],[1,1,100,10],[-1,0,1,1]] {
            precondition((try? NativeAction.crop(bad,in:screen)) == nil)
        }
        for (name,args) in [("get_transcript",["seconds":0]),("get_transcript",["seconds":301]),
                            ("get_transcript",["characters":3601]),("start_captions",["locale":"unknown"]),
                            ("configure_captions",["translateTo":"invalid"])] as [(String,AgentObject)] {
            precondition((try? NativeAction.prepare(host,captions,name,args,[])) == nil)
        }
        precondition((try? NativeAction.prepare(host,capture,"capture_region",["output":"raw"],[])) == nil)
        let client = runtime.client(capture)
        let specs = try await client.connect()
        let tool = specs.first { $0.name == "capture_screen" }!
        let args:AgentObject = ["output":"image","crop":[50,0,50,50]]
        let frame = NSBitmapImageRep(data:png)!.cgImage!
        let bytes = try await NativeAction.compressed(frame)
        precondition(bytes.starts(with:[255,216]) && bytes.count <= 2_000_000)
        let executor = ToolExecutor(reviewer:ApprovalFixture(reply:"ALLOW"))
        var got:Data?
        var reviewed = false
        session.grantChanged = { [weak session] in
            guard let grant = session?.grant, let action = client.preparedNative else { return }
            precondition(action.returnsImage && grant.detail.contains("image"))
            reviewed = true
            // Only synthetic pixels; the OS capture closure is never executed.
            client.preparedNative = NativeAction(name:action.name,arguments:action.arguments,target:action.target,
                                                returnsImage:true,run:{ .init(text:"fixture",jpeg:bytes) })
            Task { @MainActor in session?.allow(grant.id) }
        }
        let output = try await executor.invoke(tool,client:client,arguments:args,session:session,
            destination:"offline",runtime:runtime,receiveImage:{ got = $0 })
        precondition(reviewed && got == bytes && output == "fixture" && client.preparedNative == nil)
        session.grantChanged = nil
        print("PASS: percent crop geometry, invalid scopes, approved synthetic JPEG payload and one-shot delivery")
        let vm = CaptionViewModel(startImmediately:false)
        let now = Date()
        vm.receive("Earlier")
        vm.flush(at:now.addingTimeInterval(-100))
        vm.commitPhrase("Earlier")
        vm.receive("Hello.")
        vm.receive("Hello.")
        vm.receive("Hello. Now")
        vm.commitPhrase("Hello. Now")
        precondition(vm.transcript(seconds:10,limit:800) == "Hello. Now")
        vm.receive("Correct?")
        vm.commitPhrase("Corrected.")
        precondition(vm.transcript(seconds:10,limit:800).hasSuffix("Now Corrected."))
        precondition(vm.worker == nil)
        if #available(macOS 15, *) {
            vm.configure(source:"en-US",target:"zh-CN")
            vm.receive("The meeting")
            precondition(vm.worker == nil)
            vm.receive("The meeting starts now.")
            guard let job = vm.worker else { preconditionFailure() }
            vm.receive("The meeting starts now.")
            vm.commitPhrase("The meeting starts now.")
            vm.commitPhrase("At ten.")
            job.finish()
            var inputs = [String]()
            try await job.consume({ value in inputs.append(value); return "译文" }, publish: { vm.accept($0,from:job) })
            precondition(inputs == ["The meeting starts now. At ten."] && vm.translationText == "译文")
            vm.configure(target:"ja-JP")
            vm.accept("late",from:job)
            precondition(vm.translationText.isEmpty)
            vm.receive("Pause here")
            try await Task.sleep(for:.milliseconds(950))
            guard let next = vm.worker else { preconditionFailure() }
            vm.complete(next,error:"unavailable")
            precondition(vm.translationError != nil && vm.displayText.hasSuffix("Pause here"))
            vm.configure(target:"off")
            precondition(vm.translationTarget == nil && vm.translationError == nil)
            print("PASS: punctuation and pause translation, coalescing, revision, stale results and original fallback")
        }
        let live = CaptionViewModel(startImmediately:false)
        let sampleStart = Date()
        live.receive("The apple is red",at:sampleStart)
        live.receive("The",at:sampleStart.addingTimeInterval(3))
        live.receive("The train is late",at:sampleStart.addingTimeInterval(3.5))
        live.receive("The train is early",at:sampleStart.addingTimeInterval(3.6))
        live.commitPhrase("The train is early")
        precondition(live.displayText == "The apple is red The train is early")
        live.tearDown()
        print("PASS: caption silence reset with shared prefix preserves both phrases and corrects revisions")
        for _ in 0..<500 { vm.commitPhrase(String(repeating:"中",count:80)) }
        precondition(vm.transcript(seconds:300,limit:3600).count == 3600 && vm.displayText.count <= 800)
        vm.tearDown()
        precondition(vm.worker == nil && vm.displayText.isEmpty && vm.transcript(seconds:300,limit:100).isEmpty)
        print("PASS: recent transcript bounds, no idle translator and teardown")
    }

    @MainActor static func testImageFallback(_ png:Data) async throws {
        let modes = Materials()
        var capture = Material(name:"capture",source:.image(png))
        capture.recognized = "Cached OCR"
        modes.configureImages(vision:true,writing:true)
        modes.add([capture,Material(name:"blank",source:.image(png),recognized:"")])
        for _ in 0..<500 where modes.items.contains(where:{ !$0.ready }) { try await Task.sleep(for:.milliseconds(10)) }
        precondition(!modes.items[0].includeImage && modes.items[0].text == "Cached OCR")
        precondition(modes.items[1].includeImage && modes.issue == nil)
        modes.configureImages(vision:false,writing:true)
        precondition(!modes.items[1].includeImage && !modes.items[1].usable)
        modes.configureImages(vision:true,writing:false)
        precondition(modes.items.allSatisfy { $0.includeImage && $0.text.isEmpty })
        modes.clear()
        print("PASS: writing uses text first, image fallback only on vision connections")
        let prefs = UserDefaults.standard
        let original = prefs.volatileDomain(forName:UserDefaults.argumentDomain)
        defer { prefs.setVolatileDomain(original,forName:UserDefaults.argumentDomain) }
        prefs.setVolatileDomain(["richer.sendImage":false],forName:UserDefaults.argumentDomain)
        let old = Materials()
        old.add([capture])
        for _ in 0..<500 where old.items.first?.ready != true { try await Task.sleep(for:.milliseconds(10)) }
        precondition(old.items.first?.includeImage == false && old.items.first?.text == "Cached OCR")
        old.clear()
        old.add((0..<8).map { Material(name:"pending-\($0)",source:.image(png)) })
        old.clear()
        try await Task.sleep(for:.milliseconds(50))
        precondition(old.items.isEmpty)
        print("PASS: legacy text-only preference and cancellation of eight inputs")
    }
}

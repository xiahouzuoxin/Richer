import AppKit
import Darwin
import QuartzCore
import SwiftData
import SQLite3

private struct StreamFixture: LLMClient {
    func stream(_ request: LLMRequest) -> AsyncThrowingStream<TextDelta, Error> {
        AsyncThrowingStream { continuation in
            let worker = Task {
                for _ in 0..<500 {
                    if Task.isCancelled { break }
                    continuation.yield(.init(text: "测试 Richer "))
                    try? await Task.sleep(for: .milliseconds(2))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in worker.cancel() }
        }
    }
}

@main @MainActor final class NativeBench: NSObject, NSApplicationDelegate {
    static func main() {
        // Record the launch-time mode before clearing it for child processes.
        print("space_efficient",ProcessInfo.processInfo.environment["MallocSpaceEfficient"] == "1")
        unsetenv("MallocSpaceEfficient")
        let app = NSApplication.shared
        let delegate = NativeBench()
        app.setActivationPolicy(CommandLine.arguments.contains("--prepare-only") || CommandLine.arguments.contains("--hidden") ? .prohibited : .accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            do {
                try await run()
                exit(0)
            } catch {
                print("FAIL", error)
                exit(1)
            }
        }
    }
    func now() -> Double { CACurrentMediaTime() * 1000 }
    func footprint() -> Int {
        var info = task_vm_info()
        var size = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / 4)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &size)
            }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint) / 1024 : -1
    }
    func rss() -> Int {
        var info = mach_task_basic_info()
        var size = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / 4)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &size)
            }
        }
        return result == KERN_SUCCESS ? Int(info.resident_size) / 1024 : -1
    }
    func render(_ window: NSWindow) {
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        CATransaction.flush()
    }
    func ready(_ controller: InputWindowController) async throws -> (InputPanel, RicherInputTextView) {
        for _ in 0..<250 {
            if let panel = controller.panel, panel.isVisible,
                let editor = panel.firstResponder as? RicherInputTextView
            {
                render(panel)
                return (panel, editor)
            }
            try await Task.sleep(for: .milliseconds(2))
        }
        print(
            "ready timeout", controller.panel as Any, controller.panel?.isVisible as Any,
            controller.panel?.firstResponder as Any, NSApp.windows.count)
        throw TaskIssue("Panel or editor did not become ready")
    }
    // Use a separate process per run so the peak does not include a prior UI test.
    func workloads() throws {
        let line = Data((String(repeating:"column\t",count:9) + "\n").utf8)
        var data = Data(capacity:16*1024*1024)
        for _ in 0..<262144 { data.append(line) }
        var usage = rusage()
        func peak() -> Int {
            getrusage(RUSAGE_SELF, &usage)
            return Int(usage.ru_maxrss / 1024)
        }
        let batch = CommandLine.arguments.contains("--energy")
        func energy() -> UInt64? {
            var info = rusage_info_v6()
            let result = withUnsafeMutablePointer(to:&info) {
                $0.withMemoryRebound(to:rusage_info_t?.self,capacity:1) {
                    proc_pid_rusage(getpid(),RUSAGE_INFO_V6,$0)
                }
            }
            return result == 0 ? info.ri_energy_nj : nil
        }
        func measure(_ label: String, repeats: Int, operation: () throws -> Void) rethrows {
            let before = peak()
            let initial = energy()
            let start = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
            for _ in 0..<repeats { try operation() }
            let elapsed = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - start
            let final = energy()
            print(label, "runs", repeats, "CPU ms", Double(elapsed)/1e6, "incremental peak KiB", peak()-before)
            if batch, let initial, let final, final > initial {
                print(label, "process mJ", Double(final-initial)/1e6)
            }
        }
        try measure("document", repeats:batch ? 5 : 1) {
            let result = try DocumentReader.read(data, name: "log.txt", limit: 10)
            let excerpt: String
            switch result {
            case .text(let text,_): excerpt = try DocumentPages.excerpt(text, requested:nil, limit:10).0
            case .paged(let text,_,_): excerpt = text
            default: fatalError("Unexpected document format")
            }
            precondition(excerpt.utf8.count == 40000)
            withExtendedLifetime(result) {}
        }
        measure("streamed table", repeats:batch ? 20 : 1) {
            let stream = AnswerTable.Stream()
            var text = "|Date|Region|Value|\n|---|---|---:|\n"
            var count = 0
            for row in 1...400 {
                for chunk in ["|2026-01-", "\(row)|", "华东地区|", "123.45|\n"] {
                    text += chunk
                    guard case .table(let table) = stream.blocks(text)?.last else { fatalError("Missing table") }
                    count += table.rows.count
                }
            }
            precondition(count == 319600)
        }
    }

    func pipeline() async throws {
        let reference = CommandLine.arguments.contains("--reference")
        func cpu() -> UInt64 { clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) }
        var usage = rusage()
        func peak() -> Int {
            getrusage(RUSAGE_SELF, &usage)
            return Int(usage.ru_maxrss / 1024)
        }
        var req = LLMRequest(model:"fixture",messages:[.init(role:.user,content:"image")])
        req.images = (0..<4).map { Data(repeating:UInt8($0),count:2*1024*1024) }
        let initial = peak(), start = cpu()
        let bytes = try autoreleasepool {
            if reference {
                return try JSONSerialization.data(withJSONObject:["input":req.wireMessages(.responses)],options:.withoutEscapingSlashes).count
            }
            return try req.encodedBody([:],format:.responses).count
        }
        print("images bytes",bytes,"CPU ms",Double(cpu()-start)/1e6,"additional peak KiB",peak()-initial)
        req.images = []
        let servers = [PluginKind.web,.browser,.shell,.cua,.capture,.captions].map { $0.preset() }
        req.tools = reference ? servers.indices.map { i in
            FunctionSpec(name:"inspect_service_\(i)",hint:"List tools: \(servers[i].capability.prefix(128))",
                         schema:#"{"type":"object","properties":{},"additionalProperties":false}"#)
        } : AgentLoop.discoverySpecs(servers,remaining:Array(servers.indices))
        print("catalog bytes",try JSONSerialization.data(withJSONObject:req.wireTools(.responses),options:.withoutEscapingSlashes).count)
        let result = String(repeating:"row ",count:2048)
        for id in 0..<8 {
            let call = FunctionCall(id:String(id),name:"inspect",arguments:"{}")
            if reference { req.exchanges.append(.init(call:call,output:result)) }
            else { AgentContext.append(result,for:call,to:&req) }
        }
        print("8 identical results bytes",try JSONSerialization.data(withJSONObject:req.wireMessages(.responses),options:.withoutEscapingSlashes).count)
        let db = try ModelContainer(for:HistoryEntry.self,configurations:ModelConfiguration(isStoredInMemoryOnly:true))
        let context = ModelContext(db)
        context.autosaveEnabled = false
        for i in 1...10000 {
            let entry = HistoryEntry(timestamp:Date(timeIntervalSince1970:Double(i)),kind:.agent,originalText:"test \(i)",
                                     resultText:"body",modeOrTargetLang:"free",providerLabel:"test",modelID:"test")
            entry.updateSummary([])
            context.insert(entry)
            if i % 1000 == 0 { try context.save() }
            guard i == 1000 || i == 10000 else { continue }
            let begin = cpu()
            var ids = [UUID]()
            for page in 0..<10 {
                let offset = reference ? 0 : max(0,page*30-1)
                let rows = try await SessionSummary.page(db,query:"",limit:(page+1)*30-offset,offset:offset)
                if offset == 0 { ids = rows.map(\.id) }
                else {
                    precondition(rows.first?.id == ids.last)
                    ids += rows.dropFirst().map(\.id)
                }
            }
            let ms = Double(cpu()-begin)/1e6
            let expected = try await SessionSummary.page(db,query:"",limit:300)
            precondition(ids.count == 300 && ids == expected.map(\.id))
            print("history",i,"10 pages CPU ms",ms)
        }
    }

    // Measure app work through editor readiness without ordering any window.
    // The visible benchmark separately measures WindowServer and key handoff.
    func prepareOnly(_ store:ProviderStore, _ preferences:UserDefaults, _ db:ModelContainer) async throws {
        let controller = InputWindowController()
        let library = SkillLibrary(defaults:preferences)
        let args = CommandLine.arguments
        let id = args.firstIndex(of:"--plugin").flatMap { args.dropFirst($0+1).first } ?? "free"
        guard let skill = ([Skill.free] + library.list).first(where:{ $0.id == id }) else {
            throw TaskIssue("Unknown plugin")
        }
        let start = now()
        let vm = InputViewModel(providerStore:store,library:library)
        // Optional visible run with no OCR, model, clipboard, or global key injection.
        let present = args.contains("--visible-wake") && !args.contains("--hidden")
        let sample = present ? "中" : "x"
        var warm = [Double](), retired = [Double](), typing = [Double]()
        for i in 0...(present ? 1 : 110) {
            let visible = present && i == 1
            let recycle = i > 0 && i % 11 == 0
            if recycle { controller.retireIfHidden() }
            let begin = now()
            if i > 0 { vm.resetForFreshInput() }
            if id != "free" { vm.select(skill) }
            guard vm.session.skill.id == id else { throw TaskIssue("Unexpected plugin") }
            controller.prepare(viewModel:vm,modelContainer:db,onOpenHistory:{})
            guard let panel = controller.panel, !panel.isVisible else { throw TaskIssue("Unexpected presentation") }
            panel.contentView?.layoutSubtreeIfNeeded()
            guard let editor = panel.initialFirstResponder as? RicherInputTextView,
                  panel.makeFirstResponder(editor), panel.firstResponder === editor,
                  editor.string.isEmpty else { throw TaskIssue("Editor not ready") }
            if visible {
                panel.orderFrontRegardless()
                render(panel)
                guard panel.isVisible, panel.firstResponder === editor else { throw TaskIssue("Missing editor") }
            }
            if i == 0 { print("initial_ms",now()-start,"footprint_KiB",footprint()) }
            else if recycle { retired.append(now()-begin) }
            else { warm.append(now()-begin) }
            let input = now()
            editor.insertText(sample,replacementRange:NSRange(location:0,length:0))
            panel.contentView?.layoutSubtreeIfNeeded()
            if visible { render(panel) }
            guard vm.inputText == sample else { throw TaskIssue("Lost first input") }
            typing.append(now()-input)
            if visible {
                print("warm_display_submit_ms",warm[0],"chinese_insert_submit_ms",typing.last!)
                try await Task.sleep(for:.milliseconds(220))
                panel.orderOut(nil)
            }
            editor.string = ""
            vm.inputText = ""
            panel.makeFirstResponder(nil)
            try await Task.sleep(for:.milliseconds(12))
        }
        for (name,values) in [("warm",warm),("rebuilt",retired),("first_char",typing)] {
            guard !present else { break }
            let v = values.sorted()
            print(name,v.count,"p50_ms",v[v.count/2],"p95_ms",v[(v.count*95+99)/100-1])
        }
        controller.retireIfHidden()
        try await Task.sleep(for:.milliseconds(800))
        print("released_KiB",footprint())
    }

    // Keep the fixture bounded. Repeatedly creating fresh SwiftData rows here
    // would measure retained test records instead of the cost of switching.
    func switchHistory(_ store:ProviderStore, _ prefs:UserDefaults, _ db:ModelContainer) async throws {
        let owner = Coordinator(providerStore:store,defaults:prefs)
        owner.modelContainer = db
        let controller = owner.inputController
        let vm = InputViewModel(providerStore:store,library:owner.skills)
        let prose = String(repeating:"A short **example** with a few details. ",count:26)
        let counts = [1,10,100,1000]
        var rows = [HistoryEntry]()
        for n in counts {
            let turns = (0..<n).map { i in
                ChatSession.Turn(id:UUID(),question:"Question \(i)",attachments:[],skill:"Ask",skillID:"free",
                                 model:"fixture",target:"",answer:"\(i) " + prose,finishedAt:.now)
            }
            let entry = HistoryEntry(kind:.agent,originalText:"Test",resultText:prose,
                                     modeOrTargetLang:"free",providerLabel:"Fixture",modelID:"fixture")
            entry.transcript = try JSONEncoder().encode(turns)
            entry.updateSummary(turns)
            db.mainContext.insert(entry)
            rows.append(entry)
        }
        try db.mainContext.save()
        controller.prepare(viewModel:vm,modelContainer:db,openingStandard:true,onOpenHistory:{})
        controller.attachWorkspace()
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        weak var root = controller.window?.contentView
        var selection = counts.map { _ in [Double]() }
        var layout = selection
        var totals = selection
        var peak = footprint()
        print("fixture_KiB",peak)
        for i in 0..<104 {
            let j = i % rows.count
            let start = now()
            try await owner.selectSession(rows[j].id,context:db.mainContext)
            let ready = now()
            root?.layoutSubtreeIfNeeded()
            let end = now()
            guard controller.window?.isVisible == false, root != nil,
                  controller.viewModel?.session.chat.turns.count == counts[j] else {
                throw TaskIssue("Unexpected history selection")
            }
            if i >= 4 {
                selection[j].append(ready-start)
                layout[j].append(end-ready)
                totals[j].append(end-start)
            }
            try await Task.sleep(for:.milliseconds(55))
            peak = max(peak,footprint())
            if (i+1).isMultiple(of:20) { print("switches",i+1,"KiB",footprint()) }
        }
        for (j,n) in counts.enumerated() {
            let times = totals[j].sorted()
            print("turns",n,"select_ms",selection[j].sorted()[12],"layout_ms",layout[j].sorted()[12],
                  "total_p50",times[12],"p95",times[23])
        }
        controller.close()
        try await Task.sleep(for:.seconds(6))
        guard root == nil, controller.window == nil else { throw TaskIssue("Workspace retained") }
        print("peak_sample_KiB",peak,"closed_KiB",footprint())
    }

    func run() async throws {
        if CommandLine.arguments.contains("--hidden") {
            let flags = Set(CommandLine.arguments)
            guard !flags.isDisjoint(with:["--local-history","--pipeline","--workloads","--prepare-only","--transcript","--quiet","--switch-history","--plugin-catalog"]) else { throw TaskIssue("Unsupported hidden workload") }
        }
        if CommandLine.arguments.contains("--pipeline") { try await pipeline(); return }
        if CommandLine.arguments.contains("--workloads") { try workloads(); return }
        setbuf(stdout, nil)
        let suite = "Richer.Bench.\(UUID())"
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        let store = ProviderStore(defaults: preferences)
        store.add(
            ProviderConfig(
                id: UUID(), kind: .ollama, label: "Offline", baseURL: "http://127.0.0.1:1", defaultModel: "Bench",
                keychainKeyId: nil))
        let container = try ModelContainer(
            for: HistoryEntry.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        if CommandLine.arguments.contains("--plugin-catalog") {
            // Invalid endpoints make any accidental dependency on a live service visible.
            let servers = (0..<20).map { MCPServer(name:"Service \($0)",endpoint:"https://service-\($0).invalid/mcp") }
            preferences.set(try JSONEncoder().encode(servers),forKey:MCPServer.key)
            let baseline = footprint()
            for count in [100,500] {
                let skills = (0..<count).map { Skill(name:"Fixture \($0)",instruction:"Test instructions") }
                preferences.set(try JSONEncoder().encode(skills),forKey:"richer.skills.v1")
                let vm = InputViewModel(providerStore:store,library:SkillLibrary(defaults:preferences),toolDefaults:preferences)
                let start = now()
                guard vm.pickerTools.count == 20, vm.pickerSkills.count >= count else { throw TaskIssue("Missing plugins") }
                let cold = now()-start
                var samples = [Double]()
                for i in 0..<105 {
                    let t = now()
                    let rows = CodexSuggestion.plugins(CodexToken(marker:"/",query:"fixture-9",range:NSRange(location:0,length:10)),
                                                       skills:vm.pickerSkills,servers:vm.pickerTools)
                    guard !rows.isEmpty else { throw TaskIssue("Missing match") }
                    if i >= 5 { samples.append(now()-t) }
                }
                samples.sort()
                print("skills",count,"servers",20,"first_lookup_ms",cold,"p50_ms",samples[49],"p95_ms",samples[94],"delta_KiB",footprint()-baseline)
            }
            return
        }
        if CommandLine.arguments.contains("--switch-history") {
            try await switchHistory(store,preferences,container)
            return
        }
        if CommandLine.arguments.contains("--quiet") {
            try await quiet(store,preferences,container)
            return
        }
        if CommandLine.arguments.contains("--prepare-only") {
            try await prepareOnly(store,preferences,container)
            return
        }
        if let i = CommandLine.arguments.firstIndex(of:"--local-history") {
            guard i+1 < CommandLine.arguments.count else { throw TaskIssue("Missing path") }
            try await localHistory(CommandLine.arguments[i+1],store,preferences,container)
            return
        }
        if CommandLine.arguments.contains("--transcript") {
            try await transcript(store, preferences, container)
            return
        }
        let controller = InputWindowController()
        func makeVM() -> InputViewModel {
            InputViewModel(
                providerStore: store,
                library: SkillLibrary(defaults: preferences),
                session: TaskSession { _, _ in StreamFixture() })
        }
        let vm = makeVM()
        print("startup_KiB", footprint(), "rss_KiB", rss())
        let start = now()
        controller.show(viewModel: vm, modelContainer: container, onOpenHistory: {})
        let (panel, editor) = try await ready(controller)
        print("first_panel_ms", now() - start, "screens", NSScreen.screens.count, "key", panel.isKeyWindow)
        print("panel_KiB",footprint())
        var switches = [Double]()
        for n in 0..<48 {
            let choice = AgentEngine.allCases[n % AgentEngine.allCases.count]
            let tick = now()
            vm.session.override = store.configuration(choice)
            render(panel)
            switches.append(now() - tick)
        }
        vm.session.override = nil
        print("switch_agent_ms", switches.sorted()[23], "p95", switches.sorted()[45],"footprint_KiB",footprint())
        let repository = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: repository) }
        let fixture = Data(String(repeating: "let example = 1\n", count: 512).utf8)
        for i in 0..<4096 {
            try fixture.write(to: repository.appendingPathComponent("\(i).swift"))
        }
        let base = footprint()
        let attach = now()
        let item = try await MaterialReader.shared.read(Material.files([repository])[0])
        guard let folder = item.folder, item.text.isEmpty, item.bytes == 0 else { throw TaskIssue("Eager folder read") }
        print("folder_4096_files_attach_ms", now() - attach, "delta_KiB", footprint() - base)
        let scan = now()
        let result = try await folder.run(.init(folder: 1, action: "search", query: "absent keyword"))
        guard result.contains("Partial") else { throw TaskIssue("Scan budget exceeded") }
        print("bounded_search_ms", now() - scan, "delta_KiB", footprint() - base)
        let label = NSTextField(labelWithString: "Richer offline test 2026")
        label.font = .systemFont(ofSize: 36)
        label.frame = CGRect(x: 0, y: 0, width: 520, height: 72)
        label.drawsBackground = true
        label.backgroundColor = .white
        label.textColor = .black
        let bitmap = label.bitmapImageRepForCachingDisplay(in: label.bounds)!
        label.cacheDisplay(in: label.bounds, to: bitmap)
        let data = bitmap.representation(using: .png, properties: [:])!
        let pdf = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        try label.dataWithPDF(inside: label.bounds).write(to: pdf)
        defer { try? FileManager.default.removeItem(at: pdf) }
        let load = Task {
            for i in 0..<100 {
                let before = now()
                let parsed = try await MaterialReader.shared.read(
                    Material(name: "fixture-\(i).png", source: .image(data)))
                guard parsed.text.isEmpty, let jpeg = parsed.jpeg, try await OCRService.recognize(jpeg:jpeg).contains("2026") else { throw TaskIssue("Vision recognition failed") }
                if i == 0 { print("vision_first_ms", now() - before, "footprint_KiB",footprint()) }
                let document = try await MaterialReader.shared.read(Material.files([pdf])[0])
                if i == 0 { print("first_PDF_KiB",footprint()) }
                guard document.text.contains("2026") else { throw TaskIssue("PDF extraction failed") }
            }
        }
        var wake = [Double]()
        var firstKey = [Double]()
        var feedback = [Double]()
        var stop = [Double]()
        var keys = 0
        for i in 0..<100 {
            controller.minimize()
            try await Task.sleep(for: .milliseconds(10))
            var t = now()
            controller.show(viewModel: vm, modelContainer: container, onOpenHistory: {})
            let (active, field) = try await ready(controller)
            wake.append(now() - t)
            if active.isKeyWindow { keys += 1 }
            if field !== editor { throw TaskIssue("Editor was rebuilt") }
            t = now()
            field.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
            render(panel)
            guard vm.inputText == "x" && field.string == "x" else { throw TaskIssue("Lost first key") }
            firstKey.append(now() - t)
            vm.session.prepare(vm, context: container.mainContext)
            for _ in 0..<100 where vm.session.output.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
            guard vm.session.running && !vm.session.output.isEmpty else { throw TaskIssue("Stream unavailable at \(i): \(vm.session.error ?? vm.session.status)") }
            try await Task.sleep(for: .milliseconds(18))
            t = now()
            field.insertText("b", replacementRange: NSRange(location: NSNotFound, length: 0))
            render(panel)
            guard vm.inputText == field.string && vm.inputText.contains("b") else { throw TaskIssue("Dropped input") }
            feedback.append(now() - t)
            t = now()
            field.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
            render(panel)
            guard vm.session.running else { throw TaskIssue("Escape cancelled the active run") }
            t = now()
            vm.session.stop()
            render(panel)
            guard !vm.session.running else { throw TaskIssue("Explicit stop failed") }
            stop.append(now() - t)
            let frozen = vm.session.output
            try await Task.sleep(for: .milliseconds(12))
            guard frozen == vm.session.output else { throw TaskIssue("Stale output") }
            print("sample", i, wake[i], feedback[i], stop[i])
            vm.resetForFreshInput()
            try await Task.sleep(for: .milliseconds(15))
        }
        print("key_window_count", keys)
        for (key, values) in [("wake", wake), ("first_key", firstKey), ("typing", feedback), ("stop", stop)] {
            let sorted = values.sorted()
            print(key, "p50", sorted[49], "p95", sorted[94], "max", sorted[99])
        }
        print("after_load_KiB", footprint(), "rss_KiB", rss())
        controller.close()
        let instances = NSHashTable<InputViewModel>.weakObjects()
        for i in 1...50 {
            do {
                let next = makeVM()
                instances.add(next)
                controller.show(viewModel: next, modelContainer: container, onOpenHistory: {})
                _ = try await ready(controller)
                try await Task.sleep(for: .milliseconds(15))
                controller.close()
            }
            try await Task.sleep(for: .milliseconds(45))
            if i % 5 == 0 {
                print("cycle", i, "rss_KiB", rss(), "panels", NSApp.windows.filter { $0 is InputPanel }.count)
            }
        }
        try await Task.sleep(for: .seconds(1))
        print("retained_after_settle", instances.allObjects.count, "footprint_KiB", footprint())
        vm.inputText = "preserve my draft"
        controller.prepare(viewModel: vm, modelContainer: container, onOpenHistory: {})
        controller.minimize()
        try await Task.sleep(for: .seconds(6))
        guard controller.panel == nil, controller.viewModel === vm else { throw TaskIssue("Hidden window retained") }
        let restore = now()
        controller.prepare(viewModel: vm, modelContainer: container, onOpenHistory: {})
        guard controller.panel != nil, vm.inputText == "preserve my draft" else { throw TaskIssue("Draft lost") }
        print("restore_draft_ms", now() - restore)
        controller.close()
        guard keys == 100 else { throw TaskIssue("Lost key window") }
        try await load.value
        print("vision_and_pdf_samples", 100)
        try await Task.sleep(for:.seconds(4))
        print("after_ocr_idle_KiB",footprint())
        let dictionary = try? await DictionaryService(providerStore: store).lookup(
            text: "hello", provider: .systemDictionary)
        print("dictionary_found", dictionary != nil)
        guard instances.allObjects.isEmpty else { throw TaskIssue("Closed sessions still retained") }
        for (values, budget) in [(wake, 100.0), (firstKey, 50.0), (feedback, 50.0), (stop, 100.0)] {
            guard values.sorted()[94] <= budget else { throw TaskIssue("P95 over budget") }
        }
    }

    // Drive real AppKit events in an isolated process. Report paced event-loop
    // latency including the 16 ms yield, not display frame times.
    // Explicit opt-in. Read only the selected rows, keep decoded data in process,
    // use the isolated store for navigation and never print text, paths or IDs.
    // Use a consistent display for hidden tests even if focus moves between screens.
    private func placeOffscreenFixture(_ window:NSWindow) {
        precondition(!window.isVisible)
        if let display = NSScreen.screens.first {
            window.setFrameOrigin(NSPoint(x:display.frame.minX+10,y:display.frame.minY+10))
        }
        print("backing_scale",window.backingScaleFactor)
    }

    func localHistory(_ path:String,_ store:ProviderStore,_ prefs:UserDefaults,_ db:ModelContainer) async throws {
        var handle:OpaquePointer?
        defer { sqlite3_close(handle) }
        guard sqlite3_open_v2(path,&handle,SQLITE_OPEN_READONLY,nil) == SQLITE_OK else { throw TaskIssue("History unavailable") }
        func query(_ sql:String,_ read:(OpaquePointer)throws->Void) throws {
            var statement:OpaquePointer?
            guard sqlite3_prepare_v2(handle,sql,-1,&statement,nil) == SQLITE_OK, let statement else { throw TaskIssue("History schema mismatch") }
            defer { sqlite3_finalize(statement) }
            while sqlite3_step(statement) == SQLITE_ROW { try read(statement) }
        }
        func blob(_ row:OpaquePointer,_ column:Int32)->Data {
            guard let p = sqlite3_column_blob(row,column) else { return Data() }
            return Data(bytes:p,count:Int(sqlite3_column_bytes(row,column)))
        }
        var sessions = [[ChatSession.Turn]]()
        for order in ["length(ZTRANSCRIPT)","ZTURNCOUNT","instr(ZSEARCHTEXT,'svg')>0","exists(select 1 from ZHISTORYIMAGE where ZOWNER=e.Z_PK)"] {
            try query("SELECT Z_PK,ZTRANSCRIPT FROM ZHISTORYENTRY e WHERE ZTRANSCRIPT IS NOT NULL ORDER BY (\(order)) DESC,length(ZTRANSCRIPT) DESC,Z_PK LIMIT 1") { row in
                var images = [String:Data]()
                try query("SELECT ZKEY,ZBYTES FROM ZHISTORYIMAGE WHERE ZOWNER=\(sqlite3_column_int64(row,0))") { r in
                    images[String(cString:sqlite3_column_text(r,0))] = blob(r,1)
                }
                let turns = try HistoryEntry.decode(blob(row,1),images:images)
                guard !turns.isEmpty else { throw TaskIssue("Empty fixture") }
                sessions.append(turns)
                print("turns",turns.count,"image count",images.count)
            }
        }
        guard sessions.count == 4 else { throw TaskIssue("Missing history") }
        let coordinator = Coordinator(providerStore:store)
        coordinator.modelContainer = db
        defer { coordinator.stop() }
        let hidden = CommandLine.arguments.contains("--hidden")
        func show(_ turns:[ChatSession.Turn]) {
            let vm = InputViewModel(providerStore:store,library:SkillLibrary(defaults:prefs),toolDefaults:prefs)
            let entry = HistoryEntry(kind:.agent,originalText:"Offline",resultText:"",modeOrTargetLang:"free",providerLabel:"Offline",modelID:"Test")
            vm.session.restore(entry,turns:turns,vm:vm)
            if hidden {
                let controller = coordinator.inputController
                controller.prepare(viewModel:vm,modelContainer:db,openingStandard:true,onOpenHistory:{})
                controller.attachWorkspace()
                controller.window?.contentView?.layoutSubtreeIfNeeded()
                precondition(controller.window?.isVisible == false && controller.panel == nil)
            } else {
                coordinator.openInputWindow(transferred:vm)
                if coordinator.inputController.window == nil { vm.switchWindow() }
            }
            precondition(vm.session.chat.turns.count == turns.count)
        }
        func views(_ v:NSView)->[NSScrollView] {
            if let view = v as? NSScrollView { return [view] }
            return v.subviews.flatMap(views)
        }
        func cpu()->UInt64 { clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) }
        let cold = footprint()
        print("before_window_KiB",cold)
        show(sessions[0])
        let controller = coordinator.inputController
        if hidden, let window = controller.window { placeOffscreenFixture(window) }
        controller.window?.setContentSize(NSSize(width:1040,height:720))
        try await Task.sleep(for:.seconds(1))
        for cycle in 0..<3 {
            if cycle > 0 { show(sessions[0]); try await Task.sleep(for:.milliseconds(380)) }
            guard let root = controller.window?.contentView,
                  let scroll = views(root).max(by:{ ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }),
                  let doc = scroll.documentView,doc.bounds.height > scroll.contentView.bounds.height else { throw TaskIssue("No scrollable history") }
            let start = cpu()
            let before = scroll.contentView.bounds.minY
            var distance:CGFloat = 0
            for i in 0..<60 {
                let event = CGEvent(scrollWheelEvent2Source:nil,units:.pixel,wheelCount:1,wheel1:i < 30 ? 100 : -100,wheel2:0,wheel3:0)!
                scroll.scrollWheel(with:NSEvent(cgEvent:event)!)
                controller.window?.displayIfNeeded()
                try await Task.sleep(for:.milliseconds(16))
                distance = max(distance,abs(scroll.contentView.bounds.minY-before))
            }
            guard distance > 100 else { throw TaskIssue("Missing movement") }
            print("scroll_ms",(cpu()-start)/1000000,"distance",Int(distance),"KiB",footprint())
            let switching = cpu()
            for group in sessions.dropFirst() {
                show(group)
                try await Task.sleep(for:.milliseconds(380))
            }
            print("switch_ms",(cpu()-switching)/1000000,"KiB",footprint())
        }
        if hidden {
            show(sessions[1])
            try await Task.sleep(for:.milliseconds(600))
            guard let root = controller.window?.contentView,
                  let scroll = views(root).max(by:{ ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }),
                  let doc = scroll.documentView else { throw TaskIssue("Missing transcript") }
            let clip = scroll.contentView
            let amount: Int32 = CommandLine.arguments.contains("--fixed-distance") ? 4 : Int32(max(1,min(225,(doc.bounds.height-clip.bounds.height)/64)))
            for pass in 0..<3 {
                let start = cpu(), origin = clip.bounds.minY
                for _ in 0..<60 {
                    guard let cg = CGEvent(scrollWheelEvent2Source:nil,units:.pixel,wheelCount:1,
                                           wheel1:pass == 1 ? -amount : amount,wheel2:0,wheel3:0),
                          let event = NSEvent(cgEvent:cg) else { throw TaskIssue("Missing wheel event") }
                    scroll.scrollWheel(with:event)
                    root.layoutSubtreeIfNeeded()
                    try await Task.sleep(for:.milliseconds(16))
                }
                let moved = abs(clip.bounds.minY-origin)
                print("continuous_ms",(cpu()-start)/1000000,"distance",Int(moved),"KiB",footprint())
                guard moved > 10, controller.window?.isVisible == false else { throw TaskIssue("Missing movement") }
            }
            return
        }
        weak var previousRoot = controller.window?.contentView
        controller.window?.performClose(nil)
        try await Task.sleep(for:.seconds(6))
        guard controller.window == nil, previousRoot == nil else { throw TaskIssue("Retained workspace") }
        print("closed_KiB",footprint())
        let reopen = now()
        show(sessions[0])
        guard let window = controller.window, window.isVisible, let root = window.contentView else {
            throw TaskIssue("Cannot reopen history")
        }
        root.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        print("reopen_ms",now()-reopen)
        try await Task.sleep(for:.milliseconds(500))
        guard views(root).contains(where:{ ($0.documentView?.frame.height ?? 0) > 3000 }) else {
            throw TaskIssue("Missing reopened transcript")
        }
        let originalSize = root.bounds.size
        for pass in 1...3 {
            let start = cpu()
            for i in 0..<60 {
                let delta = CGFloat(15 - abs(i % 30 - 15)) * 10
                window.setContentSize(NSSize(width:originalSize.width + delta,height:originalSize.height))
                window.displayIfNeeded()
                try await Task.sleep(for:.milliseconds(16))
            }
            window.setContentSize(originalSize)
            window.delegate?.windowDidEndLiveResize?(Notification(name:NSWindow.didEndLiveResizeNotification,object:window))
            try await Task.sleep(for:.milliseconds(300))
            print("history_resize_ms",(cpu()-start)/1000000,"pass",pass,"KiB",footprint())
            guard views(root).contains(where:{ ($0.documentView?.frame.height ?? 0) > 3000 }) else {
                throw TaskIssue("Missing resized transcript")
            }
        }
        show(sessions[1])
        try await Task.sleep(for:.seconds(1))
        guard let other = controller.window?.contentView,
              let scroll = views(other).max(by:{ ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }),
              let document = scroll.documentView else { throw TaskIssue("Missing longest chat") }
        let clip = scroll.contentView
        let amount = max(1,min(100, Int((document.frame.height-clip.bounds.height)/31)))
        print("longest_wheel_points",amount)
        for phase in ["wheel","resize"] {
            let start = cpu()
            let origin = clip.bounds.minY
            var distance:CGFloat = 0
            for i in 0..<60 {
                if phase == "wheel" {
                    guard let cg = CGEvent(scrollWheelEvent2Source:nil,units:.pixel,wheelCount:1,
                                           wheel1:Int32(i < 30 ? amount : -amount),wheel2:0,wheel3:0),
                          let event = NSEvent(cgEvent:cg) else { throw TaskIssue("No wheel") }
                    scroll.scrollWheel(with:event)
                } else {
                    let delta = CGFloat(15 - abs(i % 30 - 15)) * 10
                    window.setContentSize(NSSize(width:originalSize.width + delta,height:originalSize.height))
                }
                window.displayIfNeeded()
                try await Task.sleep(for:.milliseconds(16))
                distance = max(distance,abs(clip.bounds.minY-origin))
            }
            window.setContentSize(originalSize)
            if phase == "resize" {
                window.delegate?.windowDidEndLiveResize?(Notification(name:NSWindow.didEndLiveResizeNotification,object:window))
            }
            try await Task.sleep(for:.milliseconds(300))
            print("longest",phase,"cpu_ms",(cpu()-start)/1000000,"KiB",footprint(),"distance",Int(distance))
            if phase == "wheel" && distance < 10 { throw TaskIssue("Longest chat did not move") }
        }
        window.performClose(nil)
    }

    func transcript(_ store:ProviderStore, _ prefs:UserDefaults, _ db:ModelContainer) async throws {
        let vm = InputViewModel(providerStore:store,library:SkillLibrary(defaults:prefs),toolDefaults:prefs)
        let heading = "|Date|Count|Cost|Rate|Orders|Region|Average|Channel|Change|Score|\n|---|---:|---:|---:|---:|---|---:|---|---:|---:|\n"
        let table = heading + (1...80).map { "|2026-12-\($0)|\($0)|27.45|43.6%|159|华东地区|0.5|Web|+0.6%|81|" }.joined(separator:"\n")
        let prose = String(repeating:"这是第一个测试。 **Hello** This is a fairly long paragraph to measure resizing. ",count:10)
        let distinct = CommandLine.arguments.contains("--distinct")
        let turns = (1...180).map { index -> ChatSession.Turn in
            let answer: String
            if index.isMultiple(of:15) {
                answer = distinct ? table.replacingOccurrences(of:"华东",with:"区域\(index)") : table
            } else {
                answer = distinct ? "\(index) " + prose : prose
            }
            return ChatSession.Turn(id:UUID(),question:"Sample \(index)",attachments:[],
                skill:"Ask",skillID:"free",model:"Test",target:"",answer:answer)
        }
        func entry(_ name:String) -> HistoryEntry {
            HistoryEntry(kind:.agent,originalText:name,resultText:table,modeOrTargetLang:"free",providerLabel:"Test",modelID:"Test")
        }
        vm.session.restore(entry("Test"),turns:turns,vm:vm)
        let coordinator = Coordinator(providerStore:store)
        coordinator.modelContainer = db
        defer { coordinator.stop() }
        for i in 1...45 {
            let row = entry("Test \(i)")
            row.updateSummary([])
            db.mainContext.insert(row)
        }
        try db.mainContext.save()
        let hidden = CommandLine.arguments.contains("--hidden")
        if hidden {
            coordinator.inputController.prepare(viewModel:vm,modelContainer:db,openingStandard:true,onOpenHistory:{})
            coordinator.inputController.attachWorkspace()
        } else {
            coordinator.openInputWindow(transferred:vm)
            vm.switchWindow()
        }
        try await Task.sleep(for:.seconds(2))
        guard let window = coordinator.inputController.window, let root = window.contentView else { throw TaskIssue("Missing window") }
        precondition(!hidden || !window.isVisible)
        if hidden { placeOffscreenFixture(window) }
        window.setContentSize(NSSize(width:1040,height:720))
        root.layoutSubtreeIfNeeded()
        try await Task.sleep(for:.milliseconds(420))
        root.layoutSubtreeIfNeeded()
        func scrollViews(_ view:NSView) -> [NSScrollView] {
            if let scroll = view as? NSScrollView { return [scroll] }
            return view.subviews.flatMap(scrollViews)
        }
        guard let scroll = scrollViews(root).max(by:{ ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }),
              let document = scroll.documentView, document.bounds.height > 5000 else { throw TaskIssue("Missing transcript") }
        let clip = scroll.contentView
        func tableCount(_ v:NSView) -> Int {
            if v is NSTextView { return 1 }
            return v.subviews.reduce(0) { $0 + tableCount($1) }
        }
        let visibleTables = tableCount(document)
        print("initial_text_views",visibleTables)
        guard visibleTables < 12 else { throw TaskIssue("All historical tables mounted") }
        // Sample only the synthetic answer area. No snapshots leave memory.
        // A retina bitmap itself leaves several MiB of idle allocator pages.
        // Measure without those allocations separately from the visual assertions.
        let layoutOnly = hidden && CommandLine.arguments.contains("--layout-only")
        func checkVisible(_ view: NSScrollView) throws {
            if layoutOnly { root.layoutSubtreeIfNeeded(); return }
            let rect = root.convert(view.bounds, from: view).insetBy(dx: 24, dy: 20)
            guard let image = root.bitmapImageRepForCachingDisplay(in: rect) else {
                throw TaskIssue("Missing transcript bitmap")
            }
            if hidden, let ctx = NSGraphicsContext(bitmapImageRep:image) {
                // A hidden NSWindow has no composited background. Render the
                // same region on its native surface before sampling contrast.
                root.layoutSubtreeIfNeeded()
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = ctx
                ctx.cgContext.translateBy(x:-rect.minX,y:-rect.minY)
                root.effectiveAppearance.performAsCurrentDrawingAppearance {
                    NSColor.windowBackgroundColor.setFill()
                    rect.fill()
                    root.displayIgnoringOpacity(rect,in:ctx)
                }
                NSGraphicsContext.restoreGraphicsState()
            } else {
                root.cacheDisplay(in: rect, to: image)
            }
            guard image.bitsPerSample == 8, !image.isPlanar, let bytes = image.bitmapData else {
                throw TaskIssue("Unsupported transcript bitmap")
            }
            var low = 255, high = 0
            for y in stride(from: 0, to: image.pixelsHigh, by: 5) {
                let row = bytes.advanced(by: y * image.bytesPerRow)
                for x in stride(from: 0, to: image.pixelsWide, by: 5) {
                    let green = Int(row[x * image.samplesPerPixel + 1])
                    low = min(low, green)
                    high = max(high, green)
                    if high - low >= 65 { return }
                }
            }
            throw TaskIssue("Blank transcript viewport")
        }
        func sample(_ name:String,_ action:(Int)->Void) async throws {
            var times = [Double]()
            let cpu = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
            for i in 0..<60 {
                let start = now()
                action(i)
                if hidden { root.layoutSubtreeIfNeeded() }
                window.displayIfNeeded()
                try await Task.sleep(for:.milliseconds(16))
                times.append(now()-start)
            }
            times.sort()
            print(name,"cpu_ms",(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)-cpu)/1000000,
                  "paced_ms_p50",times[29],"p95",times[56],"max",times[59],"footprint_KiB",footprint())
        }
        func wheel(_ delta:Int32) {
            if let event = CGEvent(scrollWheelEvent2Source:nil,units:.pixel,wheelCount:1,wheel1:delta,wheel2:0,wheel3:0),
               let wheel = NSEvent(cgEvent:event) { scroll.scrollWheel(with:wheel) }
        }
        func reportViewport(_ phase:String) {
            let heights = scrollViews(document).compactMap { nested -> CGFloat? in
                guard let text = nested.documentView as? NSTextView, text.isSelectable else { return nil }
                return text.convert(text.visibleRect, to: clip).intersection(clip.bounds).height
            }
            print("viewport",phase,"height",Int(document.bounds.height),"table_points",Int(heights.reduce(0,+)),"mounted",heights.count,"gap",Int(document.bounds.maxY - clip.bounds.maxY))
        }
        let matched = CommandLine.arguments.contains("--matched")
        func settleAtEnd(_ phase: String) async throws {
            // A lazy stack may revise its estimated height after each jump.
            // Require two stable samples before charging CPU to the next phase.
            var stable = 0
            for _ in 0..<12 {
                clip.scroll(to: NSPoint(x:0, y:max(0,document.bounds.maxY - clip.bounds.height)))
                scroll.reflectScrolledClipView(clip)
                root.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                try await Task.sleep(for:.milliseconds(160))
                stable = abs(document.bounds.maxY-clip.bounds.maxY) < 2 ? stable+1 : 0
                if stable == 2 { break }
            }
            reportViewport(phase)
            guard stable == 2,
                  scrollViews(document).contains(where: { nested in
                      guard let text = nested.documentView as? NSTextView else { return false }
                      return text.convert(text.visibleRect, to:clip).intersection(clip.bounds).height > 350
                  }) else { throw TaskIssue("Bottom table is not visible") }
        }
        if matched {
            reportViewport("initial")
            try await settleAtEnd("start")
        }
        if CommandLine.arguments.contains("--check-reader") {
            guard hidden else { throw TaskIssue("Reader fixture requires a hidden window") }
            for (delta,width) in [(24,1046),(240,1100)] {
                wheel(Int32(delta))
                try await Task.sleep(for:.milliseconds(200))
                window.setContentSize(NSSize(width:width,height:720))
                try await Task.sleep(for:.milliseconds(500))
                reportViewport("reader")
                guard document.bounds.maxY - clip.bounds.maxY > 5 else {
                    throw TaskIssue("Resizing pulled the reader to the bottom")
                }
            }
            print("PASS: reader stays away from the bottom across width changes")
            return
        }
        let resizeStart = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
        try await sample("resize") { window.setContentSize(NSSize(width:990+abs($0%30-15)*10,height:720)) }
        // Programmatic frame changes omit AppKit's end-of-drag notification.
        window.delegate?.windowDidEndLiveResize?(Notification(name:NSWindow.didEndLiveResizeNotification,object:window))
        try await Task.sleep(for:.milliseconds(300))
        print("settled resize cpu_ms",(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)-resizeStart)/1000000,
              "footprint_KiB",footprint())
        guard abs(document.bounds.maxY-clip.bounds.maxY) < 60 else { throw TaskIssue("Lost bottom anchor") }
        // All three builds have settled on the same bottom table here.
        // A later jump to a lazy stack's estimated height cannot guarantee that.
        reportViewport("anchor")
        print("table_anchor_KiB",footprint())
        try await sample("scroll") { wheel($0 < 30 ? 160 : -160) }
        reportViewport("reversal")
        try await sample("long scroll") { _ in wheel(225) }
        reportViewport("continuous")
        guard document.bounds.maxY-clip.bounds.maxY > 2000 else { throw TaskIssue("Scroll did not move") }
        if matched {
            try await Task.sleep(for:.milliseconds(500))
            reportViewport("paused")
            print("paused_KiB",footprint())
            try await settleAtEnd("return")
            print("returned_KiB",footprint())
        }
        try checkVisible(scroll)
        let live = InputViewModel(providerStore:store,library:vm.library,toolDefaults:prefs)
        if hidden {
            coordinator.inputController.prepare(viewModel:live,modelContainer:db,openingStandard:true,onOpenHistory:{})
        } else { coordinator.openInputWindow(transferred:live) }
        live.session.running = true
        let block = prose + "\n|A|B|\n|---|---|\n" + String(repeating:"|abc|21|\n", count:12) + "\n"
        live.session.output = String(repeating:block, count:10)
        try await Task.sleep(for:.milliseconds(500))
        guard let viewport = scrollViews(root).max(by:{ ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }),
              let body = viewport.documentView, body.bounds.height > 5000 else { throw TaskIssue("Missing stream") }
        for i in 0..<32 {
            live.session.output += i.isMultiple(of:8) ? block : "More text.\n"
            let area = viewport.contentView
            let delta: CGFloat = i < 8 ? 0 : i < 20 ? -320 : 460
            let y = min(body.bounds.height - area.bounds.height, max(0, area.bounds.minY + delta))
            area.scroll(to: CGPoint(x:0,y:y))
            viewport.reflectScrolledClipView(area)
            try await Task.sleep(for:.milliseconds(40))
            if i.isMultiple(of:4) { try checkVisible(viewport) }
        }
        precondition(!hidden || !window.isVisible)
        live.session.running = false
        print(layoutOnly ? "Layout only, bitmap checks skipped" : "PASS: long transcript and streaming tables stay visible while scrolling")
        try await Task.sleep(for:.seconds(2))
        let start = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
        try await Task.sleep(for:.seconds(3))
        print("idle_cpu_percent",Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)-start)/3e7,"footprint_KiB",footprint())
    }
}

// --hidden --quiet [--tg] [--many] [-richer.palette mist]
// Exercise the real 50 s long poll without touching the user's bot or network.
// Each of two 51 s observation windows covers one empty poll completion.
private final class QuietBot:URLProtocol {
    static let lock = NSLock()
    static var calls = 0
    override class func canInit(with request:URLRequest) -> Bool { true }
    override class func canonicalRequest(for request:URLRequest) -> URLRequest { request }
    override func stopLoading() { work?.cancel() }
    private var work:DispatchWorkItem?
    override func startLoading() {
        precondition(request.url?.lastPathComponent == "getUpdates")
        Self.lock.withLock { Self.calls += 1 }
        let block = DispatchWorkItem { [weak self] in
            guard let self else { return }
            client?.urlProtocol(self,didReceive:HTTPURLResponse(url:request.url!,statusCode:200,httpVersion:nil,headerFields:nil)!,cacheStoragePolicy:.notAllowed)
            client?.urlProtocol(self,didLoad:Data("{\"ok\":true,\"result\":[]}".utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        work = block
        DispatchQueue.global().asyncAfter(deadline:.now()+50, execute:block)
    }
}
extension NativeBench {
    func quiet(_ store:ProviderStore,_ preferences:UserDefaults,_ db:ModelContainer) async throws {
        let flags = CommandLine.arguments
        let tg = flags.contains("--tg")
        preferences.set(tg,forKey:"tg.enabled")
        preferences.set("7",forKey:"tg.user")
        let count = flags.contains("--many") ? 100 : 0
        let jobs = (0..<count).map { _ in Schedule(prompt:"unused",next:.now.addingTimeInterval(7200)) }
        preferences.set(try JSONEncoder().encode(jobs),forKey:"richer.schedules.v1")
        let c = Coordinator(providerStore:store,defaults:preferences)
        c.modelContainer = db
        c.schedules.tick()
        precondition(c.schedules.items.count == count)
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [QuietBot.self]
        let task = Task { if tg { await c.telegram.listen(BotAPI("mock",config:cfg)) } }
        defer { task.cancel(); c.stop() }
        let vm = InputViewModel(providerStore:store,library:c.skills,toolDefaults:preferences)
        c.inputController.prepare(viewModel:vm,modelContainer:db,openingStandard:true,onOpenHistory:{})
        c.inputController.attachWorkspace()
        c.inputController.window!.contentView?.layoutSubtreeIfNeeded()
        precondition(!c.inputController.window!.isVisible)
        func usage() -> rusage_info_v6 {
            var info = rusage_info_v6()
            let rc = withUnsafeMutablePointer(to:&info) { p in
                p.withMemoryRebound(to:rusage_info_t?.self, capacity:1) { proc_pid_rusage(getpid(),RUSAGE_INFO_V6,$0) }
            }
            precondition(rc == 0)
            return info
        }
        try await Task.sleep(for:.seconds(4))
        for cycle in 1...2 {
            let start = now(), cpu = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID), a = usage()
            try await Task.sleep(for:.seconds(51))
            let b = usage(), dt = now() - start
            let elapsedCPU = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - cpu
            let polls = QuietBot.lock.withLock { QuietBot.calls }
            guard polls == (tg ? cycle+1 : 0) else { throw TaskIssue("Unexpected poll count during idle sample") }
            print("jobs",count,"tg",tg,"polls",polls,"cpu_pct",Double(elapsedCPU)/1e4/dt,
                  "mW",Double(b.ri_energy_nj-a.ri_energy_nj)/1e3/dt,
                  "wakes",b.ri_interrupt_wkups-a.ri_interrupt_wkups,"KiB",footprint())
        }
    }
}

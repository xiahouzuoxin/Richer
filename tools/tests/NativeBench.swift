import AppKit
import Darwin
import QuartzCore
import SwiftData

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
        let app = NSApplication.shared
        let delegate = NativeBench()
        app.setActivationPolicy(.accessory)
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
    func run() async throws {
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
        let controller = InputWindowController()
        func makeVM() -> InputViewModel {
            InputViewModel(
                providerStore: store, comparisonStore: ComparisonStore(defaults: preferences),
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
                guard parsed.text.contains("2026") else { throw TaskIssue("Vision recognition failed") }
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
            guard !vm.session.running else { throw TaskIssue("Escape failed") }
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
}

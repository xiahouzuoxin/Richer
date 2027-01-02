import Foundation
@testable import Richer

@main struct PluginLiveTests {
    static func main() async {
        do { try await run() }
        catch { print("FAIL:",error.localizedDescription); exit(1) }
    }
    @MainActor static func run() async throws {
        if CommandLine.arguments.contains("--web") {
            let web = try await PluginKind.web.install()
            let client = try await LiveTurn(web)
            let hits = try await client.call("web_search", arguments:#"{"objective":"Find the official IANA page about reserved example domains","search_queries":["site:iana.org example domains RFC 2606"]}"#)
            print("Parallel search:",String(hits.prefix(230)))
            guard hits.lowercased().contains("iana") else { throw TaskIssue("Missing IANA result") }
            let page = try await client.call("web_fetch", arguments:#"{"urls":["https://example.com/"]}"#)
            print("Parallel fetch:",String(page.prefix(230)))
            guard page.lowercased().contains("example domain") else { throw TaskIssue("Missing example page") }
            print("PASS: live search and public page reading")
        }
        if CommandLine.arguments.contains("--browser") {
            let browser = try await PluginKind.browser.install()
            print("Installed",browser.endpoint)
            try await interact(browser)
            try await Task.sleep(for:.seconds(3))
        }
    }
    @MainActor static func interact(_ browser: MCPServer) async throws {
        let client = try await LiveTurn(browser)
        let first = try await client.call("inspect_page",arguments:#"{"url":"https://www.selenium.dev/selenium/web/web-form.html"}"#)
        print("First:",String(first.prefix(560)))
        func ref(_ text:String, _ role:String) throws -> String {
            for line in text.components(separatedBy:"\n") where line.contains(role) {
                if let found = line.range(of:#"@?e[0-9]+"#,options:.regularExpression) {
                    return "@e" + line[found].filter(\.isNumber)
                }
            }
            throw TaskIssue("Missing " + role)
        }
        _ = try await client.call("snapshot",arguments:"{}")
        let filled = try await client.call("fill",arguments:MCPClient.json(["ref":try ref(first,"textbox"),"text":"RicherFixture"]))
        guard filled.contains("RicherFixture") else { throw TaskIssue("Fill did not stick.") }
        let next = try await client.call("click",arguments:MCPClient.json(["ref":try ref(filled,"button \"Submit\"")]))
        print("After click:",String(next.prefix(250)))
        let verified = try await client.call("snapshot",arguments:"{}")
        guard verified.contains("Received!") else { throw TaskIssue("Form not received.") }
        precondition(client.approvals == 2)
        print("PASS: isolated browser open, snapshot, fill, click and verify on public Selenium demo")
    }
}

// Drive the actual loop and approval gate with deterministic tool choices.
// This fixture has no model credentials and no access to the user's registry.
@MainActor private final class LiveTurn {
    let vm: InputViewModel
    let loop: AgentLoop
    let suite = UUID().uuidString
    let prefs: UserDefaults
    private var names: [String] = []
    private(set) var approvals = 0

    init(_ server:MCPServer) async throws {
        prefs = UserDefaults(suiteName:suite)!
        prefs.set(try JSONEncoder().encode([server]),forKey:MCPServer.key)
        let store = ProviderStore(defaults:prefs)
        let config = ProviderConfig(id:UUID(),kind:.ollama,label:"Fixture",baseURL:"http://localhost:11434",
                                    defaultModel:"test",keychainKeyId:nil)
        store.add(config)
        vm = InputViewModel(providerStore:store,library:SkillLibrary(defaults:prefs),toolDefaults:prefs)
        vm.session.override = config
        vm.selectPlugin(server.id)
        vm.inputText = "Public test"
        vm.session.lastProvider = config
        let plan = try vm.session.makePlan(vm)
        vm.session.lastInput = plan.input
        guard let runtime = plan.runtime else { throw TaskIssue("Missing runtime") }
        loop = AgentLoop(runtime:runtime,session:vm.session,destination:"Fixture",reviewer:LiveReviewer())
        var request = plan.requests[0]
        try loop.configure(&request)
        precondition(request.tools.map(\.name) == ["discover"])
        _ = try await loop.discover(0)
        try loop.configure(&request)
        names = request.tools.map { String($0.name.drop(while:{ $0 != "_" }).dropFirst()) }
        vm.session.grantChanged = { [weak self] in
            guard let self, let grant = self.vm.session.grant else { return }
            precondition(server.plugin == .browser && grant.detail.contains("www.selenium.dev") &&
                         (grant.title.hasSuffix("fill") || grant.title.hasSuffix("click")))
            precondition(grant.detail.contains(grant.title.hasSuffix("click") ? "Submit" : "Text input"))
            self.approvals += 1
            Task { @MainActor in self.vm.session.allow(grant.id) }
        }
    }

    func call(_ name:String,arguments:String) async throws -> String {
        guard let index = names.firstIndex(of:name) else { throw TaskIssue("Missing tool: " + name) }
        return try await loop.invoke(index,MCPClient.arguments(arguments))
    }

    deinit { prefs.removePersistentDomain(forName:suite) }
}

// Deterministic verdicts for live transport tests. Real review has its own opt-in suite.
private struct LiveReviewer: LLMClient {
    func stream(_ request:LLMRequest) -> AsyncThrowingStream<TextDelta,Error> {
        AsyncThrowingStream { stream in
            let object = try? MCPClient.arguments(request.messages.last?.content ?? "")
            let name = object?["tool"] as? String ?? ""
            stream.yield(.init(text:["fill","click"].contains(name) ? "ASK" : "ALLOW"))
            stream.finish()
        }
    }
}

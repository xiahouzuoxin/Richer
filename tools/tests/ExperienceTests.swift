import AppKit
import CryptoKit
import SwiftData
@testable import Richer

@main @MainActor struct ExperienceTests {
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

    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        try await checkOpenRouter()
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
        var turn = ChatSession.Turn(id:id,question:"Review this",attachments:["April.csv"],skill:"Refine",skillID:"refine",model:"Fake",target:"",notes:"",answer:"四月 🔎")
        let old = try JSONEncoder().encode(turn)
        let migrated = try JSONDecoder().decode(ChatSession.Turn.self,from:old)
        precondition(migrated.elapsedSeconds == nil)
        turn.elapsedSeconds = 7
        turn.inputs = [.init(data:Data([1,2]),ocrOnly:false)]
        turn.imageNames = ["scan.png", "April.csv"]
        turn.liveExcerpt = "local contents"
        turn.tools = [.init(name:"fixture",status:"completed")]
        var chat = ChatSession(turns:[turn])
        for query in ["四月","APRIL","review","🔎"] {
            let matches = try await ChatSession.find(query,in:chat.turns)
            precondition(matches == [id])
        }
        chat.removeAttachmentContext(id)
        precondition(chat.turns[0].liveExcerpt == nil && chat.turns[0].inputs == nil)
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
        let controller = InputWindowController()
        controller.prepare(viewModel:vm,modelContainer:db,onOpenHistory:{})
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
        print("PASS experience: find, context removal, progress, diff, hidden panel")
    }
}

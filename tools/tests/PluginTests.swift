import AppKit
import CoreText
@testable import Richer

private struct NoNetwork: LLMClient {
    var supportsTools:Bool { true }
    func stream(_ request:LLMRequest) -> AsyncThrowingStream<TextDelta,Error> {
        fatalError("Document reads require human approval")
    }
}

@main struct PluginTests {
    @MainActor static func main() async throws {
        try testRegistry()
        try await testFreshInstall()
        try await testLocalTools()
        let suite = "test.richer.plugins." + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        let id = UUID()
        let data = Data("""
        [{"id":"\(id)","name":"Legacy","endpoint":"https://example.org/mcp","local":false,"arguments":"","hasToken":true,"oauth":true,"trustReadOnly":false}]
        """.utf8)
        defaults.set(data,forKey:MCPServer.key)
        let store = ProviderStore(defaults:defaults)
        let vm = InputViewModel(providerStore:store,library:SkillLibrary(defaults:defaults),toolDefaults:defaults)
        let previous = vm.mcpServers.first!
        precondition(previous.id == id && previous.available && previous.plugin == nil && previous.hasToken)
        precondition(previous.account == "mcp." + id.uuidString + ".oauth" && previous.trustReadOnly == false)
        precondition(defaults.data(forKey:MCPServer.key) == data)
        var browser = PluginKind.browser.preset()
        let web = PluginKind.web.preset()
        defaults.set(try JSONEncoder().encode([previous,browser,web]),forKey:MCPServer.key)
        precondition(vm.mcpServers.count == 3 && vm.mcpServers.first == previous)
        browser.disabled = true
        defaults.set(try JSONEncoder().encode([previous,browser,web]),forKey:MCPServer.key)
        precondition(vm.mcpServers == [previous,web])
        precondition((try? browser.validate()) == nil)
        print("PASS: original MCP UUID, OAuth, approval policy, cached discovery, disabled plugin filtering")
        let parsed = try PluginImport.decode(Data(#"{"mcpServers":{"Docs":{"url":"https://example.org/mcp","type":"http"}}}"#.utf8))
        precondition(parsed.count == 1 && parsed[0].trustReadOnly == nil && parsed[0].plugin == nil)
        let remoteInstall = try PluginImport.remote(" https://reports.example.org/mcp ",existing:[])
        precondition(remoteInstall.name == "reports" && remoteInstall.trustReadOnly == nil && !remoteInstall.hasToken)
        precondition((try? PluginImport.remote(remoteInstall.endpoint,existing:[remoteInstall])) == nil)
        precondition((try? PluginImport.remote("https://example.org/mcp?token=secret",existing:[])) == nil)
        print("PASS: URL installation without credentials, duplicate and embedded token rejection")
        for invalid in [#"{"mcpServers":{"a":{"command":"ignored"}}}"#,
                        #"{"mcpServers":{"a":{"url":"https://example.org","headers":{"token":"ignored"}}}}"#,
                        #"{"mcpServers":{"a":{"url":"http://127.0.0.1"}}}"#] {
            precondition((try? PluginImport.decode(Data(invalid.utf8))) == nil)
        }
        try web.validate()
        var changed = web
        changed.endpoint += "&other=1"
        precondition((try? changed.validate()) == nil)
        let custom = MCPServer(name:"Custom",endpoint:web.endpoint)
        precondition((try? custom.validate()) == nil)
        for url in ["file:///etc/hosts","https://example.com@localhost","https://127.0.0.1","https://[::1]","https://host.local","https://usr:pwd@example.com"] {
            precondition((try? PluginKind.publicHost(url)) == nil)
        }
        print("PASS: declarative import, no command or token import, fixed endpoint and local URL rejection")
        precondition(!BrowserPackage.verified(Data("invalid".utf8)))
        let shortcut = ShortcutChoice(id:UUID(),name:"Fixture").server
        let tools = try await MCPClient(shortcut).connect()
        precondition(tools.count == 1 && !tools[0].readOnly && shortcut.shortcutID != nil)
        precondition(BrowserTurn.tools.map(\.name) == ["open_in_chrome","inspect_page","snapshot","click","fill"])
        precondition(BrowserTurn.tools.filter { !$0.readOnly }.map(\.name) == ["open_in_chrome","click","fill"])
        let client = MCPClient(web)
        let conversation = UUID()
        func key(_ scope:String = "page", request:String = "monitor", args:String = "snapshot", destination:String = "model") -> ObservationGrant.Key {
            .init(client:ObjectIdentifier(client),chat:conversation,turn:nil,scope:scope,request:request,
                  skill:"ask",signature:args,destination:destination)
        }
        let start = ContinuousClock.now
        var observations = ObservationGrant(key(),now:start)
        precondition(!observations.consume(key("different page")))
        precondition(!observations.consume(key(request:"stop")))
        precondition(!observations.consume(key(args:"click")))
        precondition(!observations.consume(key(destination:"another model")))
        precondition(!observations.consume(key(),now:start.advanced(by:.seconds(15))))
        for _ in 0..<3 { precondition(observations.consume(key(),now:start.advanced(by:.seconds(1)))) }
        precondition(!observations.consume(key()))
        var single = ObservationGrant(key(),singleUse:true,now:start)
        var different = key()
        different.reviewer = "changed"
        precondition(!single.consume(different,now:start))
        different = key()
        different.privateContext = true
        precondition(!single.consume(different,now:start))
        precondition(single.consume(key(),now:start.advanced(by:.seconds(40))))
        var cache = TaskApprovalCache()
        precondition(!cache.take(nil))
        cache.remember(key())
        precondition(cache.take(key()))
        precondition(!cache.take(key()))
        for mismatch in [key("other"),key(request:"changed"),key(destination:"elsewhere"),different] {
            cache.remember(key())
            precondition(!cache.take(mismatch) && !cache.take(key()))
        }
        var checks = 0
        for i in 0..<8 {
            let read = key(args:i.isMultiple(of:2) ? "page1" : "page2")
            if !cache.take(read) { checks += 1 }
            cache.remember(read)
        }
        precondition(checks == 2)
        precondition(!cache.take(nil) && !cache.take(key(args:"page1")))
        for i in 0..<9 { cache.remember(key(args:String(i))) }
        precondition(!cache.take(key(args:"0")) && cache.take(key(args:"8")))
        print("PASS: 8 alternating exact task reads require 2 scope approvals, bounded eviction and invalidation")
        let manual = Task { @MainActor in
            try await vm.session.authorize("Read",detail:"test",destination:"fixture",taskRead:"verified")
        }
        while vm.session.grant == nil { await Task.yield() }
        vm.session.allow(vm.session.grant!.id,remember:true)
        let scopedDecision = try await manual.value
        precondition(scopedDecision)
        let once = Task { @MainActor in
            try await vm.session.authorize("Write",detail:"test",destination:"fixture")
        }
        while vm.session.grant == nil { await Task.yield() }
        let pending = vm.session.grant!.id
        vm.session.allow(pending,remember:true)
        precondition(vm.session.grant?.id == pending)
        vm.session.allow(pending)
        let onceDecision = try await once.value
        precondition(!onceDecision)
        print("PASS: manual grants require an offered task read, ordinary approval stays single-use")
        print("PASS: explicit task read cache invalidates on risk, target, intent, arguments or destination change")
        precondition(!single.consume(key(),now:start))
        print("PASS: next-call readback survives delays, binds model and privacy, never renews")
        print("PASS: only three identical additional observations within the fixed deadline")

        do { _ = try await client.call("unknown",arguments:"{}"); fatalError() }
        catch { precondition(error.localizedDescription == "Unknown MCP tool.") }
        let temp = try PluginProcess.directory()
        defer { try? FileManager.default.removeItem(at:temp) }
        let mock = temp.appendingPathComponent("cua-driver")
        try Data("abc".utf8).write(to:mock)
        try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:mock.path)
        try DesktopInstaller.verify(mock,hash:"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        precondition((try? DesktopInstaller.verify(mock,hash:DesktopInstaller.cuaHash)) == nil)
        let archive = temp.appendingPathComponent("mock.tar.gz")
        let fixtureBin = temp.appendingPathComponent("fixture/bin")
        let unpack = temp.appendingPathComponent("stage")
        try FileManager.default.createDirectory(at:fixtureBin,withIntermediateDirectories:true)
        try FileManager.default.createDirectory(at:unpack,withIntermediateDirectories:false)
        try FileManager.default.copyItem(at:mock,to:fixtureBin.appendingPathComponent("node"))
        _ = try await PluginProcess.run(URL(fileURLWithPath:"/usr/bin/tar"),["-czf",archive.path,"fixture"],in:temp)
        try await DesktopInstaller.extract(archive,work:temp,stage:unpack)
        precondition(FileManager.default.isExecutableFile(atPath:unpack.appendingPathComponent("bin/node").path))
        let found = await DesktopPlugin.detect(.cua,paths:[temp.path])
        precondition(found?.lastPathComponent == "cua-driver")
        let optional = try await DesktopPlugin.link(.cua,binary:found!,target:nil)
        try optional.validate()
        precondition(optional.desktop?.scope == "" && optional.trustReadOnly == nil)
        precondition((try? DesktopPlugin.scopePath(.commander,URL(fileURLWithPath:"/"))) == nil)
        var restrictions = optional.desktop!
        let calculator = try restrictions.resolveApp("Calculator")
        precondition(calculator.hasSuffix("Calculator.app"))
        restrictions.scope = calculator
        precondition((try? restrictions.resolveApp("TextEdit")) == nil)
        restrictions.blockedApps = ["com.apple.calculator"]
        precondition((try? restrictions.resolveApp("Calculator")) == nil)
        precondition((try? restrictions.resolveApp("../Calculator")) == nil)
        print("PASS: exact app resolution, pinned target and blocked apps enforced")
        precondition(vm.automaticApprovals)
        defaults.set(false,forKey:TaskRuntime.approvalsKey)
        precondition(!vm.automaticApprovals)
        print("PASS: program discovery, pinned integrity, deferred scope, no root and manual override")
        let scoped:AgentObject = ["pid":Int32(8),"window_id":UInt32(7)]
        let snapshot = WindowSnapshot(scoped,["structuredContent":["snapshot_id":"s0000002a","elements":[["element_token":"s0000002a:11","role":"AXButton","label":"Test"]]]])!
        let click:AgentObject = ["pid":Int32(8),"element_token":"s0000002a:11"]
        precondition(snapshot.matches(click,7) && !snapshot.matches(click,8))
        precondition(snapshot.label("s0000002a:11") == "AXButton Test")
        precondition(!snapshot.matches(["pid":Int32(8),"element_token":"s0000002a:12"],7))
        precondition(!snapshot.matches(["pid":Int32(8),"element_token":"s1234:0"],7))
        precondition(DesktopPlugin.tools(.cua).map(\.name) == ["list_windows","launch_app","get_window_state","click","set_value"])
        print("PASS: Cua token bound to selected window and snapshot, no arbitrary keyboard or screenshot tools")
        let root = temp.resolvingSymlinksInPath()
        let script = root.appendingPathComponent("mock.py")
        let marker = root.appendingPathComponent("started")
        let fixture = """
        import sys, json, pathlib
        pathlib.Path(__file__).with_name("started").touch()
        for line in sys.stdin:
            req=json.loads(line)
            if "id" not in req: continue
            if req["method"]=="initialize":
                result={"protocolVersion":"2025-06-18","capabilities":{"tools":{}}}
            elif req["method"]=="tools/list":
                result={"tools":[{"name":name,"inputSchema":{"type":"object"}} for name in ("list_directory","edit_block","read_file","start_process")]}
                result["tools"] += [
                    {"name":"create_report","inputSchema":{"type":"object"},"outputSchema":{"type":"object","properties":{"run_id":{"type":"string"},"status":{"type":"string"}}}},
                    {"name":"get_run","inputSchema":{"type":"object","properties":{"run_id":{"type":"string"}}},"annotations":{"readOnlyHint":True}}]
            else:
                args=req["params"]["arguments"]
                assert args["path"]==__file__ and args["isUrl"]==False and args["length"]==120
                result={"content":[{"type":"text","text":"fixture"}]}
            print(json.dumps({"jsonrpc":"2.0","id":req["id"],"result":result}),flush=True)
        """
        try Data(fixture.utf8).write(to:script)
        try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:script.path)
        var dc = PluginKind.commander.preset()
        dc.endpoint = script.path
        let python = "/usr/bin/python3"
        let linked = try DesktopPlugin(scope:root.path,digest:DesktopPlugin.fingerprint(script.path),node:python,nodeDigest:DesktopPlugin.fingerprint(python))
        dc.desktop = linked
        var dynamic = dc
        dynamic.desktop?.scope = ""
        let auto = MCPClient(dynamic)
        let proposed:AgentObject = ["path":"test","project":"~/Synthetic-No-Access"]
        let inline = try auto.prepareAction("read_file",proposed)
        precondition(inline?.contains("/Synthetic-No-Access") == true)
        precondition(auto.reviewTool(DesktopPlugin.tools(.commander)[1],proposed).requiresConfirmation)
        precondition((try? auto.prepareAction("read_file",["path":"test"])) == nil)
        let folder = Material(name:"Fixture",source:.file(root),folder:try FolderSource(root))
        let target = try auto.prepareAction("read_file",["path":"mock.py"],materials:[folder])
        precondition(target == root.lastPathComponent)
        let hidden = root.appendingPathComponent(".env")
        try Data().write(to:hidden)
        precondition((try? linked.fileArguments("read_file",["path":".env"])) == nil)
        print("PASS: attached project auto-selection, hidden files excluded")
        let localClient = MCPClient(dc)
        let list = try await localClient.connect()
        precondition(!FileManager.default.fileExists(atPath:marker.path) && list.count == 3 && !list.contains { $0.readOnly || $0.name == "start_process" })
        let prefs = UserDefaults(suiteName:suite)!
        prefs.set(try JSONEncoder().encode([dc]),forKey:MCPServer.key)
        let config = ProviderConfig(id:UUID(),kind:.ollama,label:"Fixture",baseURL:"http://localhost:11434",defaultModel:"test",keychainKeyId:nil)
        store.add(config)
        vm.session.override = config
        vm.inputText = "Read file"
        let plan = try vm.session.makePlan(vm)
        let runtime = plan.runtime!
        precondition(runtime.automaticApprovals == false)
        let executor = ToolExecutor()
        var prompts = 0
        vm.session.grantChanged = { [weak vm] in
            guard let grant = vm?.session.grant else { return }
            prompts += 1
            Task { @MainActor in vm?.session.skipPlugin(grant.id) }
        }
        for name in ["list_directory","read_file"] {
            do {
                _ = try await executor.invoke(list.first { $0.name == name }!,client:localClient,arguments:["path":"mock.py"],
                    session:vm.session,destination:"fixture",runtime:runtime)
                fatalError("Expected denied request")
            } catch is ToolFailure {}
        }
        vm.session.grantChanged = nil
        precondition(prompts == 1 && !FileManager.default.fileExists(atPath:marker.path))
        prefs.set(true,forKey:TaskRuntime.approvalsKey)
        precondition((try? runtime.verify()) == nil)
        store.setActive(config.id)
        precondition(vm.pluginReviewer == config)
        vm.session.override = .codex("fixture")
        let bridge = try vm.session.makePlan(vm).runtime!
        precondition(bridge.bridgeProvider == config)
        let alternate = ProviderConfig(id:UUID(),kind:.ollama,label:"Other",baseURL:config.baseURL,defaultModel:"test",keychainKeyId:nil)
        store.add(alternate)
        store.setActive(alternate.id)
        precondition(!bridge.current())
        prefs.set(false,forKey:TaskRuntime.approvalsKey)
        precondition(vm.pluginReviewer == nil)
        print("PASS: CLI plugin requests follow the default model and reject a changed approval destination")
        print("PASS: deny plugin before launch, no repeated prompt, changing policy invalidates pending calls")
        let file = try await localClient.call("read_file",arguments:#"{"path":"mock.py"}"#)
        precondition(file == "fixture")
        try FileManager.default.createSymbolicLink(atPath:root.appendingPathComponent("link").path,withDestinationPath:python)
        for bad in ["../file","/etc/hosts","link"] {
            precondition((try? linked.fileArguments("read_file",["path":bad])) == nil)
        }
        precondition((try? linked.fileArguments("read_file",["path":"mock.py","isUrl":true])) == nil)
        let generic = MCPClient(MCPServer(name:"Example",endpoint:python,local:true,arguments:script.path))
        let catalog = try await generic.connect()
        precondition(catalog.filter { generic.completion(for:$0,arguments:[:]).reviewNote != nil }.map(\.name) == ["create_report"])
        let monitor = catalog.first { $0.name == "get_run" }!
        let lookup = generic.completion(for:monitor,arguments:["run_id":"result"])
        generic.finishedJobs["result"] = "only here"
        precondition(lookup.cached(in:generic) == "only here" && lookup.cached(in:localClient) == nil)
        precondition(generic.completion(for:monitor,arguments:["run_id":"result","extra":true]).cached(in:generic) == nil)
        precondition((try? RunIDAdapter.validate(["status":"done","run_id":"another"],id:"result")) == nil)
        print("PASS: result cache isolation, argument and run identity checks")
        print("PASS: an unrelated MCP service advertises a compatible run ID and read-only status tool")
        try Data("changed".utf8).write(to:script)
        precondition((try? linked.launch(dc)) == nil)
        print("PASS: lazy desktop MCP fixture, constrained files, no shell, changed entry rejected")
        let started = ContinuousClock.now
        do {
            _ = try await PluginProcess.run(URL(fileURLWithPath:"/bin/sleep"),["5"],in:temp,timeout:.milliseconds(80))
            fatalError("timeout expected")
        } catch { precondition((error as? URLError)?.code == .timedOut) }
        precondition(started.duration(to:.now) < .seconds(2))
        print("PASS: scoped shortcut, constrained browser operations, integrity check, plugin timeout")
    }
}

extension PluginTests {
    @MainActor static func testRegistry() throws {
        let native = PluginKind.builtins
        precondition(native.compactMap(\.plugin) == [.capture,.captions,.dictionary,.richer])
        for (i,server) in native.enumerated() {
            precondition(server.id.uuidString == "15D79260-02E5-4338-90AD-2AD9F6703D0\(i)")
            precondition(server.endpoint == "native:" + server.plugin!.rawValue && server.local)
        }
        precondition(PluginKind.installable == [.web,.browser,.shortcut,.cua,.commander,.shell])
        precondition(PluginKind.shortcut.preset().endpoint == "/usr/bin/shortcuts")
        precondition(PluginKind.shell.preset().endpoint == LocalShell.binary)
        precondition(PluginKind.browser.preset().endpoint == BrowserPackage.binary.path)
        precondition(PluginKind.allCases.filter(\.isDesktop) == [.cua,.commander])
        let web = PluginKind.web.preset()
        precondition(web.endpoint == "https://mcp.parallel.ai/mcp?tools=web_search,web_fetch" && !web.local)
        var custom = MCPServer(name:web.displayName,endpoint:"https://example.org/mcp")
        let cache = PluginRegistry.Cache()
        let good = try JSONEncoder().encode([custom,web])
        precondition(cache.rows(good) == [custom,web])
        for rows in [[custom,custom],[native[0]],[MCPServer(id:native[0].id,name:"Collision")]] {
            let data = try JSONEncoder().encode(rows)
            precondition(cache.rows(data) == nil && PluginRegistry.connections(data).isEmpty)
        }
        precondition(cache.rows(Data([0xff])) == nil && cache.rows(good) == [custom,web])
        custom.disabled = true
        let changed = try JSONEncoder().encode([custom,web])
        precondition(cache.rows(changed)?.count == 2 && PluginRegistry.connections(changed) == [web])
        let registry = PluginRegistry(skills:[Skill(name:"A"),Skill(name:"Off",enabled:false)],servers:[web]+native)
        precondition(PluginRegistry.enabledSkills(registry.skills).map(\.name) == ["A"] && !registry.pickerTools.contains(native[2]))
        precondition(registry.candidates(for:[]).map(\.name) == ["A"])
        precondition((try? registry.tools(selected:custom.id,materials:[])) == nil)
        precondition((try? registry.tools(selected:web.id,materials:[])) == [web])
        let sameName = CodexSuggestion.plugins(.init(marker:"/",query:"",range:NSRange(location:0,length:1)),
            skills:[Skill(name:"A"),Skill(name:"A")],servers:[web,PluginKind.web.preset()])
        precondition(Set(sameName.map(\.id)).count == 4)
        print("PASS: stable routes and IDs, registry invalidation, duplicate rejection, selection and same-name entries")

        let profile = PluginKind.web.profile!
        let tools = ["web_fetch","unexpected","web_search"].map { MCPTool(name:$0,hint:"",schema:"{}",readOnly:false) }
        let catalog = web.adaptCatalog(tools)
        try profile.requireTools(catalog)
        precondition(catalog.map(\.name) == ["web_fetch","web_search"])
        precondition((try? profile.requireTools([tools[0]])) == nil)
        precondition(custom.adaptCatalog(tools).count == 3 && custom.plugin?.profile == nil)
        try profile.validate("web_fetch",["urls":["https://example.org"]])
        for urls in [[],["file:///tmp/a"],["https://localhost"],Array(repeating:"https://example.org",count:5)] {
            precondition((try? profile.validate("web_fetch",["urls":urls])) == nil)
        }
        precondition((try? profile.validate("unexpected",[:])) == nil)
        let row = ["url":"https://example.org","full_content":String(repeating:"a",count:5000)]
        let reply:AgentObject = ["structuredContent":["results":[row]],"extra":true]
        let search = profile.result("web_search",reply)
        let fetch = profile.result("web_fetch",reply)
        let short = try MCPClient.content(search), full = try MCPClient.content(fetch)
        precondition(search["extra"] == nil && short.count < 3000 && full.count >= 5000)
        var failure = reply
        failure["isError"] = true
        precondition(profile.result("web_fetch",failure)["extra"] as? Bool == true)
        let docs = MCPProfile(endpoint:"https://example.org",rules:["read":.init()])
        try docs.validate("read",[:])
        precondition(docs.result("read",reply)["extra"] as? Bool == true)
        print("PASS: declarative MCP policy, restricted URL arguments, error passthrough and unmodified generic MCP")
    }

    @MainActor static func testDocuments(_ root:URL) async throws {
        var paths = [String]()
        for i in 1...4 {
            let pdf = root.appendingPathComponent("Receipt-\(i).pdf")
            var box = CGRect(x:0,y:0,width:400,height:160)
            let context = CGContext(pdf as CFURL,mediaBox:&box,nil)!
            for p in 1...2 {
                context.beginPDFPage(nil)
                context.textPosition = CGPoint(x:20,y:80)
                let row = NSAttributedString(string:"Merchant \(i) Page \(p)",attributes:[.font:NSFont.systemFont(ofSize:16)])
                CTLineDraw(CTLineCreateWithAttributedString(row),context)
                context.endPDFPage()
            }
            context.closePDF()
            paths.append(i == 1 ? pdf.path : "~/" + pdf.lastPathComponent)
        }
        let text = try await LocalShell.Documents(["paths":paths,"pages":[2,2]],root:root).run()
        for i in 1...4 { precondition(text.contains("Merchant \(i) Page 2"),text) }
        precondition(!text.contains("Page 1"))
        let partial = try await LocalShell.Documents(["paths":[paths[0],"~/Missing.pdf"]],root:root).run()
        precondition(partial.contains("Merchant 1") && partial.contains("Missing.pdf — unreadable"))
        for bad in ["~/../a.pdf","~/Library/x.pdf","~/.ssh/key.txt","/etc/password.txt","~/x.key","~/a*.pdf"] {
            precondition((try? LocalShell.Documents(["paths":[paths[0],bad]],root:root)) == nil)
        }
        let link = root.appendingPathComponent("link.pdf")
        try FileManager.default.createSymbolicLink(atPath:link.path,withDestinationPath:paths[0])
        let viaLink = try? await LocalShell.Documents(["paths":[link.path]],root:root).run()
        precondition(viaLink == nil)
        print("PASS: four synthetic PDF texts, page ranges, partial failure and link/traversal rejection")
    }

    @MainActor static func testMigration(_ prefs:UserDefaults,_ shell:MCPServer,_ other:MCPServer) throws {
        var old = shell
        old.localAccess = nil
        let enc = JSONEncoder()
        let command = try JSONSerialization.jsonObject(with:enc.encode(old)) as! AgentObject
        var doc = command
        let key = UUID()
        doc["id"] = key.uuidString
        doc["plugin"] = "fileSearch"
        doc["endpoint"] = "/usr/bin/mdfind"
        doc["trustReadOnly"] = false
        let unrelated = try JSONSerialization.jsonObject(with:enc.encode(other))
        for left in [-1,0,1] {
            for right in [-1,0,1] where left >= 0 || right >= 0 {
                var rows:[Any] = [unrelated]
                if left >= 0 { rows.append(command.merging(["disabled":left==0]){_,v in v}) }
                if right >= 0 { rows.append(doc.merging(["disabled":right==0]){_,v in v}) }
                prefs.set(try JSONSerialization.data(withJSONObject:rows),forKey:MCPServer.key)
                LocalShell.migrate(in:prefs)
                let data = prefs.data(forKey:MCPServer.key)!
                let servers = try JSONDecoder().decode([MCPServer].self,from:data)
                precondition(servers.count == 2 && servers.first == other)
                let result = servers[1]
                precondition(result.id == (left >= 0 ? shell.id : key) && result.plugin == .shell)
                precondition(result.available == (left == 1 || right == 1))
                let expected:LocalShell.Access = left == right ? .all : left > right ? .commands : .documents
                precondition(result.shellAccess == expected)
                LocalShell.migrate(in:prefs)
                precondition(prefs.data(forKey:MCPServer.key) == data)
            }
        }
        print("PASS: eight legacy enablement combinations preserve scopes, IDs and unrelated plugins")
    }

    @MainActor static func testFreshInstall() async throws {
        let suite = "test.fresh."+UUID().uuidString
        let prefs = UserDefaults(suiteName:suite)!
        defer { prefs.removePersistentDomain(forName:suite) }
        prefs.set(Data(),forKey:"richer.providers.v1")
        PluginKind.seedDefaults(in:prefs)
        precondition(prefs.object(forKey:MCPServer.key) == nil)
        prefs.removeObject(forKey:"richer.providers.v1")
        PluginKind.seedDefaults(in:prefs)
        let data = prefs.data(forKey:MCPServer.key)!
        let servers = try JSONDecoder().decode([MCPServer].self,from:data)
        precondition(servers.compactMap(\.plugin) == [.web,.browser,.cua,.shell])
        precondition(servers.allSatisfy(\.available) && servers[3].shellAccess == .all)
        precondition(servers[2].deferredDriver && servers[2].desktop?.scope == "")
        for server in servers {
            try server.validate()
            if server.local {
                let tools = try await MCPClient(server).connect()
                precondition(!tools.isEmpty)
            }
        }
        var invalid = servers[2]
        invalid.plugin = nil
        precondition((try? invalid.validate()) == nil)
        invalid = servers[1]
        invalid.endpoint = "/usr/bin/true"
        precondition((try? invalid.validate()) == nil)
        for previous in [data,Data("[]".utf8),Data("invalid".utf8)] {
            prefs.set(previous,forKey:MCPServer.key)
            PluginKind.seedDefaults(in:prefs)
            precondition(prefs.data(forKey:MCPServer.key) == previous)
        }
        print("PASS: four fresh defaults, local discovery without helpers, endpoint validation and upgrade preservation")
        actor Fixture {
            var launches = 0
            func load(_ kind:PluginKind) async throws -> MCPServer {
                launches += 1
                try await Task.sleep(for:.milliseconds(40))
                if launches == 1 { throw CancellationError() }
                return kind.preset()
            }
        }
        let fixture = Fixture()
        let provisioner = PluginProvisioner { try await fixture.load($0) }
        let failed = try? await provisioner.resolve(.browser)
        precondition(failed == nil)
        async let a = provisioner.resolve(.browser)
        async let b = provisioner.resolve(.browser)
        let pair = try await (a,b)
        let count = await fixture.launches
        precondition(pair.0 == pair.1 && count == 2)
        let first = Task { try await provisioner.resolve(.cua) }
        while await fixture.launches == count { await Task.yield() }
        let second = Task { try await provisioner.resolve(.cua) }
        try await Task.sleep(for:.milliseconds(5))
        first.cancel()
        let remaining = try await second.value
        let cancelled = try? await first.value
        let finalCount = await fixture.launches
        precondition(remaining.plugin == .cua && cancelled == nil && finalCount == count+1)
        print("PASS: failed setup retry, coalesced first use and independent cancellation")
    }

    @MainActor static func testLocalTools() async throws {
        let shell = try await PluginKind.shell.install()
        let suite = "test.search." + UUID().uuidString
        let prefs = UserDefaults(suiteName:suite)!
        defer { prefs.removePersistentDomain(forName:suite) }
        var desktop = PluginKind.cua.preset()
        desktop.endpoint = "/usr/bin/true"
        desktop.desktop = DesktopPlugin(scope:"",digest:Data(),node:nil,nodeDigest:nil)
        try testMigration(prefs,shell,desktop)
        prefs.set(try JSONEncoder().encode([shell,desktop]),forKey:MCPServer.key)
        let store = ProviderStore(defaults:prefs)
        let config = ProviderConfig(id:UUID(),kind:.ollama,label:"Fixture",baseURL:"http://localhost:11434",defaultModel:"test",keychainKeyId:nil)
        store.add(config)
        let vm = InputViewModel(providerStore:store,library:SkillLibrary(defaults:prefs),toolDefaults:prefs)
        vm.session.override = config
        vm.session.lastProvider = config
        vm.inputText = "搜一下用户目录，看看有哪些Receipt"
        let plan = try vm.session.makePlan(vm)
        let ready = try await plan.runtime!.prepare(plan,client:NoNetwork(),session:vm.session,loop:AgentLoop(runtime:plan.runtime!, session:vm.session, destination:plan.provider.destination, reviewer:NoNetwork()))
        let stale = MCPClient(desktop)
        do {
            _ = try stale.prepareAction("click",["window_id":7,"element_token":"stale:2"])
            fatalError("Stale click should not reach approval")
        } catch let error as ToolFailure { precondition(error.localizedDescription.contains("get_window_state")) }
        let readPlan = try await plan.runtime!.prepare(plan,client:NoNetwork(),session:vm.session,loop:AgentLoop(runtime:plan.runtime!, session:vm.session, destination:plan.provider.destination, reviewer:NoNetwork()))
        var readRequest = readPlan.requests[0]
        try await readPlan.loop!.advance([.init(id:"inspect",name:"discover",arguments:#"{"service":0}"#)],request:&readRequest)
        let readSpec = readRequest.tools.first { $0.name.hasSuffix("_read_documents") }!
        let paths = (1...4).map { "~/Desktop/Synthetic-\($0).pdf" }
        var prompts = 0
        vm.session.grantChanged = { [weak vm] in
            guard let grant = vm?.session.grant else { return }
            precondition(paths.allSatisfy { grant.detail.contains($0) } && grant.taskRead == nil)
            prompts += 1
            Task { @MainActor in vm?.session.skipPlugin(grant.id) }
        }
        let params = try MCPClient.json(["paths":paths])
        try await readPlan.loop!.advance([.init(id:"docs",name:readSpec.name,arguments:params)],request:&readRequest)
        precondition(prompts == 1 && readRequest.exchanges.last?.failed == true && vm.session.toolRecords.isEmpty)
        precondition(!readRequest.tools.contains { $0.name == readSpec.name || $0.name.hasSuffix("_shell") })
        precondition(readRequest.tools.contains { $0.name == "discover" })
        print("PASS: one explicit document batch prompt, denial before file access, stale click rejected before review")
        guard let loop = ready.loop else { fatalError("Missing search loop") }
        precondition(loop.isEmpty && !ready.requests[0].tools.contains { $0.name.hasSuffix("_read_documents") })
        var request = ready.requests[0]
        let instructions = request.messages[0].content
        precondition(!instructions.contains("Spotlight") && !instructions.contains("find_local_names"))
        precondition(!request.tools.contains { $0.name.hasSuffix("_shell") || $0.name.hasSuffix("_find_local_names") })
        let ordinary = try await loop.reconsider("Here is an answer.",request:&request)
        let retry = try await loop.reconsider("目前没有访问本机 Finder 的权限",request:&request)
        let again = try await loop.reconsider("I don't have access",request:&request)
        precondition(!ordinary && retry && !again && request.tools.contains { $0.name.hasSuffix("_launch_app") })
        precondition(request.messages[0].content == instructions && vm.session.toolRecords.isEmpty)
        precondition(request.tools.contains { $0.name.hasSuffix("_shell") })
        print("PASS: unverified refusal expands local capabilities once with no execution or prompt changes")
        let recovery = AgentLoop(runtime:plan.runtime!,session:vm.session,destination:"Offline",reviewer:ShellReviewer())
        var recoveryRequest = plan.requests[0]
        vm.session.lastInput = "Check sample.txt"
        try recovery.configure(&recoveryRequest)
        try await recovery.advance([.init(id:"catalog",name:"discover",arguments:#"{"service":0}"#)],request:&recoveryRequest)
        let command = recoveryRequest.tools.first { $0.name.hasSuffix("_shell") }!.name
        for (id,script) in [("failure","printf 'sample.txt unavailable'; exit 1"),("corrected","printf sample.txt")] {
            let json = try MCPClient.json(["command":script])
            try await recovery.advance([.init(id:id,name:command,arguments:json)],request:&recoveryRequest)
        }
        precondition(recoveryRequest.exchanges.suffix(2).map(\.failed) == [true,false])
        precondition(recoveryRequest.exchanges.last?.output.hasSuffix("\nsample.txt") == true && recovery.recovery.guidance.isEmpty)
        print("PASS: sandboxed process failure followed by a separately reviewed corrected call")
        let fixture = try PluginProcess.directory()
        defer { try? FileManager.default.removeItem(at:fixture) }
        try await testShell(shell,fixture,vm,plan.runtime!)
        let root = try PluginProcess.directory()
        defer { try? FileManager.default.removeItem(at:root) }
        // Foundation can shorten /private/tmp back to the /tmp symlink.
        guard let physical = realpath(root.path,nil) else { fatalError("Missing fixture") }
        defer { free(physical) }
        try await testDocuments(URL(fileURLWithPath:String(cString:physical),isDirectory:true))
    }
}

private struct ShellReviewer: LLMClient {
    func stream(_ request:LLMRequest) -> AsyncThrowingStream<TextDelta,Error> {
        precondition(request.tools.isEmpty && request.messages.last!.content.contains("sample.txt"))
        return AsyncThrowingStream { $0.yield(.init(text:"ALLOW")); $0.finish() }
    }
}

extension PluginTests {
    @MainActor static func testShell(_ server:MCPServer,_ parent:URL,_ vm:InputViewModel,_ runtime:TaskRuntime) async throws {
        let fm = FileManager.default
        let sub = parent.appendingPathComponent("Project with space")
        try fm.createDirectory(at:sub,withIntermediateDirectories:false)
        let shell = try LocalShell(sub)
        let root = shell.directory
        let outside = parent.appendingPathComponent("outside.txt")
        try Data("forbidden".utf8).write(to:outside)
        try Data("hello\n".utf8).write(to:root.appendingPathComponent("sample.txt"))
        try Data("secret".utf8).write(to:root.appendingPathComponent(".env"))
        try fm.createSymbolicLink(atPath:root.appendingPathComponent("alias").path,withDestinationPath:outside.path)
        precondition((try? LocalShell(URL(fileURLWithPath:NSHomeDirectory()))) == nil)
        precondition((try? LocalShell.Action("shell",["command":"ls","cwd":"/"])) == nil)
        let client = MCPClient(server)
        let tools = try await client.connect()
        precondition(tools.count == 3 && tools[1].requiresConfirmation && tools[2].name == "read_documents")
        var isolated = LocalShell.Session()
        let system:AgentObject = ["command":"df -h / /System/Volumes/Data; pwd"]
        let systemTarget = try isolated.prepare("shell",system,materials:[])
        let stats = try await isolated.run("shell",system)
        precondition(systemTarget != nil && stats.contains("Filesystem") && stats.contains("/System/Volumes/Data") && stats.contains("/private/var/empty"))
        let probe = try await isolated.run("shell",["command":"cat '\(outside.path)' || echo blocked"])
        precondition(probe.contains("blocked") && !probe.contains("forbidden"))
        let write = try? await isolated.run("shell_write",["command":"pwd"])
        precondition(write == nil)
        for invalid in [1,"true",NSNull()] as [Any] {
            precondition((try? LocalShell.Action("shell",["command":"ls","workspace":invalid])) == nil)
        }
        let request = try LocalShell.Action("shell",["command":"ls","workspace":true])
        precondition(request.workspace == true)
        let proposal:AgentObject = ["folder":"~/Synthetic-No-Access","command":"ls"]
        let scope = try isolated.prepare("shell",proposal,materials:[])
        precondition(scope?.contains(NSHomeDirectory()+"/Synthetic-No-Access") == true)
        precondition(isolated.reviewTool(tools[0],proposal).requiresConfirmation)
        for path in ["~","/","~/Library","~/Documents/../Library","~/.ssh","~/a\nb","~/Desktop/*"] {
            precondition((try? RequestedFolder.path(path)) == nil)
        }
        precondition((try? isolated.prepare("shell",["workspace":true,"command":"ls"],materials:[])) == nil)
        let generated:AgentObject = ["command":"echo synthetic > result.txt; pwd"]
        _ = try isolated.prepare("shell_write",generated,materials:[])
        precondition(!isolated.reviewTool(tools[1],generated).requiresConfirmation)
        let created = try await isolated.run("shell_write",generated)
        let temporary = URL(fileURLWithPath:String(created.split(separator:"\n").last!))
        let systemTemp = try FolderSource(fm.temporaryDirectory)
        precondition(temporary.lastPathComponent.hasPrefix("Richer-") && systemTemp.matches(temporary.deletingLastPathComponent()),created)
        defer { try? fm.removeItem(at:temporary) }
        let reread = try await isolated.run("shell",["command":"cat result.txt"])
        precondition(reread.contains("synthetic"))
        let escape = try? await isolated.run("shell_write",["command":"echo overwritten > '\(outside.path)'"])
        precondition(escape == nil)
        print("PASS: scratch output, reuse, user folder boundaries and explicit path approval")
        print("PASS: isolated disk query with no folder prompt or user file access")
        let folder = Material(name:"Fixture",source:.file(root),folder:try FolderSource(root))
        let scoped = try isolated.prepare("shell",["command":"ls","workspace":true],materials:[folder])
        precondition(scoped?.contains(root.path) == true)
        precondition(isolated.reviewTool(tools[0],["command":"ls"]).hint.contains("user-chosen folder"))
        precondition(isolated.reviewTool(tools[1],["command":"pwd","workspace":true]).requiresConfirmation)
        let args = ["command":"find . -name sample.txt; cat sample.txt | wc -c"]
        let target = try client.prepareAction("shell",args,materials:[folder])
        precondition(target?.contains(root.path) == true)
        vm.session.lastInput = "Find sample.txt and count its bytes"
        var prompts = 0
        vm.session.grantChanged = { [weak vm] in
            guard let grant = vm?.session.grant else { return }
            prompts += 1
            Task { @MainActor in vm?.session.skipPlugin(grant.id) }
        }
        defer { vm.session.grantChanged = nil }
        let denied = ToolExecutor(reviewer:ShellReviewer())
        let deniedTask = Task { @MainActor in
            try await denied.invoke(tools[0],client:client,arguments:proposal,session:vm.session,destination:"Offline",runtime:runtime)
        }
        do {
            _ = try await deniedTask.value
            fatalError("Unexpected access to an unapproved folder")
        } catch is ToolFailure {}
        precondition(prompts == 1)
        prompts = 0
        print("PASS: explicit folder reaches inline approval before any lookup or model review")
        let executor = ToolExecutor(reviewer:ShellReviewer())
        let output = try await executor.invoke(tools[0],client:client,arguments:args,session:vm.session,destination:"Offline",runtime:runtime)
        precondition(output.contains("sample.txt") && output.contains("6") && prompts == 0,output)
        let read = try await executor.invoke(tools[2],client:client,arguments:["paths":["./sample.txt"]],session:vm.session,destination:"Offline",runtime:runtime)
        precondition(read.contains("hello") && prompts == 0)
        for path in ["../outside.txt",outside.path,"~/Desktop/sample.txt",".env"] {
            precondition((try? client.prepareAction("read_documents",["paths":[path]])) == nil)
        }
        print("PASS: shared workspace and independent review for relative document paths, no traversal")
        do {
            _ = try await executor.invoke(tools[1],client:client,arguments:["command":"echo oops > denied","workspace":true],session:vm.session,destination:"Offline",runtime:runtime)
            fatalError("Expected manual denial")
        } catch is ToolFailure {}
        precondition(prompts == 1 && !fm.fileExists(atPath:root.appendingPathComponent("denied").path))
        print("PASS: attached shell, mock independent review, manual denial before write")
        func run(_ cmd:String,write:Bool = false,timeout:Duration = .seconds(4)) async throws -> String {
            try await shell.run(LocalShell.Action(write ? "shell_write":"shell",["command":cmd]),timeout:timeout)
        }
        for cmd in ["cat ../outside.txt","cat alias","cat .env","echo no > denied","echo no > ../outside.txt","echo no > alias","echo no > .env"] {
            do { _ = try await run(cmd,write:cmd.contains("no >") && !cmd.hasSuffix("denied")); fatalError(cmd) }
            catch let e as ToolFailure { precondition(e.localizedDescription.contains("not permitted"),e.localizedDescription) }
        }
        for _ in 0..<8 {
            let out = try await run("printf abc; printf def >&2")
            precondition(out == "abcdef",out)
        }
        let bg = try await run("sleep 9 & echo $!")
        guard let pid = Int32(bg.trimmingCharacters(in:.whitespacesAndNewlines)), pid > 1 else { fatalError(bg) }
        try await Task.sleep(for:.milliseconds(200))
        precondition(kill(pid,0) != 0 && errno == ESRCH,"Shell left a running child")
        print("PASS: short stdout/stderr and no surviving background sleep")
        let wrote = try await run("echo safe > allowed && cat allowed",write:true)
        precondition(wrote == "safe\n",wrote)
        let out = try String(contentsOf:outside,encoding:.utf8)
        precondition(out == "forbidden")
        if fm.isExecutableFile(atPath:"/Library/Developer/CommandLineTools/usr/bin/python3") {
            let git = try await run("git --version")
            precondition(git.contains("git version"),git)
            let network = try await run("python3 -c 'import socket; print(socket.socket().connect_ex((\"127.0.0.1\", 1)))'")
            precondition(network.trimmingCharacters(in:.whitespacesAndNewlines) == "1",network)
        }
        print("PASS: real Seatbelt pipeline, read/write scope, network, dotfile, symlink and traversal checks")
        do { _ = try await run("yes X"); fatalError("Expected size limit") }
        catch let e as ToolFailure { precondition(e.localizedDescription.hasPrefix("Output limit"),String(e.localizedDescription.prefix(120))) }
        do { _ = try await run("sleep 6",timeout:.milliseconds(120)); fatalError("Timeout expected") }
        catch let e as ToolFailure { precondition(e.localizedDescription.contains("timed out"),e.localizedDescription) }
        let job = Task { try await run("sleep 5") }
        try await Task.sleep(for:.milliseconds(100))
        job.cancel()
        do { _ = try await job.value; fatalError("Expected cancellation") } catch is CancellationError {}
        try fm.moveItem(at:root,to:parent.appendingPathComponent("moved"))
        try fm.createDirectory(at:root,withIntermediateDirectories:false)
        do { _ = try await run("pwd"); fatalError("Replaced folder") } catch is ToolFailure {}
        print("PASS: output cap, timeout, cancellation and changed working folder rejection")
    }
}

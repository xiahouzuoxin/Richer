import Foundation
@testable import Richer

@main struct PluginTests {
    @MainActor static func main() async throws {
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
        precondition(parsed.count == 1 && parsed[0].trustReadOnly == false && parsed[0].plugin == nil)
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
        precondition(BrowserTurn.tools.map(\.name) == ["open_page","snapshot","click","fill"])
        precondition(BrowserTurn.tools.filter { !$0.readOnly }.map(\.name) == ["click","fill"])
        let client = MCPClient(web)
        do { _ = try await client.call("unknown",arguments:"{}"); fatalError() }
        catch { precondition(error.localizedDescription == "Unknown MCP tool.") }
        let temp = try PluginProcess.directory()
        defer { try? FileManager.default.removeItem(at:temp) }
        let started = ContinuousClock.now
        do {
            _ = try await PluginProcess.run(URL(fileURLWithPath:"/bin/sleep"),["5"],in:temp,timeout:.milliseconds(80))
            fatalError("timeout expected")
        } catch { precondition((error as? URLError)?.code == .timedOut) }
        precondition(started.duration(to:.now) < .seconds(2))
        print("PASS: scoped shortcut, constrained browser operations, integrity check, plugin timeout")
    }
}

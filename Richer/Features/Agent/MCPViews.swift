import SwiftUI

private struct MCPRegistry: DynamicProperty {
    @AppStorage(MCPServer.key) private var data = Data()
    var valid: Bool { data.isEmpty || (try? JSONDecoder().decode([MCPServer].self, from:data)) != nil }
    var servers: [MCPServer] {
        get { (try? JSONDecoder().decode([MCPServer].self, from: data)) ?? [] }
        nonmutating set {
            guard valid, let encoded = try? JSONEncoder().encode(newValue) else { return }
            data = encoded
        }
    }
}

private struct AuthenticationBadge: View {
    let status: PluginAuthentication.Status
    var compact = false

    private var appearance:(String,String,Color) {
        switch status {
        case .authorized: (String(localized:"Authenticated"),"person.crop.circle.badge.checkmark",.green)
        case .configured: (String(localized:"Token saved · not verified"),"key.fill",.blue)
        case .required: (String(localized:"Sign-in required"),"person.crop.circle.badge.exclamationmark",.orange)
        case .reconnect: (String(localized:"Check credentials or reconnect"),"exclamationmark.triangle.fill",.orange)
        case .unchecked: (String(localized:"Authentication not checked"),"questionmark.circle",.secondary)
        }
    }

    var body: some View {
        let (label,symbol,color) = appearance
        HStack(spacing:5) {
            Image(systemName:symbol).foregroundStyle(color)
            if !compact { Text(verbatim:label).interfaceFont(.caption) }
        }.accessibilityElement(children:.ignore).accessibilityLabel(Text(verbatim:label)).help(label)
    }
}

struct PluginSettings: View {
    let addServer: Bool
    @State private var selectedTool: UUID?
    @State private var skill: Skill?
    let trySkill: ((Skill) -> Void)?
    init(addServer: Bool = false, toolID: UUID? = nil, discover: Bool = false, skill: Skill? = nil, trySkill: ((Skill) -> Void)? = nil) {
        _selectedTool = State(initialValue:toolID)
        _skill = State(initialValue:skill)
        self.trySkill = trySkill
        self.addServer = addServer
        _discover = State(initialValue:discover)
    }
    private var registry = MCPRegistry()
    @State private var editing: MCPServer?
    @State private var testing: MCPServer?
    @State private var deleting: MCPServer?
    @State private var error = ""
    @State private var discover = false
    @State private var importing = false
    @State private var installingSkill = false
    @Environment(Coordinator.self) private var coordinator
    @AppStorage(TaskRuntime.approvalsKey) private var automaticApprovals = true
    @State private var setup: MCPServer?
    @State private var connecting: MCPServer?
    @State private var busy: PluginKind?
    @State private var job: Task<Void,Never>?
    @State private var shortcuts: [ShortcutChoice] = []
    @State private var choosing = false
    @State private var address = ""

    private func install(_ plugin:PluginKind) {
        guard busy == nil else { return }
        error = ""
        busy = plugin
        job = Task {
            defer { busy = nil; job = nil }
            do {
                if plugin == .shortcut {
                    shortcuts = try await ShortcutChoice.list()
                    try Task.checkCancellation()
                    choosing = true
                } else {
                    let candidate = try await plugin.install()
                    try Task.checkCancellation()
                    if !registry.servers.contains(where:{ $0.plugin == plugin }) {
                        registry.servers.append(candidate)
                    }
                    discover = false
                }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private func pluginRow(_ title:String, icon:String, summary:String? = nil,
                           enabled:Binding<Bool>, auth:PluginAuthentication.Status? = nil, native:Bool = false, available:Bool = true, open:@escaping () -> Void) -> some View {
        HStack(spacing:10) {
            Button(action:open) {
                HStack(spacing:10) {
                    Image(systemName:icon).font(.system(size:14,weight:.medium))
                        .foregroundStyle(.tint).frame(width:28,height:28)
                        .background(Color.accentColor.opacity(0.09),in:.rect(cornerRadius:8))
                    VStack(alignment:.leading,spacing:3) {
                        Text(verbatim:title).fontWeight(.medium).lineLimit(1)
                        if let summary, !summary.isEmpty {
                            Text(verbatim:summary).interfaceFont(.caption).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle).help(summary)
                        }
                    }
                }.frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
            if let auth { AuthenticationBadge(status:auth,compact:true) }
            let action = native ? String(localized:"Allow agent access") : String(localized:"Enabled")
            Toggle(action,isOn:available ? enabled : .constant(false)).toggleStyle(SettingsSwitch()).controlSize(.mini)
                .disabled(!available)
                .accessibilityLabel(Text(verbatim:title + " · " + action)).help(action)
            Button(action:open) { Image(systemName:"chevron.right") }
                .buttonStyle(.borderless).help("Edit").accessibilityLabel("Edit")
        }.padding(.vertical,4)
    }

    private func access(_ kind:PluginKind) -> Binding<Bool> {
        Binding(get:{ !coordinator.disabledNativeTools.contains(kind.rawValue) },set:{ enabled in
            if enabled { coordinator.disabledNativeTools.remove(kind.rawValue) }
            else { coordinator.disabledNativeTools.insert(kind.rawValue) }
        })
    }

    private func update(_ server:MCPServer, change:(inout MCPServer) -> Void) {
        var list = registry.servers
        guard let index = list.firstIndex(of:server) else { return }
        change(&list[index])
        guard list[index] != server else { return }
        registry.servers = list
        PluginActivity.revoke(server.id)
    }

    private func enabled(_ server:MCPServer) -> Binding<Bool> {
        if let kind = server.plugin, kind.inProcess { return access(kind) }
        return Binding(get:{ server.available },set:{ value in
            update(server) { $0.disabled = !value }
        })
    }

    private func icon(_ server:MCPServer) -> String {
        server.plugin?.icon ?? (server.local ? "terminal" : "network")
    }

    private func installedRow(_ server:MCPServer) -> some View {
        let summary = server.plugin == .shell && server.shellAccess != .all
            ? server.shellAccess.title : (server.plugin == nil ? server.endpoint : nil)
        return pluginRow(server.displayName, icon:icon(server), summary:summary, enabled:enabled(server), auth:PluginAuthentication.shared.status(server)) {
            selectedTool = server.id
        }
    }

    private func toolDetail(_ server:MCPServer) -> some View {
        let native = server.plugin?.inProcess == true
        return VStack(spacing:0) {
            HStack {
                Button { selectedTool = nil } label: { Label("Plugins",systemImage:"chevron.left") }
                Spacer()
                if !native { Button("Remove…",role:.destructive) { deleting = server } }
            }.buttonStyle(.borderless).padding(.horizontal,18).frame(height:42)
            Divider()
            Form {
                Section {
                    if native { Toggle("Allow agent access",isOn:enabled(server)) }
                    else { Toggle("Enabled",isOn:enabled(server)) }
                    if let auth = PluginAuthentication.shared.status(server) {
                        AuthenticationBadge(status:auth)
                    }
                    Text(verbatim:server.plugin?.summary ?? server.endpoint)
                        .foregroundStyle(.secondary).textSelection(.enabled)
                } header: {
                    Label(server.displayName,systemImage:icon(server))
                        .interfaceFont(.title3).fontWeight(.semibold).foregroundStyle(.primary)
                }
                if server.plugin == .richer {
                    Section {
                        ForEach(ResourceAccess.allCases,id:\.self) { access in
                            Toggle(access.title,isOn:Binding(get:{ coordinator.resourceAccess.contains(access) },set:{ value in
                                if value { coordinator.resourceAccess.insert(access) }
                                else { coordinator.resourceAccess.remove(access) }
                            }))
                        }
                    } header: { Text("Access") } footer: {
                        Text("References share only the selected chat’s messages. Attachments and live captions require separate permission.")
                    }
                } else if let kind = server.plugin, native {
                    Section {
                        ShortcutRecorder(name:kind == .capture ? .screenshotOCR : .captionBar,
                                         label:"Shortcut",library:coordinator.skills)
                        HStack {
                            Button("Privacy") { SettingsNavigator.shared.show(.init(pane:.privacy),using:openSettings) }
                            if kind == .captions {
                                Button("Appearance") { SettingsNavigator.shared.show(.init(pane:.appearance),using:openSettings) }
                            }
                        }
                    } footer: {
                        Text("Agent access is separate from your shortcuts. Screenshots, microphone access and sharing captions require confirmation.")
                    }
                } else {
                    Section {
                        if server.plugin == .shell {
                            Picker("Local tools",selection:Binding(get:{ server.shellAccess },set:{ value in
                                update(server) { $0.localAccess = value }
                            })) {
                                ForEach(LocalShell.Access.allCases,id:\.self) { Text(verbatim:$0.title).tag($0) }
                            }
                        }
                        if let scope = server.desktop?.scope, !scope.isEmpty {
                            Text(verbatim:scope).textSelection(.enabled)
                        }
                        HStack {
                            if server.plugin == nil {
                                if !server.local {
                                    Button(server.oauth == true ? "Reconnect" : "Connect") { connecting = server }
                                        .disabled(!server.available)
                                }
                                Button("Edit") { editing = server }
                            }
                            if server.desktop != nil { Button("Access…") { setup = server } }
                            Button("Tools…") { testing = server }.disabled(!server.available)
                        }
                    }
                }
                if !error.isEmpty { Text(verbatim:error).foregroundStyle(.red).textSelection(.enabled) }
            }.formStyle(.grouped).toggleStyle(SettingsSwitch())
        }
    }

    @ViewBuilder private var catalog: some View {
        ForEach(PluginKind.allCases.filter { !$0.inProcess }) { plugin in
            HStack(spacing:12) {
                Image(systemName:plugin.icon).interfaceFont(.title2).frame(width:28).foregroundStyle(.tint)
                VStack(alignment:.leading,spacing:4) {
                    Text(verbatim:plugin.title).fontWeight(.medium)
                    Text(verbatim:plugin.summary).interfaceFont(.caption).foregroundStyle(.secondary)
                    if plugin == .browser {
                        Text(verbatim:"Vercel · agent-browser \(BrowserPackage.version) · 10 MB ↓")
                            .interfaceFont(.caption2).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if busy == plugin {
                    ProgressView().controlSize(.small)
                    Button("Cancel") { job?.cancel() }
                } else if plugin != .shortcut && registry.servers.contains(where: { $0.plugin == plugin }) {
                    Label("Installed",systemImage:"checkmark").foregroundStyle(.secondary)
                } else {
                    Button(plugin == .shortcut ? "Choose…" : "Install") { install(plugin) }.disabled(busy != nil)
                }
            }.padding(.vertical,5)
        }
    }

    var body: some View {
        Group {
            if let skill {
                SkillEditor(library:coordinator.skills, store:coordinator.providerStore, initial:skill,
                            close:{ self.skill = nil }, trySkill:trySkill, dictionaryAccess:access(.dictionary)).id(skill.id)
            } else if let selectedTool, let server = PluginKind.builtins.first(where:{ $0.id == selectedTool })
                ?? registry.servers.first(where:{ $0.id == selectedTool }) {
                toolDetail(server).id(server.id)
            } else {
                installedAndDiscover
            }
        }
        .onAppear { if addServer && registry.valid { editing = MCPServer() } }
        .onDisappear { job?.cancel() }
        .sheet(item:$connecting) { MCPTools(server:$0,autoConnect:true) }
        .sheet(item:$setup) { original in
            DesktopSetup(original:original) { server in
                var list = registry.servers
                guard let index = list.firstIndex(of:original) else { return }
                PluginActivity.revoke(original.id)
                list[index] = server
                registry.servers = list
            }
        }
        .sheet(isPresented:$choosing,onDismiss:{ shortcuts = [] }) {
            VStack(alignment:.leading,spacing:12) {
                Text("Apple Shortcuts").interfaceFont(.headline)
                Text("Only the selected shortcut is shared. Review its actions in Shortcuts before enabling it.")
                    .foregroundStyle(.secondary)
                List(shortcuts) { choice in
                    HStack {
                        Text(verbatim:choice.name)
                        Spacer()
                        Button("Add") {
                            registry.servers.append(choice.server)
                            choosing = false
                            discover = false
                        }.disabled(registry.servers.contains(where:{ $0.shortcutID == choice.id }))
                    }
                }.overlay { if shortcuts.isEmpty { Text("No shortcuts found.") } }
                Button("Cancel") { choosing = false }.keyboardShortcut(.cancelAction)
            }.padding(20).frame(width:440,height:390).richerSurface()
        }
        .sheet(isPresented:$importing) {
            PluginImportView(existing:registry.servers) { entries in
                registry.servers += entries
                discover = false
            }
        }
        .sheet(isPresented:$installingSkill) {
            SkillInstaller(library:coordinator.skills) { skill in
                installingSkill = false
                discover = false
                self.skill = skill
            }
        }
        .sheet(item: $editing) { server in
            MCPServerEditor(server: server, existing: registry.servers) { saved in
                var list = registry.servers
                if let i = list.firstIndex(where: { $0.id == server.id }) {
                    PluginActivity.revoke(server.id)
                    list[i] = saved
                    if selectedTool == server.id { selectedTool = saved.id }
                } else { list.append(saved) }
                registry.servers = list
                error = ""
            }
        }
        .sheet(item: $testing) { MCPTools(server: $0) }
        .confirmationDialog("Remove this plugin?", isPresented: Binding(get: { deleting != nil },
            set: { if !$0 { deleting = nil } }), presenting: deleting) { server in
            Button("Remove", role: .destructive) {
                guard !server.hasToken || KeychainStore.shared.delete(account: server.account) else {
                    error = String(localized: "Could not remove the token from Keychain.")
                    return
                }
                PluginActivity.revoke(server.id)
                selectedTool = nil
                registry.servers.removeAll { $0.id == server.id }
                if let kind = server.plugin, kind.isDesktop {
                    let managed = DesktopInstaller(kind:kind)
                    if server.deferredDriver || managed.binary.resolvingSymlinksInPath().path == server.endpoint {
                        Task.detached(priority:.utility) { try? FileManager.default.removeItem(at:managed.root) }
                    }
                }
                if server.plugin == .browser {
                    do { try FileManager.default.removeItem(at: BrowserPackage.binary) }
                    catch CocoaError.fileNoSuchFile {}
                    catch { self.error = error.localizedDescription }
                }
            }
        }
    }

    private var addPlugin: some View {
        Menu {
            Button("Create prompt plugin…") { discover = false; skill = Skill(name:"") }
            Button("Install plugin from URL or file…") { installingSkill = true }
            Divider()
            Button("Add MCP server…") { editing = MCPServer() }.disabled(!registry.valid)
            Button("Import MCP connections…") { importing = true }.disabled(!registry.valid)
        } label: { Label("Add plugin",systemImage:"plus") }.fixedSize().disabled(busy != nil)
    }

    private var skillRows: some View {
        Section("Prompt plugins") {
            ForEach(coordinator.skills.prompts) { item in
                pluginRow(item.displayName,icon:item.symbol,summary:item.summary,enabled:Binding(get:{
                    item.enabled
                },set:{ enabled in
                    var updated = item
                    updated.enabled = enabled
                    coordinator.skills.save(updated)
                })) { skill = item }
            }.onMove(perform:coordinator.skills.movePrompts)
        }
    }

    @Environment(\.openSettings) private var openSettings

    private var nativeRows: some View {
        Section {
            ForEach(PluginKind.builtins) { server in
                if let kind = server.plugin {
                    let dictionary = coordinator.skills.list.first { $0.id == "dictionary" }
                    let entry = kind == .dictionary ? dictionary : nil
                    pluginRow(entry?.displayName ?? kind.title,icon:entry?.symbol ?? kind.icon,enabled:access(kind),native:true,available:entry?.enabled ?? true) {
                        if let entry { skill = entry } else { selectedTool = server.id }
                    }
                }
            }
        } header: { Text("Native tools") }
          footer: { Text("Agent access is separate from your shortcuts. Screenshots, microphone access and sharing captions require confirmation.") }
    }

    private var installedAndDiscover: some View {
        Form {
            HStack {
                Picker("Plugins",selection:$discover) {
                    Text("Installed").tag(false)
                    Text("Discover").tag(true)
                }.pickerStyle(.segmented).labelsHidden().disabled(busy != nil)
                addPlugin
            }
            if !discover { skillRows; nativeRows }
            Section {
                if !registry.valid {
                    Text("Could not read saved connections. Changes are disabled.").foregroundStyle(.red)
                } else if discover {
                    catalog
                    HStack {
                        TextField("HTTPS MCP server URL",text:$address)
                        Button("Install") {
                            do {
                                let server = try PluginImport.remote(address,existing:registry.servers)
                                registry.servers.append(server)
                                address = ""
                                error = ""
                                discover = false
                            } catch { self.error = error.localizedDescription }
                        }.disabled(address.isEmpty || busy != nil)
                    }
                } else if registry.servers.isEmpty {
                    Button("Discover plugins") { discover = true }
                } else {
                    ForEach(registry.servers) { installedRow($0) }
                }
            } header: {
                if !discover { Text("Tools") }
            } footer: {
                Text("Agents choose enabled tools when needed. Check the destination before sharing private information.")
                if !discover && registry.servers.contains(where:{ $0.deferredDriver || $0.plugin == .browser }) {
                    Text("Browser and desktop helpers download on first use if needed. Browser automation requires Google Chrome.")
                }
            }
            if !discover {
                Section {
                    Toggle("Approve for me",isOn:$automaticApprovals).toggleStyle(SettingsSwitch())
                } footer: {
                    if automaticApprovals {
                        VStack(alignment:.leading,spacing:4) {
                            Text("Richer reviews plugin actions with the current model. High-risk or unclear requests need confirmation. Each CLI manages its own tools.")
                            if let provider = coordinator.providerStore.activeProvider, provider.kind.engine == nil, provider.kind.isLLMKind {
                                Text("When a CLI uses a Richer plugin, recent requests and action details go to the default model: \(provider.label) · \(provider.defaultModel).")
                            } else {
                                Text("Without a default model, Richer asks you to approve plugin calls from other agents.")
                            }
                        }
                    } else {
                        Text("Richer asks before each plugin call, including calls from other agents.")
                    }
                }
            }
            if !error.isEmpty { Text(verbatim:error).foregroundStyle(.red).textSelection(.enabled) }
        }.formStyle(.grouped)
    }
}

struct MCPServerEditor: View {
    @State var server: MCPServer
    let existing: [MCPServer]
    let save: (MCPServer) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var secret = ""
    @State private var forget = false
    @State private var error = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("MCP server", systemImage: "server.rack").interfaceFont(.title2).bold()
            Form {
                TextField("Name", text: $server.name)
                Toggle("Always ask before using this connection", isOn:Binding(
                    get:{ server.trustReadOnly == false },set:{ server.trustReadOnly = $0 ? false : nil }))
                Picker("Connection method", selection: $server.local) {
                    Text("Streamable HTTP").tag(false)
                    Text("Local command (stdio)").tag(true)
                }.pickerStyle(.menu)
                if server.local {
                    TextField("Executable", text: $server.endpoint, prompt: Text("/opt/homebrew/bin/node"))
                    VStack(alignment: .leading) {
                        Text("Arguments · one per line").interfaceFont(.caption)
                        TextEditor(text: $server.arguments).font(.system(.body, design: .monospaced)).frame(height: 80)
                    }
                } else {
                    TextField("URL", text: $server.endpoint, prompt: Text("https://example.org/mcp"))
                    if server.oauth != true {
                        SecureField("Bearer token", text: $secret).disabled(forget)
                    }
                    DisclosureGroup("OAuth") {
                        TextField("Client ID (optional)",text:Binding(get:{ server.oauthClientID ?? "" },
                            set:{ server.oauthClientID = $0.isEmpty ? nil : $0 }))
                        Text("For pre-registered public clients, allow http://127.0.0.1:{port}/auth/callback with a dynamic port.")
                            .interfaceFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    }
                    if server.hasToken { Toggle("Remove saved token", isOn: $forget) }
                }
            }
            if server.local {
                Text("Connecting runs this program with your macOS account. Only use trusted executables. Arguments are stored as plain text.")
            } else {
                Text("For browser sign-in, save and choose Tools → Connect. Tokens are stored in Keychain.")
                    .foregroundStyle(.secondary)
            }
            if !error.isEmpty { Text(verbatim: error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { commit() }.keyboardShortcut(.defaultAction)
                    .disabled(server.name.isEmpty || server.endpoint.isEmpty)
            }
        }.padding(22).frame(width: 500).richerSurface()
        .onChange(of: server.local) { server.endpoint = ""; secret = ""; server.arguments = "" }
    }

    private func commit() {
        do {
            var value = server
            value.name = value.name.trimmingCharacters(in: .whitespacesAndNewlines)
            value.endpoint = value.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !existing.contains(where: { $0.id != value.id && $0.name.caseInsensitiveCompare(value.name) == .orderedSame }) else {
                throw TaskIssue(String(localized: "Choose a different server name."))
            }
            let old = existing.first { $0.id == value.id }
            let token = value.local || forget ? "" : secret.trimmingCharacters(in: .whitespacesAndNewlines)
            if value.local { value.oauthClientID = nil }
            value.oauthClientID = value.oauthClientID?.trimmingCharacters(in:.whitespacesAndNewlines)
            let changed = old.map { $0.endpoint != value.endpoint || $0.local != value.local || $0.arguments != value.arguments || $0.oauthClientID != value.oauthClientID } ?? false
            // Bind grants and credentials to this precise endpoint.
            if changed { value.id = UUID() }
            if old?.hasToken == true && (!token.isEmpty || forget) {
                value.credentialRevision = UUID()
            }
            value.hasToken = !value.local && !forget && (!token.isEmpty || (!changed && old?.hasToken == true))
            if changed || !value.hasToken || !token.isEmpty { value.oauth = nil }
            try value.validate()
            if !token.isEmpty {
                guard KeychainStore.shared.save(token, account: value.account) else { throw TaskIssue("Keychain save failed.") }
            }
            if let old, old.hasToken && (changed || !value.hasToken) {
                guard KeychainStore.shared.delete(account: old.account) else {
                    if changed && value.hasToken { _ = KeychainStore.shared.delete(account: value.account) }
                    throw TaskIssue("Keychain delete failed.")
                }
            }
            save(value)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

struct MCPTools: View {
    let autoConnect: Bool
    init(server: MCPServer? = nil, connection: MCPClient? = nil, autoConnect:Bool = false) {
        self.autoConnect = autoConnect
        self.server = server ?? connection?.server
        _client = State(initialValue: connection)
        _tools = State(initialValue: connection?.tools ?? [])
        _name = State(initialValue: connection?.tools.first?.name ?? "")
    }
    var server: MCPServer?
    private var registry = MCPRegistry()
    @Environment(\.dismiss) private var dismiss
    @State private var selected: UUID?
    @State private var client: MCPClient?
    @State private var tools: [MCPTool] = []
    @State private var name = ""
    @State private var args = "{}"
    @State private var result = ""
    @State private var error = ""
    @State private var job: Task<Void, Never>?
    @Environment(\.openSettings) private var openSettings
    @State private var login:MCPOAuth?
    private var servers: [MCPServer] {
        if let server { return registry.servers.filter { $0.id == server.id }.first.map { [$0] } ?? [server] }
        return registry.servers
    }
    private var current: MCPServer? { servers.first { $0.id == selected } ?? servers.first }
    private var tool: MCPTool? { tools.first { $0.name == name } }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Plugin tools", systemImage: "wrench.and.screwdriver").interfaceFont(.title2).bold()
            if let current {
                HStack {
                    Picker("Server", selection: Binding(get: { current.id }, set: { selected = $0 })) {
                        ForEach(servers) { Text(verbatim: $0.displayName).tag($0.id) }
                    }
                    Button(client == nil ? "Connect" : "Reconnect") { connect(current) }
                }.disabled(job != nil)
                if let login {
                    HStack {
                        Button("Sign in with browser…") { signIn(current,login) }
                            .buttonStyle(.borderedProminent).disabled(job != nil)
                        Text(verbatim:login.issuer.host ?? "").lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(.secondary).help(login.issuer.absoluteString)
                    }
                    if let scope = login.scope, !scope.isEmpty {
                        Text(verbatim:scope).interfaceFont(.caption).lineLimit(2).help(scope)
                    }
                }
                Text(verbatim: current.approvalSource).interfaceFont(.caption).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(2)
                if current.local && current.plugin == nil {
                    Text("Connect starts a local program. Check its path and arguments.")
                    ScrollView { Text(verbatim: current.arguments).textSelection(.enabled) }.frame(maxHeight: 52)
                }
                if let tool, let client {
                    Picker("Tool", selection: $name) {
                        ForEach(tools) { Text(verbatim: $0.name).tag($0.name) }
                    }.disabled(job != nil)
                    if result.isEmpty {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(verbatim: tool.hint)
                                Text(verbatim: tool.schema).font(.system(.caption, design: .monospaced))
                            }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                        }.frame(height: 105)
                        HStack {
                            Text("Arguments (JSON)").interfaceFont(.headline)
                            Spacer()
                        }.disabled(job != nil)
                        TextEditor(text: $args).font(.system(.body, design: .monospaced)).frame(height: 95)
                            .disabled(job != nil)
                    } else {
                        ScrollView {
                            Text(verbatim: result).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled).padding(10)
                        }.frame(height: 210).background(.quaternary, in: .rect(cornerRadius: 8))
                    }
                    HStack {
                        if !result.isEmpty { Button("Back") { result = "" } }
                        Spacer()
                        if result.isEmpty {
                            Button("Run tool") {
                                perform {
                                    guard registry.servers.contains(client.server), client.server == current else { throw CancellationError() }
                                    _ = try client.prepareAction(tool.name,MCPClient.arguments(args))
                                    result = try await client.call(tool.name, arguments: args)
                                }
                            }.buttonStyle(.borderedProminent)
                        }
                    }.disabled(job != nil)
                } else if client != nil { Text("No tools available.") }
            } else {
                Button("Add MCP server…") {
                    dismiss()
                    SettingsNavigator.shared.show(.init(pane:.plugins,addServer:true),using:openSettings)
                }
            }
            if !error.isEmpty { Text(verbatim: error).foregroundStyle(.red).lineLimit(3).textSelection(.enabled) }
            HStack {
                if job != nil { ProgressView().controlSize(.small) }
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }.padding(20).frame(width: 540).richerSurface()
        .onAppear { if autoConnect, let current { connect(current) } }
        .onChange(of: current?.id) { reset() }
        .onChange(of: name) { args = "{}"; result = ""; error = "" }
        .onDisappear { reset() }
    }

    private func reset() {
        job?.cancel()
        job = nil
        tools = []; name = ""; result = ""; error = ""; client = nil; login = nil
    }
    private func connect(_ server: MCPServer) {
        reset()
        perform {
            do {
                if autoConnect, server.oauth == true {
                    var probe = server
                    probe.oauth = nil
                    probe.hasToken = false
                    try await load(probe)
                } else { try await load(server) }
            }
            catch let challenge as MCPLoginRequired {
                let flow = try await MCPOAuth.discover(server,challenge:challenge)
                try Task.checkCancellation()
                login = flow
            }
        }
    }

    private func load(_ server:MCPServer) async throws {
        let connection = MCPClient(server)
        let catalog = try await connection.connect()
        try Task.checkCancellation()
        client = connection
        tools = catalog
        name = catalog.first?.name ?? ""
    }

    private func signIn(_ server:MCPServer,_ flow:MCPOAuth) {
        perform {
            let credentials = try await flow.login()
            try Task.checkCancellation()
            guard registry.servers.contains(server) else { throw CancellationError() }
            var saved = server
            saved.credentialRevision = UUID()
            saved.hasToken = true
            saved.oauth = true
            try await MCPTokenStore.shared.save(credentials,server:saved)
            var list = registry.servers
            guard let index = list.firstIndex(of:server) else {
                if server.oauth != true { KeychainStore.shared.delete(account:saved.account) }
                throw CancellationError()
            }
            if server.hasToken && server.oauth != true && !KeychainStore.shared.delete(account:server.account) {
                KeychainStore.shared.delete(account:saved.account)
                throw TaskIssue(String(localized:"Could not remove the token from Keychain."))
            }
            list[index] = saved
            registry.servers = list
            login = nil
            try Task.checkCancellation()
            try await load(saved)
        }
    }
    private func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        error = ""
        job = Task {
            do { try await operation() }
            catch { if !Task.isCancelled { self.error = error.localizedDescription } }
            if !Task.isCancelled { job = nil }
        }
    }

}

private struct DesktopSetup: View {
    let original: MCPServer
    let save: (MCPServer) -> Void
    private var kind: PluginKind { original.plugin! }
    @Environment(\.dismiss) private var dismiss
    @State private var binary: URL?
    @State private var target: URL?
    @State private var blocked: [String] = []
    @State private var error = ""
    @State private var job: Task<Void,Never>?
    @State private var trusted = false

    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Label(kind.title,systemImage:kind.icon).interfaceFont(.title2).bold()
            if kind == .cua {
                if trusted {
                    Label("Accessibility enabled",systemImage:"checkmark.circle")
                } else {
                    Link("Allow Accessibility for Richer…",destination:URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                }
                Text("Apps are selected by name for each task. Blocked apps cannot be controlled through this plugin.")
                Button("Block app…") {
                    if let url = DesktopPlugin.chooseTarget(kind,blocking:true), let id = Bundle(url:url)?.bundleIdentifier,
                       !blocked.contains(id) { blocked.append(id) }
                }
                if !blocked.isEmpty {
                    List(blocked,id:\.self) { id in
                        HStack {
                            Text(verbatim:id).lineLimit(1)
                            Spacer()
                            Button("Unblock") { blocked.removeAll { $0 == id } }
                        }
                    }.frame(height:100)
                }
            } else { Text("Uses the attached project folder. If unclear, Richer asks you to choose one.") }
            DisclosureGroup("Advanced") {
                VStack(alignment:.leading,spacing:10) {
                    HStack {
                        Button(kind == .cua ? "Choose app…" : "Choose project…") {
                            if let url = DesktopPlugin.chooseTarget(kind) { target = url }
                        }
                        if let target {
                            Text(verbatim:target.path).lineLimit(1).truncationMode(.middle)
                            Button("Clear") { self.target = nil }
                        } else { Text("Automatic").foregroundStyle(.secondary) }
                    }
                    HStack {
                        Button("Choose program…") {
                            let panel = NSOpenPanel()
                            panel.resolvesAliases = false
                            if panel.runModal() == .OK { binary = panel.url }
                        }
                        Text(verbatim:binary?.path ?? (original.deferredDriver ? String(localized:"Automatic") : original.endpoint)).lineLimit(1).truncationMode(.middle)
                    }
                    Text("Only choose trusted programs. They run with your macOS user permissions.").interfaceFont(.caption)
                    Link("Official installation guide",destination:kind.documentation)
                }.padding(.top,8)
            }
            if !error.isEmpty { Text(verbatim:error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { job?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    job = Task {
                        defer { job = nil }
                        do {
                            var updated = original
                            if let binary {
                                let linked = try await DesktopPlugin.link(kind,binary:binary,target:target)
                                updated.endpoint = linked.endpoint
                                updated.desktop = linked.desktop
                            }
                            updated.desktop?.scope = try target.map { try DesktopPlugin.scopePath(kind,$0) } ?? ""
                            updated.desktop?.blockedApps = blocked.isEmpty ? nil : blocked
                            try Task.checkCancellation()
                            save(updated)
                            dismiss()
                        } catch { self.error = error.localizedDescription }
                    }
                }.disabled(job != nil).keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width:480).richerSurface().onAppear {
            if let scope = original.desktop?.scope, !scope.isEmpty { target = URL(fileURLWithPath:scope) }
            blocked = original.desktop?.blockedApps ?? []
            trusted = AXIsProcessTrusted()
        }.onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in
            trusted = AXIsProcessTrusted()
        }.onDisappear { job?.cancel() }
    }
}

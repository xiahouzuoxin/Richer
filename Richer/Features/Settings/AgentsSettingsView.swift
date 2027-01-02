import SwiftUI

enum AgentEngine: String, Codable, CaseIterable, Identifiable {
    case richer, codex, claudeCode, openCode
    var id: String { rawValue }
    var local: LocalAgent? {
        switch self {
        case .richer: nil
        case .codex: .codex
        case .claudeCode: .claude
        case .openCode: .opencode
        }
    }
    var title: String { local?.rawValue ?? "Richer" }
    func configuration(model:String) -> ProviderConfig? {
        let kind: ProviderKind
        let id: UUID
        switch self {
        case .richer: return nil
        case .codex: return .codex(model)
        case .claudeCode:
            kind = .claudeCode
            id = UUID(uuidString:"9B510F62-37A3-47F2-83BD-05398123F104")!
        case .openCode:
            kind = .openCode
            id = UUID(uuidString:"AD79B098-1F0E-48DB-9187-4043B83E42F4")!
        }
        return ProviderConfig(id:id,kind:kind,label:title,baseURL:rawValue + "://local",
                              defaultModel:model,keychainKeyId:nil)
    }
}

extension ProviderKind {
    var engine: AgentEngine? {
        switch self {
        case .codex: .codex
        case .claudeCode: .claudeCode
        case .openCode: .openCode
        default: nil
        }
    }
}

/// Recognition is passive. A file name is not permission to execute a new runtime.
enum LocalAgent: String, CaseIterable, Identifiable {
    case codex = "Codex", claude = "Claude Code", opencode = "OpenCode"
    case deepseek = "DeepSeek", qwen = "Qwen Code", zhipu = "ZCode"
    var id: Self { self }
    var commands: [String] {
        switch self {
        case .codex: ["codex"]
        case .claude: ["claude"]
        case .opencode: ["opencode"]
        case .deepseek: ["deepseek","deepseek-cli","deepseek-code","deepseek-agent","deepseek-tui"]
        case .qwen: ["qwen","qwen-code"]
        case .zhipu: ["zcode","zhipu","zhipu-code","glm-code","glm-cli","zai-cli"]
        }
    }
    var apps: [String] {
        switch self {
        case .codex: ["Codex"]
        case .claude: ["Claude Code"]
        case .opencode: ["OpenCode"]
        case .deepseek: ["DeepSeek Code","DeepSeek Agent","DeepSeek"]
        case .qwen: ["Qwen Code"]
        case .zhipu: ["ZCode","Zhipu Code"]
        }
    }

    static func searchPaths(home: String = NSHomeDirectory(),
                            path: String = ProcessInfo.processInfo.environment["PATH"] ?? "") -> [String] {
        var dirs = [home + "/.local/bin","/opt/homebrew/bin","/usr/local/bin",
                    "/Applications/Codex.app/Contents/Resources"]
        dirs += [".opencode/bin",".claude/bin",".npm-global/bin",".bun/bin",".volta/bin",
                 ".local/share/pnpm","Library/pnpm",".qwen/bin",".zcode/bin",".deepseek/bin",
                 ".asdf/shims",".local/share/mise/shims","bin"].map { home + "/" + $0 }
        dirs += path.split(separator:":").filter { $0.hasPrefix("/") }.map(String.init)
        let root = home + "/.nvm/versions/node"
        let versions = (try? FileManager.default.contentsOfDirectory(atPath:root)) ?? []
        dirs += versions.filter { $0.hasPrefix("v") }.sorted { $0.localizedStandardCompare($1) == .orderedDescending }
            .map { root + "/" + $0 + "/bin" }
        var seen = Set<String>()
        return dirs.filter { seen.insert($0).inserted }
    }

    func find(in bins:[String], apps roots:[String]) -> URL? {
        let fm = FileManager.default
        for bin in bins {
            for command in commands {
                let path = bin + "/" + command
                var directory: ObjCBool = false
                if fm.fileExists(atPath:path,isDirectory:&directory), !directory.boolValue,
                   fm.isExecutableFile(atPath:path) { return URL(fileURLWithPath:path) }
            }
        }
        for root in roots {
            for name in apps {
                let url = URL(fileURLWithPath:root).appendingPathComponent(name + ".app")
                if let exe = Bundle(url:url)?.executableURL, fm.isExecutableFile(atPath:exe.path) { return url }
            }
        }
        return nil
    }

    static func scan() async -> [LocalAgent:URL] {
        let bins = searchPaths()
        let roots = ["/Applications", NSHomeDirectory() + "/Applications"]
        var result = [LocalAgent:URL]()
        for agent in allCases {
            if Task.isCancelled { return [:] }
            result[agent] = agent.find(in:bins,apps:roots)
        }
        return result
    }
}

/// Native symbols keep the menu small and distinguish CLI runtimes without loading vendor apps.
struct AgentIcon: View {
    let engine:AgentEngine
    var size:CGFloat = 32
    private var glyph:(String, Color) {
        switch engine {
        case .richer: ("sparkles",.purple)
        case .codex: ("chevron.left.forwardslash.chevron.right",.blue)
        case .claudeCode: ("sun.max.fill",Color(red:0.85,green:0.38,blue:0.22))
        case .openCode: ("terminal.fill",.indigo)
        }
    }
    var body: some View {
        Group {
            if engine == .richer {
                Image(nsImage:NSApp.applicationIconImage).resizable()
            } else {
                RoundedRectangle(cornerRadius:size * 0.24,style:.continuous)
                    .fill(glyph.1.gradient)
                    .overlay {
                        Image(systemName:glyph.0).font(.system(size:size * 0.52,weight:.semibold))
                            .foregroundStyle(.white)
                    }
            }
        }.frame(width:size,height:size).accessibilityHidden(true)
    }
}

struct AgentsSettingsView: View {
    @Bindable var store: ProviderStore
    @State private var selected: AgentEngine?
    @State private var detected: [LocalAgent:URL] = [:]
    @State private var revision = 0

    init(store:ProviderStore, initial:AgentEngine? = nil) {
        self.store = store
        _selected = State(initialValue:initial)
    }

    var body: some View {
        Group {
            if let selected {
                AgentSettingsDetail(engine:selected, store:store, url:selected.local.flatMap { detected[$0] }) {
                    self.selected = nil
                }
            } else {
                agents
            }
        }
            .task(id:revision) {
                let found = await LocalAgent.scan()
                if !Task.isCancelled { detected = found }
            }
            .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in revision += 1 }
    }

    private var agents: some View {
        Form {
            Section {
                ForEach(AgentEngine.allCases) { engine in
                    let url = engine.local.flatMap { detected[$0] }
                    let available = engine == .richer || (url != nil && url?.pathExtension != "app")
                    HStack(spacing:12) {
                        Button { store.defaultAgent = engine } label: {
                            Image(systemName:engine == store.defaultAgent ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(engine == store.defaultAgent ? Color.accentColor : Color.secondary)
                                .interfaceFont(.title3).frame(width:26,height:32).contentShape(Rectangle())
                        }.buttonStyle(.plain).help("Use as default")
                            .accessibilityLabel(Text("Use as default") + Text(verbatim:" · " + engine.title))
                            .accessibilityAddTraits(engine == store.defaultAgent ? .isSelected : [])
                        Button { selected = engine } label: {
                            HStack(spacing:12) {
                                AgentIcon(engine:engine)
                                VStack(alignment:.leading,spacing:3) {
                                    Text(verbatim:engine.title).interfaceFont(.headline).foregroundStyle(.primary)
                                    if engine == .richer { Text("Default model and response style") }
                                    else if let url {
                                        Text("Automatically detected").help(url.path)
                                        if !available { Text("CLI unavailable") }
                                    } else { Text("Not installed") }
                                }.interfaceFont(.callout).foregroundStyle(.secondary)
                                Spacer()
                                if available { Image(systemName:"chevron.right").foregroundStyle(.secondary) }
                            }.padding(.vertical,3).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }.disabled(!available)
                }
            } header: { Text("Default agent") } footer: {
                Text("Select a circle to set the default for new chats. Click an agent to view its settings.")
            }
            let others = LocalAgent.allCases.filter { !AgentEngine.allCases.compactMap(\.local).contains($0) && detected[$0] != nil }
            if !others.isEmpty {
                Section {
                    ForEach(others) { agent in
                        HStack(spacing:12) {
                            Image(systemName:"terminal").foregroundStyle(.secondary).frame(width:34)
                            Text(verbatim:String(localized:String.LocalizationValue(agent.rawValue))).fontWeight(.medium)
                            Spacer()
                            Text("Automatically detected").foregroundStyle(.secondary)
                        }.help(detected[agent]?.path ?? "")
                    }
                } header: { Text("Other local agents") } footer: {
                    Text("These agents are installed but cannot run tasks in Richer yet.")
                }
            }
        }.formStyle(.grouped)
    }
}

struct AgentSettingsDetail: View {
    let engine: AgentEngine
    @Bindable var store: ProviderStore
    let url: URL?
    let back: () -> Void
    @State private var model = ""
    @AppStorage(InputViewModel.responseStyleKey) private var responseStyle = ""

    var body: some View {
        VStack(spacing:0) {
            HStack {
                Button(action:back) { Label("Agents",systemImage:"chevron.left") }
                Spacer()
            }.buttonStyle(.borderless).padding(.horizontal,18).frame(height:42)
            Divider()
            Form {
                Section {
                    HStack(spacing:12) {
                        AgentIcon(engine:engine)
                        VStack(alignment:.leading,spacing:3) {
                            Text(verbatim:engine.title).interfaceFont(.headline)
                            if engine == .richer { Text("Built in").foregroundStyle(.secondary) }
                            else if let url { Text(verbatim:url.path).interfaceFont(.caption).textSelection(.enabled) }
                            else { Text("CLI unavailable").foregroundStyle(.secondary) }
                        }
                        Spacer()
                        if engine == store.defaultAgent {
                            Label("Default agent",systemImage:"checkmark.circle.fill").foregroundStyle(.secondary)
                        } else {
                            Button("Use as default") { store.defaultAgent = engine }
                                .disabled(engine != .richer && (url == nil || url?.pathExtension == "app"))
                        }
                    }.padding(.vertical,4)
                }
                if engine == .richer {
                    RicherModelSettings(store:store)
                    Section {
                        TextEditor(text:$responseStyle)
                            .interfaceFont(.body).frame(height:138)
                            .scrollContentBackground(.hidden)
                            .padding(6)
                            .background(Color(nsColor:.textBackgroundColor),in:.rect(cornerRadius:7))
                            .overlay {
                                RoundedRectangle(cornerRadius:7).strokeBorder(.quaternary).allowsHitTesting(false)
                            }
                            .accessibilityLabel("Response style")
                            .onChange(of:responseStyle) { _, value in
                                if value.count > InputViewModel.responseStyleLimit {
                                    responseStyle = String(value.prefix(InputViewModel.responseStyleLimit))
                                }
                            }
                    } header: {
                        HStack {
                            Text("Response style")
                            Spacer()
                            Text(verbatim:"\(responseStyle.count)/\(InputViewModel.responseStyleLimit)")
                                .interfaceFont(.caption).monospacedDigit().foregroundStyle(.secondary)
                        }
                    } footer: {
                        VStack(alignment:.leading,spacing:4) {
                            Text("For example, keep it short and use diagrams for workflows.")
                            Text("Leave blank to let Richer choose. Specific requests and plugin formats take priority.")
                        }
                    }
                } else {
                    Section {
                        LabeledContent("Default model") {
                            TextField("CLI default",text:$model)
                                .textFieldStyle(.roundedBorder)
                                .frame(maxWidth:260)
                                .accessibilityLabel("Model ID")
                                .onAppear { model = store.configuration(engine)?.defaultModel ?? "" }
                                .onChange(of:model) { _, value in
                                    let id = value.trimmingCharacters(in:.whitespacesAndNewlines)
                                    if id != store.configuration(engine)?.defaultModel {
                                        store.setDefaultModel(id,for:engine)
                                    }
                                }
                            Button("CLI default") { model = "" }.disabled(model.isEmpty)
                        }
                    } footer: {
                        Text("Enter a model ID for new chats or leave it blank to use the CLI default.")
                    }
                }
            }.formStyle(.grouped)
        }
    }
}

private struct RicherModelSettings: View {
    let store: ProviderStore
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Section {
            if let current = store.activeProvider {
                Picker("Provider",selection:Binding(get:{ current.id },set:store.setActive)) {
                    ForEach(store.providers.filter { $0.kind.isRicherConnection }) { config in
                        Text(verbatim:config.label).tag(config.id)
                    }
                }
                if current.directDeepSeek {
                    Picker("Default model",selection:Binding(get:{ current.defaultModel },
                        set:{ store.setRicherModel($0,connection:current.id) })) {
                        ForEach(current.modelChoices,id:\.self) { Text(verbatim:$0).tag($0) }
                    }
                } else {
                    RicherModelField(config:current,store:store).id(current.id)
                }
                if !current.effortOptions.isEmpty {
                    if current.directDeepSeek {
                        Toggle("Thinking mode", isOn: Binding(get: { current.effort != .off }, set: { enabled in
                            let previous = current.modelEfforts?[current.defaultModel].flatMap(ReasoningEffort.init(rawValue:))
                            store.setEffort(enabled ? (previous ?? .automatic) : .off, for: current)
                        }))
                    }
                    if current.effort != .off {
                        Picker("Reasoning effort", selection: Binding(get: { current.effort },
                            set: { store.setEffort($0, for: current) })) {
                            ForEach(current.effortOptions.filter { $0 != .off }, id: \.self) { level in
                                Text(level.title).tag(level)
                            }
                        }.help("Saved separately for each model. Higher effort may use more time and tokens.")
                    }
                }
            } else {
                Button("Add provider…") {
                    SettingsNavigator.shared.show(.init(pane:.providers),using:openSettings)
                }
            }
        } footer: {
            Text("Used for Richer tasks and plugin reviews unless a task specifies another model.")
        }
    }
}

private struct RicherModelField: View {
    let config: ProviderConfig
    let store: ProviderStore
    @State private var value:String
    @FocusState private var editing:Bool

    init(config:ProviderConfig,store:ProviderStore) {
        self.config = config
        self.store = store
        _value = State(initialValue:config.defaultModel)
    }

    private func save() {
        let id = value.trimmingCharacters(in:.whitespacesAndNewlines)
        if id.isEmpty { value = config.defaultModel; return }
        value = id
        store.setRicherModel(id,connection:config.id)
    }

    var body: some View {
        LabeledContent("Default model") {
            HStack(spacing:6) {
                TextField("Model ID",text:$value).labelsHidden().textFieldStyle(.plain)
                    .lineLimit(1).multilineTextAlignment(.trailing).focused($editing)
                    .accessibilityLabel("Default model")
                    .onSubmit(save)
                    .onChange(of:editing) { _, focused in if !focused { save() } }
                    .onDisappear { if editing { save() } }
                    .onChange(of:config.defaultModel) { _, new in if !editing { value = new } }
                Menu {
                    ForEach(config.modelChoices,id:\.self) { model in
                        Button { value = model; save() } label: {
                            if model == config.defaultModel { Label(model,systemImage:"checkmark") }
                            else { Text(verbatim:model) }
                        }
                    }
                    Divider()
                    Button("Enter model ID…") { editing = true }
                } label: {
                    Image(systemName:"chevron.down").font(.caption.bold()).frame(width:20,height:20)
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel("Choose model").help("Choose model")
            }.frame(maxWidth:.infinity,alignment:.trailing)
        }
    }
}

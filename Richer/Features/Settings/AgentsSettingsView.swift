import SwiftUI

enum AgentEngine: String, CaseIterable, Identifiable {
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
    @State private var detected: [LocalAgent:URL] = [:]
    @State private var revision = 0

    var body: some View {
        Form {
            Section {
                ForEach(AgentEngine.allCases) { engine in
                    let url = engine.local.flatMap { detected[$0] }
                    let available = engine == .richer || (url != nil && url?.pathExtension != "app")
                    Button { store.defaultAgent = engine } label: {
                        HStack(spacing:12) {
                            AgentIcon(engine:engine)
                            VStack(alignment:.leading,spacing:3) {
                                Text(verbatim:engine.title).font(.headline).foregroundStyle(.primary)
                                if engine == .richer { Text("Built in") }
                                else if let url {
                                    Text("Automatically detected").help(url.path)
                                    if !available { Text("CLI unavailable") }
                                } else { Text("Not installed") }
                            }.font(.callout).foregroundStyle(.secondary)
                            Spacer()
                            if engine == store.defaultAgent {
                                Image(systemName:"checkmark.circle.fill").foregroundStyle(.tint).font(.title3)
                            } else { Image(systemName:"circle").foregroundStyle(.tertiary).font(.title3) }
                        }.padding(.vertical,3).contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(!available)
                        .accessibilityAddTraits(engine == store.defaultAgent ? .isSelected : [])
                }
            } header: { Text("Default agent") } footer: {
                Text("New chats start with this agent. You can switch agents or models beside the message box.")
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
        }.formStyle(.grouped).tint(.blue)
            .task(id:revision) {
                let found = await LocalAgent.scan()
                if !Task.isCancelled { detected = found }
            }
            .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in revision += 1 }
    }
}

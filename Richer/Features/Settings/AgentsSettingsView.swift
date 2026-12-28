import SwiftUI

struct AgentsSettingsView: View {
    @Bindable var store: ProviderStore
    @State var catalog: CodexCatalog?
    @State private var error = ""
    @State private var refresh = 0
    @State private var query = ""
    private var login: String {
        switch catalog?.login {
        case "chatgpt": return "ChatGPT"
        case "apiKey": return "API key"
        case "", nil: return String(localized:"Not signed in")
        default: return catalog?.login ?? ""
        }
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing:12) {
                    Image(systemName:"terminal.fill").font(.system(size:26)).foregroundStyle(.tint)
                    VStack(alignment:.leading, spacing:3) {
                        Text("Codex CLI").font(.headline)
                        if let url = CodexServer.executable {
                            Text(verbatim: (url.path as NSString).abbreviatingWithTildeInPath)
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                .truncationMode(.middle).textSelection(.enabled)
                        }
                    }
                    Spacer()
                    if catalog != nil {
                        Label(login, systemImage:catalog?.login.isEmpty == false ? "checkmark.circle.fill" : "person.crop.circle")
                            .foregroundStyle(catalog?.login.isEmpty == false ? Color.green : Color.secondary)
                    } else if error.isEmpty { ProgressView().controlSize(.small) }
                    Button {
                        catalog = nil
                        error = ""
                        refresh += 1
                    } label: { Image(systemName:"arrow.clockwise") }
                    .help("Refresh").accessibilityLabel("Refresh")
                }
                if !error.isEmpty { Text(error).foregroundStyle(.orange).textSelection(.enabled) }
                else if catalog?.login.isEmpty == true {
                    Text("Install Codex CLI and run codex login.").textSelection(.enabled)
                }
                Toggle("Use Codex for new tasks", isOn:$store.useCodex)
                    .disabled(!store.useCodex && CodexServer.executable == nil)
                Picker("Default model", selection:$store.codexDefaultModel) {
                    Text("CLI default").tag("")
                    if !store.codexDefaultModel.isEmpty && !(catalog?.models.contains(store.codexDefaultModel) ?? false) {
                        Text(verbatim:store.codexDefaultModel).tag(store.codexDefaultModel)
                    }
                    ForEach(catalog?.models ?? [],id:\.self) { Text(verbatim:$0).tag($0) }
                }
            } header: {
                Text("Local CLI")
            } footer: {
                Text("New tasks start read-only. To allow edits, attach a folder and open Codex settings in the input window.")
            }
            if let catalog {
                Section("Codex tools") {
                    DisclosureGroup {
                        TextField("Search Codex skills", text:$query)
                        ForEach(catalog.skills.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }) { skill in
                            Label(skill.name, systemImage:"sparkles").help(skill.path)
                        }
                    } label: {
                        LabeledContent("Skills", value:String(catalog.skills.count))
                    }
                    DisclosureGroup {
                        ForEach(catalog.servers, id:\.self) { server in
                            Label(server, systemImage:"wrench.and.screwdriver")
                        }
                    } label: {
                        LabeledContent("MCP", value:String(catalog.servers.count))
                    }
                    Text("Codex uses its own login, tools and permissions. Read-only limits local writes, not reads or MCP actions.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false, vertical:true)
                }
            }
            Section("History") {
                Text("Codex keeps separate thread history. Removing a conversation from Richer does not delete it from Codex. Attachment tasks use temporary threads.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false, vertical:true)
            }
        }
        .formStyle(.grouped).toggleStyle(SettingsSwitch()).tint(.blue)
        .task(id:refresh) {
            guard catalog == nil else { return }
            do {
                let value = try await CodexCatalog.load(directory:CodexServer.workspace)
                if !Task.isCancelled { catalog = value }
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}

import SwiftUI

struct AgentsSettingsView: View {
    @Environment(Coordinator.self) private var coordinator
    @State private var selected: UUID?
    @State private var removing = false
    private var store: AgentStore { coordinator.agentStore }
    private var providers: [ProviderConfig] { coordinator.providerStore.providers }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                List(selection: $selected) {
                    ForEach(store.agents) { agent in
                        HStack {
                            Image(systemName: agent.automatic ? "sparkles" : agent.action.symbol).frame(width: 20)
                            VStack(alignment: .leading) {
                                Text(agent.title(coordinator.skills.list)).lineLimit(1)
                                Text(providers.first { $0.id == agent.providerID }?.label ?? "—")
                                    .font(.caption).opacity(0.78).lineLimit(1)
                            }
                            Spacer()
                            if agent.included { Image(systemName: "rectangle.split.2x1").help("Include in Compare") }
                        }.opacity(agent.enabled ? 1 : 0.5).padding(.vertical, 3)
                            .settingsSelection(selected == agent.id).tag(agent.id)
                    }.onMove(perform: store.move)
                }.listStyle(.inset).scrollContentBackground(.hidden)
                Divider()
                HStack {
                    Button { add() } label: { Image(systemName: "plus") }.disabled(providers.isEmpty)
                    Button { removing = true } label: { Image(systemName: "minus") }.disabled(selected == nil)
                    Spacer()
                    Button("Suggested") { store.addSuggestedDefaults(from: providers); selected = selected ?? store.agents.first?.id }
                        .disabled(providers.isEmpty)
                }.buttonStyle(.borderless).padding(.horizontal, 12).frame(height: 52)
            }.frame(width: 194)
            Divider()
            if let agent = store.agents.first(where: { $0.id == selected }) {
                AgentEditor(draft: agent).id(agent.id)
            } else {
                ContentUnavailableView("Agents", systemImage: "person.2", description:
                    providers.isEmpty ? Text("Add a provider in the Providers tab first.") : Text("Use + to create an agent or choose Suggested."))
            }
        }.onAppear { selected = selected ?? store.agents.first?.id }
        .confirmationDialog("Delete agent?", isPresented: $removing) {
            Button("Delete", role: .destructive) {
                if let selected { store.remove(selected) }
                selected = store.agents.first?.id
            }
        }
    }

    private func add() {
        guard let provider = providers.first(where: { $0.kind.isLLMKind }) ?? providers.first else { return }
        var profile = AgentProfile(providerID: provider.id, action: provider.kind.isLLMKind ? .skill("free") : .dictionary)
        profile.name = String(localized: "Agent") + " \(store.agents.count + 1)"
        profile.included = false
        store.add(profile)
        selected = profile.id
    }
}

private struct AgentEditor: View {
    @Environment(Coordinator.self) private var coordinator
    @State var draft: AgentProfile
    @AppStorage(MCPServer.key) private var data = Data()
    private var servers: [MCPServer] { (try? JSONDecoder().decode([MCPServer].self, from: data)) ?? [] }
    private var staleServers: Set<UUID> { draft.servers.subtracting(servers.map(\.id)) }
    private var skills: [Skill] { coordinator.skills.list.filter(\.enabled) }
    private var available: [Skill] { skills.filter { $0.id != "dictionary" } }
    private var providers: [ProviderConfig] { coordinator.providerStore.providers.filter { draft.action.compatibleProviderKinds($0.kind) } }
    private var provider: ProviderConfig? { providers.first { $0.id == draft.providerID } }
    private var selection: Binding<String> {
        Binding(get: { draft.action.skillID }, set: { id in
            switch id {
            case "translate": draft.action = .translate
            case "reply": draft.action = .reply
            case "dictionary": draft.action = .dictionary
            case "refine": draft.action = .refine(.polish)
            default: draft.action = .skill(id)
            }
            if provider == nil, let first = providers.first { draft.providerID = first.id; draft.model = "" }
        })
    }
    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Agent") {
                    TextField("Name", text: $draft.name, prompt: Text(draft.title(skills)))
                    Toggle("Enabled", isOn: $draft.enabled)
                    Toggle("Include in Compare", isOn: $draft.included)
                    ShortcutRecorder(name: draft.choice(skills).shortcut, label: "Shortcut", library: coordinator.skills,
                                     agents: coordinator.agentStore)
                }
                Section("Skills") {
                    Picker("Skill", selection: selection) {
                        Text("Automatic").tag("free")
                        ForEach(skills) { Text($0.displayName).tag($0.id) }
                        if !draft.automatic && !skills.contains(where: { $0.id == draft.action.skillID }) {
                            Text("Unavailable").tag(draft.action.skillID)
                        }
                    }
                    if draft.automatic {
                        Toggle("All compatible skills", isOn: Binding(get: { draft.skillIDs == nil }, set: {
                            draft.skillIDs = $0 ? nil : Set(available.map(\.id))
                        }))
                        if draft.skillIDs != nil {
                            ForEach(available) { skill in
                                Toggle(skill.displayName, isOn: Binding(get: { draft.skillIDs?.contains(skill.id) == true }, set: {
                                    if $0 { draft.skillIDs?.insert(skill.id) } else { draft.skillIDs?.remove(skill.id) }
                                }))
                            }
                        }
                        Text("The model selects a compatible skill or answers directly. Routing may use an extra request.").font(.caption).foregroundStyle(.secondary)
                    } else if case .refine(let options) = draft.action {
                        RefineOptionsView(options: Binding(get: { options }, set: { draft.action = .refine($0) }))
                    }
                }
                Section("Provider") {
                    Picker("Provider", selection: $draft.providerID) {
                        if provider == nil { Text("Unavailable").tag(draft.providerID) }
                        ForEach(providers) { Text($0.label).tag($0.id) }
                    }.onChange(of: draft.providerID) { draft.model = "" }
                    if let provider, provider.kind.isLLMKind {
                        HStack {
                            TextField("Model ID", text: $draft.model, prompt: Text(provider.defaultModel))
                            Menu {
                                Button("Default") { draft.model = "" }
                                ForEach(provider.modelChoices, id: \.self) { model in
                                    Button(model) { draft.model = model }
                                }
                            } label: { Image(systemName: "chevron.down.circle") }.menuIndicator(.hidden).fixedSize().help("Model ID")
                        }
                    }
                }
                if draft.action != .dictionary {
                    Section("MCP") {
                        if !staleServers.isEmpty {
                            Button("Remove unavailable servers") {
                                draft.autoRead.subtract(staleServers)
                                draft.servers.subtract(staleServers)
                            }
                        }
                        if servers.isEmpty { Text("Add a server in Settings → MCP.").foregroundStyle(.secondary) }
                        ForEach(servers) { server in
                            Toggle(server.name, isOn: Binding(get: { draft.servers.contains(server.id) }, set: {
                                if $0 { draft.servers.insert(server.id) }
                                else { draft.servers.remove(server.id); draft.autoRead.remove(server.id) }
                            }))
                            if draft.servers.contains(server.id) {
                                Text(verbatim: server.endpoint).font(.caption).textSelection(.enabled)
                                Toggle("Trust read-only tools", isOn: Binding(get: { draft.autoRead.contains(server.id) }, set: {
                                    if $0 { draft.autoRead.insert(server.id) } else { draft.autoRead.remove(server.id) }
                                }))
                            }
                        }
                        Text("Enabled servers connect when you run this agent. Local programs start then. Trusted tools marked read-only can receive arguments without prompting. Other calls require approval.").font(.caption).foregroundStyle(.secondary)
                    }
                    Section("Computer Use") {
                        Text("Choose one running app from the input window’s More menu for this task. Each change requires approval.").foregroundStyle(.secondary)
                    }
                }
            }.formStyle(.grouped).toggleStyle(SettingsSwitch())
            Divider()
            HStack {
                Spacer()
                Button("Save") {
                    draft.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    draft.model = draft.model.trimmingCharacters(in: .whitespacesAndNewlines)
                    coordinator.agentStore.update(draft)
                }.disabled(provider == nil || (!draft.automatic && !skills.contains(where: { $0.id == draft.action.skillID }))
                           || coordinator.agentStore.agents.contains(draft)).buttonStyle(.borderedProminent)
            }.padding(.horizontal, 12).frame(height: 52)
        }
    }
}

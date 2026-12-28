import SwiftUI

struct ComparisonSettingsView: View {
    let store: ComparisonStore
    let library: SkillLibrary
    let providerStore: ProviderStore
    @State private var selected: UUID?
    @State private var removing = false
    private var providers: [ProviderConfig] { providerStore.providers }

    var back: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if let back { Button(action:back) { Label("Skills",systemImage:"chevron.left") }.buttonStyle(.plain) }
                Label("Compare", systemImage: "rectangle.split.2x1").font(.headline)
                Spacer()
                if back == nil { Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) }
            }.padding(12)
            Divider()
            editor
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
    }

    private var editor: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                List(selection: $selected) {
                    ForEach(store.items) { item in
                        HStack {
                            Image(systemName: item.automatic ? "sparkles" : item.action.symbol).frame(width: 20)
                            VStack(alignment: .leading) {
                                Text(item.title(library.list)).lineLimit(1)
                                Text(providers.first { $0.id == item.providerID }?.label ?? "—")
                                    .font(.caption).opacity(0.78).lineLimit(1)
                            }
                            Spacer()
                            if item.included { Image(systemName: "rectangle.split.2x1").help("Include in Compare") }
                        }.opacity(item.enabled ? 1 : 0.5).padding(.vertical, 3)
                            .settingsSelection(selected == item.id).tag(item.id)
                    }.onMove(perform: store.move)
                }.listStyle(.inset).scrollContentBackground(.hidden)
                Divider()
                HStack {
                    Button { add() } label: { Image(systemName: "plus") }.disabled(providers.isEmpty)
                    Button { removing = true } label: { Image(systemName: "minus") }.disabled(selected == nil)
                    Spacer()
                    Button("Suggested") { store.addSuggestedDefaults(from: providers); selected = selected ?? store.items.first?.id }
                        .disabled(providers.isEmpty)
                }.buttonStyle(.borderless).padding(.horizontal, 12).frame(height: 52)
            }.frame(width: 194)
            Divider()
            if let item = store.items.first(where: { $0.id == selected }) {
                ComparisonEditor(store: store, library: library, providerStore: providerStore, draft: item).id(item.id)
            } else {
                ContentUnavailableView("Compare", systemImage: "rectangle.split.2x1", description:
                    providers.isEmpty ? Text("Add a provider in the Providers tab first.") : Text("Add a skill and model to compare."))
            }
        }.onAppear { selected = selected ?? store.items.first?.id }
        .confirmationDialog("Delete comparison item?", isPresented: $removing) {
            Button("Delete", role: .destructive) {
                if let selected { store.remove(selected) }
                selected = store.items.first?.id
            }
        }
    }

    private func add() {
        guard let provider = providers.first(where: { $0.kind.isLLMKind }) ?? providers.first else { return }
        let profile = ComparisonItem(providerID: provider.id, action: provider.kind.isLLMKind ? .skill("free") : .dictionary)
        store.add(profile)
        selected = profile.id
    }
}

private struct ComparisonEditor: View {
    let store: ComparisonStore
    let library: SkillLibrary
    let providerStore: ProviderStore
    @State var draft: ComparisonItem
    private var skills: [Skill] { library.list.filter(\.enabled) }
    private var available: [Skill] { skills.filter { $0.id != "dictionary" } }
    private var providers: [ProviderConfig] { providerStore.providers.filter { draft.action.compatibleProviderKinds($0.kind) } }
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
                Section("Comparison item") {
                    TextField("Name", text: $draft.name, prompt: Text(draft.title(skills)))
                    Toggle("Enabled", isOn: $draft.enabled)
                    Toggle("Include in Compare", isOn: $draft.included)
                    ShortcutRecorder(name: draft.choice(skills).shortcut, label: "Shortcut", library: library,
                                     items: store)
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
            }.formStyle(.grouped).toggleStyle(SettingsSwitch())
            Divider()
            HStack {
                Spacer()
                Button("Save") {
                    draft.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    draft.model = draft.model.trimmingCharacters(in: .whitespacesAndNewlines)
                    store.update(draft)
                }.disabled(provider == nil || (!draft.automatic && !skills.contains(where: { $0.id == draft.action.skillID }))
                           || store.items.contains(draft)).buttonStyle(.borderedProminent)
            }.padding(.horizontal, 12).frame(height: 52)
        }
    }
}

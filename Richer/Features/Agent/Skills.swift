import KeyboardShortcuts
import SwiftUI

struct Skill: Codable, Identifiable, Equatable {
    var id = UUID().uuidString
    var name: String
    var instruction = ""
    var enabled = true
    var direct = false
    var providerID: UUID?
    var minItems = 1
    var types: Set<String> = ["Text", "PDF", "Image"]
    var format = "Automatic"
    var symbol = "sparkles"
    var primaryTarget: String?
    var secondaryTarget: String?
    var adjustments: [String: String]?
    var summary: String?
    var origin: String?
    var compatibility: String?

    func adjustment(_ component: RefinePromptComponent) -> String {
        adjustments?[component.rawValue] ?? DefaultPrompts.refineInstruction(for: component)
    }

    var shortcut: KeyboardShortcuts.Name {
        switch id {
        case "translate": .selectionTranslate
        case "refine": .selectionRefine
        case "reply": .selectionReply
        case "dictionary": .selectionDictionary
        default: .init("skill." + id)
        }
    }
    var displayName: String {
        if Self.defaults.contains(where: { $0.id == id && $0.name == name }) || id == "free"
            || id == "compare-output" || id == "auto-skill"
        {
            return String(localized: String.LocalizationValue(name))
        }
        return name
    }
    var builtin: Bool { Self.defaults.contains { $0.id == id } }
    var writing: Bool { ["translate", "refine", "reply"].contains(id) }
    // Built-in writing prompts operate on supplied content. Edited workflows
    // can still ask for external context, as can skills that need a folder.
    var usesStandardWritingPrompt: Bool {
        writing && Self.defaults.first(where: { $0.id == id })?.instruction == instruction
    }

    var normalizedInputs: Skill {
        guard writing else { return self }
        var value = self
        value.types = ["Text","Image","PDF"]
        value.minItems = 1
        return value
    }
    static let defaults = [
        Skill(
            id: "translate", name: "Translate",
            instruction:
                "Translate the supplied content into {{targetLanguage}}. Preserve meaning, tone and formatting. Return only the translation.",
            direct: true, symbol: "globe"),
        Skill(
            id: "refine", name: "Refine",
            instruction: DefaultPrompts.refineInstruction(for: .polish)
                + " Preserve the original language, meaning and formatting. Return only the edited text.",
            direct: true, symbol: "wand.and.stars"),
        Skill(
            id: "reply", name: "Reply",
            instruction: ReplyPrompts.defaultInstruction + "\n" + ReplyPrompts.guardrails, direct: true,
            symbol: "arrowshape.turn.up.left"),
        Skill(id: "dictionary", name: "Dictionary", direct: true, types: ["Text"], symbol: "book"),
    ]
    // Old customized copies remain editable, but these are no longer installed.
    static let retired = [
        Skill(
            id: "summary", name: "Summarize",
            instruction: "Summarize the key points and action items with sources.",
            symbol: "list.bullet"),
        Skill(
            id: "compare", name: "Compare documents",
            instruction:
                "Compare dates, owners and deliverables. Cite each difference. Mark missing evidence.",
            minItems: 2, format: "Table", symbol: "doc.on.doc"),
    ]
    static let free = Skill(
        id: "free", name: "Ask Richer",
        instruction: "Help with the user's request. Match their language.")
    static let automatic = Skill(id: "auto-skill", name: "Auto-select skill", symbol: "wand.and.stars")
    static let parallel = Skill(id: "compare-output", name: "Compare", symbol: "rectangle.split.2x1")
}

@Observable @MainActor
final class SkillLibrary {
    // Old builds saved placeholder prompts even when Writing had custom instructions.
    private static let key = "richer.skills.v1"
    private(set) var list: [Skill]
    var onChange: (() -> Void)?
    private let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored =
            defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([Skill].self, from: $0) }
            ?? []
        list = stored.filter { !Skill.retired.contains($0) }.map(\.normalizedInputs) + Skill.defaults.filter { item in !stored.contains { $0.id == item.id } }
        if !defaults.bool(forKey: "richer.writingSkillsMigrated") {
            let old = [
                "translate": "Translate the input.", "refine": "Polish the input.",
                "reply": "Draft a reply.",
            ]
            for i in list.indices where list[i].writing {
                let id = list[i].id
                if id == "translate" {
                    list[i].primaryTarget = defaults.string(forKey: "richer.translate.primary")
                    list[i].secondaryTarget = defaults.string(forKey: "richer.translate.secondary")
                }
                if id == "refine" {
                    let previous = RefinePromptStore(defaults: defaults).instructions
                    for (part, text) in previous where part != .polish {
                        var adjustments = list[i].adjustments ?? [:]
                        adjustments[part.rawValue] = text
                        list[i].adjustments = adjustments
                    }
                }
                guard let original = Skill.defaults.first(where: { $0.id == id }),
                    list[i].instruction == old[id] || !stored.contains(where: { $0.id == id })
                else { continue }
                var prompt = original.instruction
                if id == "reply", let previous = defaults.string(forKey: "richer.replyInstruction.v1") {
                    prompt = previous + "\n" + ReplyPrompts.guardrails
                }
                if id == "refine",
                    let previous = RefinePromptStore(defaults: defaults).instructions[.polish],
                    !previous.isEmpty
                {
                    prompt =
                        previous + " Preserve the original language and meaning. Return only the edited text."
                }
                list[i].instruction = prompt
            }
        }
    }

    func move(fromOffsets offsets: IndexSet, toOffset destination: Int) {
        list.move(fromOffsets: offsets, toOffset: destination)
        persist()
    }

    func save(_ incoming: Skill) {
        let item = incoming.normalizedInputs
        if let i = list.firstIndex(where: { $0.id == item.id }) {
            list[i] = item
        } else {
            list.append(item)
        }
        persist()
    }

    func remove(_ item: Skill) {
        guard !item.builtin else { return }
        list.removeAll { $0.id == item.id }
        KeyboardShortcuts.setShortcut(nil, for: item.shortcut)
        persist()
    }

    private func persist() {
        defaults.set(try? JSONEncoder().encode(list), forKey: Self.key)
        defaults.set(true, forKey: "richer.writingSkillsMigrated")
        onChange?()
    }
}

struct SkillsView: View {
    let library: SkillLibrary
    let store: ProviderStore
    @State private var item = Skill(name: "")
    @State private var component = RefinePromptComponent.professional
    let comparisons: ComparisonStore?
    @State private var configuring = false
    @State private var installing = false
    @State private var deleting = false
    var trySkill: ((Skill) -> Void)?
    init(
        library: SkillLibrary, store: ProviderStore, comparisons: ComparisonStore? = nil, initial: Skill? = nil, compare: Bool = false,
        trySkill: ((Skill) -> Void)? = nil
    ) {
        self.library = library
        self.store = store
        self.comparisons = comparisons
        self.trySkill = trySkill
        _configuring = State(initialValue:compare)
        _item = State(initialValue: initial ?? library.list.first ?? Skill(name: ""))
    }

    var body: some View {
        if configuring, let comparisons {
            ComparisonSettingsView(store:comparisons, library:library, providerStore:store, back:{ configuring = false })
        } else { editor }
    }

    private var editor: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                List(selection: Binding<String?>(
                    get: { library.list.contains(where: { $0.id == item.id }) ? item.id : nil },
                    set: { id in
                        if let next = library.list.first(where: { $0.id == id }), next.id != item.id { item = next }
                    })
                ) {
                    ForEach(library.list) { skill in
                        Label(skill.displayName, systemImage: skill.symbol)
                            .lineLimit(1).help(skill.displayName)
                            .opacity(skill.enabled ? 1 : 0.55)
                            .settingsSelection(item.id == skill.id)
                            .tag(skill.id)
                    }.onMove(perform: library.move)
                }.listStyle(.inset).scrollContentBackground(.hidden)
                if comparisons != nil {
                    Button { configuring = true } label: {
                        Label("Configure comparison…", systemImage: "rectangle.split.2x1").frame(maxWidth: .infinity)
                    }.padding(.horizontal, 10)
                }
                Button { installing = true } label: {
                    Label("Install skill", systemImage: "square.and.arrow.down")
                        .frame(maxWidth: .infinity)
                }.padding(10)
                Divider()
                HStack {
                    Button {
                        item = Skill(name: "")
                    } label: {
                        Image(systemName: "plus")
                    }
                    Button {
                        deleting = true
                    } label: {
                        Image(systemName: "minus")
                    }
                    .disabled(item.builtin || !library.list.contains(where: { $0.id == item.id }))
                    Button {
                        item.id = UUID().uuidString
                        item.name += " copy"
                        item.direct = false
                    } label: { Image(systemName: "plus.square.on.square") }
                    .help("Duplicate").accessibilityLabel("Duplicate")
                    Spacer(minLength: 0)
                    ReorderButtons(index: library.list.firstIndex { $0.id == item.id },
                                   count: library.list.count, move: library.move)
                }.buttonStyle(.borderless).padding(.horizontal, 9).frame(height: 52)
            }.frame(width: 175)
            Divider()
            VStack(spacing: 0) {
                Form {
                    Section {
                        TextField("Name", text: $item.name)
                        Toggle("Enabled", isOn: $item.enabled)
                        if let summary = item.summary { Text(verbatim: summary).foregroundStyle(.secondary) }
                        if let origin = item.origin { Text(verbatim: origin).font(.caption).textSelection(.enabled) }
                        if let hint = item.compatibility { Text(verbatim: hint).font(.caption) }
                    } header: {
                        Label(
                            item.name.isEmpty ? String(localized: "New skill") : item.displayName,
                            systemImage: item.symbol
                        )
                        .font(.title3.weight(.semibold)).foregroundStyle(.primary)
                    }
                    if item.id != "dictionary" {
                        Section("Prompt") {
                            if item.id == "translate" {
                                Text("Use {{targetLanguage}} for the selected or detected target.").font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Text("Instructions · {{input}} and {{materials}}").font(.caption).foregroundStyle(
                                .secondary)
                            TextEditor(text: $item.instruction).frame(minHeight: 88).font(.body)
                                .scrollContentBackground(.hidden)
                        }
                        if item.id == "translate" {
                            Section("Targets") {
                                languagePicker("Primary target", value: $item.primaryTarget, fallback: "en")
                                languagePicker("Secondary target", value: $item.secondaryTarget, fallback: "zh")
                                Text(
                                    "If detected source matches the primary, Richer translates to the secondary instead."
                                )
                                .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        if item.id == "refine" {
                            Section("Prompt component") {
                                Picker("Prompt component", selection: $component) {
                                    ForEach(RefinePromptComponent.allCases.filter { $0 != .polish }) {
                                        Text($0.label).tag($0)
                                    }
                                }.labelsHidden()
                                TextEditor(
                                    text: Binding(
                                        get: { item.adjustment(component) },
                                        set: { text in
                                            var values = item.adjustments ?? [:]
                                            values[component.rawValue] = text
                                            item.adjustments = values
                                        })
                                ).id(component).frame(minHeight: 64).scrollContentBackground(.hidden)
                                Button("Restore default") { item.adjustments?[component.rawValue] = nil }
                                    .buttonStyle(.link)
                            }
                        }
                        if !item.writing {
                            Stepper("Minimum inputs: \(item.minItems)", value: $item.minItems, in: 1...8)
                            HStack {
                                ForEach(["Text", "PDF", "Image"], id: \.self) { type in
                                    Toggle(
                                        LocalizedStringKey(type),
                                        isOn: Binding(
                                            get: { item.types.contains(type) },
                                            set: {
                                                if $0 { item.types.insert(type) } else { item.types.remove(type) }
                                            }))
                                }
                            }
                        }
                        Picker("Output", selection: $item.format) {
                            ForEach(["Automatic", "Table", "Bullets", "Markdown", "JSON"], id: \.self) {
                                Text(LocalizedStringKey($0)).tag($0)
                            }
                        }
                        Picker("Icon", selection: $item.symbol) {
                            ForEach(
                                [
                                    "sparkles", "globe", "book", "doc.on.doc", "list.bullet", "wand.and.stars",
                                    "arrowshape.turn.up.left",
                                ], id: \.self
                            ) { Image(systemName: $0).tag($0) }
                        }
                    }
                    if item.id != "dictionary" {
                        Picker("Model", selection: $item.providerID) {
                            Text("Default").tag(UUID?.none)
                            ForEach(store.providers.filter(\.kind.isLLMKind)) {
                                Text($0.label).tag(Optional($0.id))
                            }
                        }
                    }
                    Toggle("Run text selections immediately", isOn: $item.direct)
                    if library.list.contains(where: { $0.id == item.id }) {
                        ShortcutRecorder(name: item.shortcut, label: "Shortcut", library: library).id(item.id)
                    }
                }.formStyle(.grouped).toggleStyle(SettingsSwitch()).tint(.blue).id(item.id)
                Divider()
                HStack {
                    if let initial = Skill.defaults.first(where: { $0.id == item.id }) {
                        Button("Restore default") { item.instruction = initial.instruction }
                    }
                    Spacer()
                    if let trySkill { Button("Try…") { trySkill(item) }.disabled(!valid) }
                    Button("Save") { library.save(item) }.disabled(!valid).buttonStyle(.borderedProminent)
                }.padding(.horizontal, 12).frame(height: 52)
            }
        }.sheet(isPresented: $installing) {
            SkillInstaller(library: library) { item = $0 }
        }.confirmationDialog("Delete skill and disable linked comparisons?", isPresented: $deleting) {
            Button("Delete", role: .destructive) {
                library.remove(item)
                item = Skill(name: "")
            }
        }
    }
    private func languagePicker(_ label: LocalizedStringKey, value: Binding<String?>, fallback: String) -> some View {
        Picker(label, selection: Binding(get: { value.wrappedValue ?? fallback }, set: { value.wrappedValue = $0 })) {
            ForEach(LanguageOptions.codes, id: \.self) { Text(LanguageDetector.displayName(for: $0)).tag($0) }
        }
    }

    private var valid: Bool {
        !item.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (item.writing || !item.types.isEmpty)
            && (item.id == "dictionary"
                || !item.instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
}

struct ShortcutRecorder: View {
    let name: KeyboardShortcuts.Name
    let label: LocalizedStringKey
    let library: SkillLibrary
    var items: ComparisonStore? = nil
    @State private var previous: KeyboardShortcuts.Shortcut?
    @State private var conflict = ""
    var body: some View {
        KeyboardShortcuts.Recorder(label, name: name) { value in
            let extra: [(KeyboardShortcuts.Name, String)] = [
                (.inputWindow, "Richer"), (.captionBar, "Captions"), (.screenshotOCR, "OCR"),
            ]
            let profiles = (items?.items ?? ComparisonStore().items).map { $0.choice(library.list) }
            let names = extra + (library.list + profiles).map { ($0.shortcut, $0.displayName) }
            if let value,
                let hit = names.first(where: {
                    $0.0 != name && KeyboardShortcuts.getShortcut(for: $0.0) == value
                })
            {
                conflict = String(localized: "Already assigned to") + " " + hit.1
                KeyboardShortcuts.setShortcut(previous, for: name)
            } else {
                previous = value
                conflict = ""
            }
        }.onAppear { previous = KeyboardShortcuts.getShortcut(for: name) }
        if !conflict.isEmpty { Text(conflict).foregroundStyle(.orange) }
    }
}

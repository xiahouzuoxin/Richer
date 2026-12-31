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
        {
            return String(localized: String.LocalizationValue(name))
        }
        return name
    }
    var builtin: Bool { Self.defaults.contains { $0.id == id } }
    var writing: Bool { ["translate", "refine", "reply"].contains(id) }
    var isLookup: Bool { id == "dictionary" }
    var allowsDiscovery: Bool { id == "free" }
    var acceptsReplyNotes: Bool { id == "reply" }
    var summarizesDocuments: Bool { id == "summary" }

    // Resolve prompt placeholders in the plugin adapter. Avoid reading document
    // text just to prepare a prompt that never needs language detection.
    @MainActor func prompt(sample: @autoclosure () -> String, preferred: String?, prior: String?,
                           source: String?, options: RefineOptions, target: inout String) -> String {
        var text = instruction.replacingOccurrences(of: "{{input}}", with: "the user’s request")
            .replacingOccurrences(of: "{{materials}}", with: "the supplied source material")
        let placeholder = text.contains("{{targetLanguage}}")
        if placeholder || id == "translate" {
            target = TranslateService(primaryTarget: primaryTarget ?? "en", secondaryTarget: secondaryTarget ?? "zh")
                .resolveTargetLanguage(for: String(sample().prefix(4000)), targetOverride: preferred ?? prior,
                                       sourceOverride: source)
            if placeholder {
                text = text.replacingOccurrences(of: "{{targetLanguage}}", with: LanguageDetector.displayName(for: target))
            } else if let preferred {
                text += "\nTarget language: " + LanguageDetector.displayName(for: preferred)
            }
        }
        if id == "refine" {
            text = ([text] + options.components.map { adjustment($0) }).joined(separator: "\n")
        }
        if format != "Automatic" { text += "\nOutput format: " + format }
        return text
    }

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
        id: "free", name: "Ask",
        instruction: "Help with the user's request. Match their language.")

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
            let previousRefine = defaults.data(forKey: "richer.refineInstructions.v2").flatMap {
                try? JSONDecoder().decode([RefinePromptComponent: String].self, from: $0)
            } ?? [:]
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
                    for (part, text) in previousRefine where part != .polish {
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
                    let previous = previousRefine[.polish],
                    !previous.isEmpty
                {
                    prompt =
                        previous + " Preserve the original language and meaning. Return only the edited text."
                }
                list[i].instruction = prompt
            }
        }
    }

    var prompts: [Skill] { list.filter { $0.id != "dictionary" } }

    func movePrompts(fromOffsets offsets: IndexSet, toOffset destination: Int) {
        var ordered = prompts
        ordered.move(fromOffsets:offsets,toOffset:destination)
        var items = ordered.makeIterator()
        list = list.map { $0.id == "dictionary" ? $0 : items.next()! }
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

struct SkillEditor: View {
    let library: SkillLibrary
    let store: ProviderStore
    @State private var item: Skill
    @State private var component = RefinePromptComponent.professional
    var close: () -> Void
    @State private var deleting = false
    var trySkill: ((Skill) -> Void)?
    private let dictionaryAccess: Binding<Bool>?
    init(
        library: SkillLibrary, store: ProviderStore, initial: Skill, close: @escaping () -> Void = {},
        trySkill: ((Skill) -> Void)? = nil, dictionaryAccess: Binding<Bool>? = nil
    ) {
        self.dictionaryAccess = dictionaryAccess
        self.library = library
        self.store = store
        self.close = close
        self.trySkill = trySkill
        _item = State(initialValue: initial)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button(action: close) { Label("Plugins", systemImage:"chevron.left") }
                Spacer()
                if item.id != "dictionary" {
                    ReorderButtons(index:library.prompts.firstIndex { $0.id == item.id },
                                   count:library.prompts.count,move:library.movePrompts)
                    Button {
                        item.id = UUID().uuidString
                        item.name += " copy"
                        item.direct = false
                    } label: { Label("Duplicate", systemImage:"plus.square.on.square") }
                }
                if !item.builtin && library.list.contains(where:{ $0.id == item.id }) {
                    Button("Delete",role:.destructive) { deleting = true }
                }
            }.buttonStyle(.borderless).padding(.horizontal,18).frame(height:42)
            Divider()
            Form {
                Section {
                    TextField("Name", text: $item.name)
                    Toggle("Enabled", isOn: $item.enabled)
                    if item.id == "dictionary", let dictionaryAccess {
                        Toggle("Allow agent access",isOn:dictionaryAccess).disabled(!item.enabled)
                    }
                    if let summary = item.summary { Text(verbatim: summary).foregroundStyle(.secondary) }
                    if let origin = item.origin { Text(verbatim: origin).interfaceFont(.caption).textSelection(.enabled) }
                    if let hint = item.compatibility { Text(verbatim: hint).interfaceFont(.caption) }
                } header: {
                    Label(
                        item.name.isEmpty ? String(localized: "New plugin") : item.displayName,
                        systemImage: item.symbol
                    )
                    .interfaceFont(.title3).fontWeight(.semibold).foregroundStyle(.primary)
                }
                if item.id != "dictionary" {
                    Section("Prompt") {
                        if item.id == "translate" {
                            Text("Use {{targetLanguage}} for the selected or detected target.").interfaceFont(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Text("Instructions · {{input}} and {{materials}}").interfaceFont(.caption).foregroundStyle(
                            .secondary)
                        TextEditor(text: $item.instruction).frame(minHeight: 88).interfaceFont(.body)
                            .scrollContentBackground(.hidden)
                    }
                    if item.id == "translate" {
                        Section("Targets") {
                            languagePicker("Primary target", value: $item.primaryTarget, fallback: "en")
                            languagePicker("Secondary target", value: $item.secondaryTarget, fallback: "zh")
                            Text(
                                "If detected source matches the primary, Richer translates to the secondary instead."
                            )
                            .interfaceFont(.caption).foregroundStyle(.secondary)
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
                    Picker("Provider", selection: $item.providerID) {
                        Text("Default").tag(UUID?.none)
                        ForEach(store.providers.filter(\.kind.isLLMKind)) {
                            Text($0.label).tag(Optional($0.id))
                        }
                    }
                }
                Toggle("Run immediately when text is selected", isOn: $item.direct)
                if library.list.contains(where: { $0.id == item.id }) {
                    ShortcutRecorder(name: item.shortcut, label: "Shortcut", library: library).id(item.id)
                }
            }.formStyle(.grouped).toggleStyle(SettingsSwitch()).id(item.id)
            Divider()
            HStack {
                if item.id != "dictionary", let initial = Skill.defaults.first(where: { $0.id == item.id }) {
                    Button("Restore default") { item.instruction = initial.instruction }
                }
                Spacer()
                if let trySkill { Button("Try…") { trySkill(item) }.disabled(!valid) }
                Button("Save") { library.save(item); close() }.keyboardShortcut("s",modifiers:.command).disabled(!valid).buttonStyle(.borderedProminent)
            }.padding(.horizontal, 12).frame(height: 52)
        }.confirmationDialog("Delete plugin?", isPresented: $deleting) {
            Button("Delete", role: .destructive) {
                library.remove(item)
                close()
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
    @State private var previous: KeyboardShortcuts.Shortcut?
    @State private var conflict = ""
    var body: some View {
        KeyboardShortcuts.Recorder(label, name: name) { value in
            if value == KeyboardShortcuts.Shortcut(.f,modifiers:.command) {
                conflict = String(localized:"Already assigned to") + " " + String(localized:"Find in chat")
                KeyboardShortcuts.setShortcut(previous,for:name)
                return
            }
            if value == KeyboardShortcuts.Shortcut(.k, modifiers:.command) {
                conflict = String(localized:"Already assigned to") + " " + String(localized:"Search actions or chats")
                KeyboardShortcuts.setShortcut(previous, for:name)
                return
            }
            let extra: [(KeyboardShortcuts.Name, String)] = [
                (.floatingWindow, String(localized: "Open Floating Window")),
                (.standardWindow, String(localized: "Open Standard Window")),
                (.captionBar, "Captions"), (.screenshotOCR, "OCR"),
            ]
            let names = extra + library.list.map { ($0.shortcut, $0.displayName) }
            if let value,
                let hit = names.first(where: {
                    $0.0 != name && KeyboardShortcuts.getShortcut(for: $0.0) == value
                })
            {
                conflict = String(localized: "Already assigned to") + " " + hit.1
                KeyboardShortcuts.setShortcut(previous, for: name)
                KeyboardShortcuts.enable(hit.0)
            } else {
                previous = value
                conflict = ""
            }
        }.onAppear { previous = KeyboardShortcuts.getShortcut(for: name) }
        if !conflict.isEmpty { Text(conflict).foregroundStyle(.orange) }
    }
}

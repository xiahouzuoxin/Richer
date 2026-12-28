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
        if Self.defaults.contains(where: { $0.id == id && $0.name == name }) || id == "free" || id == "cards" {
            return String(localized: String.LocalizationValue(name))
        }
        return name
    }
    var builtin: Bool { Self.defaults.contains { $0.id == id } }
    static let defaults = [
        Skill(id: "translate", name: "Translate", instruction: "Translate the input.", direct: true, symbol: "globe"),
        Skill(id: "refine", name: "Refine", instruction: "Polish the input.", direct: true, symbol: "wand.and.stars"),
        Skill(
            id: "reply", name: "Reply", instruction: "Draft a reply.", direct: true, symbol: "arrowshape.turn.up.left"),
        Skill(id: "dictionary", name: "Dictionary", direct: true, types: ["Text"], symbol: "book"),
        Skill(
            id: "summary", name: "Summarize", instruction: "Summarize the key points and action items with sources.",
            symbol: "list.bullet"),
        Skill(
            id: "compare", name: "Compare documents",
            instruction: "Compare dates, owners and deliverables. Cite each difference. Mark missing evidence.",
            minItems: 2, format: "Table", symbol: "doc.on.doc"),
    ]
    static let free = Skill(
        id: "free", name: "Ask Richer", instruction: "Help with the user's request. Match their language.")
    static let parallel = Skill(id: "cards", name: "Compare cards", symbol: "rectangle.stack")
}

@Observable @MainActor
final class SkillLibrary {
    private static let key = "richer.skills.v1"
    private(set) var list: [Skill]
    var onChange: (() -> Void)?
    private let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([Skill].self, from: $0) } ?? []
        list = stored + Skill.defaults.filter { item in !stored.contains { $0.id == item.id } }
    }

    func save(_ item: Skill) {
        if let i = list.firstIndex(where: { $0.id == item.id }) { list[i] = item } else { list.append(item) }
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
        onChange?()
    }
}

struct SkillsView: View {
    let library: SkillLibrary
    let store: ProviderStore
    @State private var item = Skill(name: "")
    @State private var deleting = false
    var trySkill: ((Skill) -> Void)?
    init(library: SkillLibrary, store: ProviderStore, initial: Skill? = nil, trySkill: ((Skill) -> Void)? = nil) {
        self.library = library
        self.store = store
        self.trySkill = trySkill
        _item = State(initialValue: initial ?? library.list.first ?? Skill(name: ""))
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                List(library.list) { skill in
                    Button {
                        item = skill
                    } label: {
                        Label(skill.displayName, systemImage: skill.symbol)
                            .foregroundStyle(skill.enabled ? Color.primary : .secondary)
                            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()).padding(
                                .vertical, 4)
                    }.buttonStyle(.plain).listRowBackground(
                        item.id == skill.id ? Color.accentColor.opacity(0.15) : .clear)
                }.listStyle(.sidebar)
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
                    Button("Duplicate") {
                        item.id = UUID().uuidString
                        item.name += " copy"
                        item.direct = false
                    }
                }.padding(10)
            }.frame(width: 184)
            Divider()
            VStack(spacing: 0) {
                Form {
                    Section {
                        TextField("Name", text: $item.name)
                        Toggle("Enabled", isOn: $item.enabled)
                    } header: {
                        Label(
                            item.name.isEmpty ? String(localized: "New skill") : item.displayName,
                            systemImage: item.symbol
                        )
                        .font(.title3.weight(.semibold)).foregroundStyle(.primary)
                    }
                    if item.id == "refine" || item.id == "reply" {
                        Text("Edit the built-in prompts in Writing.").font(.caption).foregroundStyle(.secondary)
                    }
                    if !["translate", "refine", "reply", "dictionary"].contains(item.id) {
                        Section("Instructions · {{input}} and {{materials}}") {
                            TextEditor(text: $item.instruction).frame(minHeight: 88).font(.body)
                                .scrollContentBackground(.hidden)
                        }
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
                            ForEach(store.providers.filter(\.kind.isLLMKind)) { Text($0.label).tag(Optional($0.id)) }
                        }
                    }
                    Toggle("Run text selections immediately", isOn: $item.direct)
                    if library.list.contains(where: { $0.id == item.id }) {
                        ShortcutRecorder(name: item.shortcut, label: "Shortcut", library: library).id(item.id)
                    }
                }.formStyle(.grouped).toggleStyle(.switch)
                Divider()
                HStack {
                    if let initial = Skill.defaults.first(where: { $0.id == item.id }) {
                        Button("Restore default") { item = initial }
                    }
                    Spacer()
                    if let trySkill { Button("Try…") { trySkill(item) }.disabled(!valid) }
                    Button("Save") { library.save(item) }.disabled(!valid).buttonStyle(.borderedProminent)
                }.padding(12)
            }
        }.confirmationDialog("Delete skill and disable its linked cards?", isPresented: $deleting) {
            Button("Delete", role: .destructive) {
                library.remove(item)
                item = Skill(name: "")
            }
        }
    }
    private var valid: Bool {
        !item.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !item.types.isEmpty
            && (item.id == "dictionary" || !item.instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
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
            let extra: [(KeyboardShortcuts.Name, String)] = [
                (.inputWindow, "Richer"), (.captionBar, "Captions"), (.screenshotOCR, "OCR"),
            ]
            let names = extra + library.list.map { ($0.shortcut, $0.displayName) }
            if let value,
                let hit = names.first(where: { $0.0 != name && KeyboardShortcuts.getShortcut(for: $0.0) == value })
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

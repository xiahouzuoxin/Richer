import SwiftUI

struct CardsSettingsView: View {
    @Environment(Coordinator.self) private var coordinator
    @State private var selectedID: UUID?

    var body: some View {
        @Bindable var cardStore = coordinator.actionCardStore
        @Bindable var providerStore = coordinator.providerStore

        HStack(alignment: .top, spacing: 0) {
            VStack(spacing: 0) {
                List(selection: $selectedID) {
                    ForEach(cardStore.cards) { card in
                        CardListRow(
                            card: card,
                            providers: providerStore.providers,
                            onToggleEnabled: { newValue in
                                var updated = card
                                updated.enabled = newValue
                                cardStore.update(updated)
                            }
                        )
                        .settingsSelection(selectedID == card.id)
                        .tag(card.id)
                    }
                    .onMove { from, to in
                        cardStore.move(fromOffsets: from, toOffset: to)
                    }
                }
                .listStyle(.inset).scrollContentBackground(.hidden)
                Divider()

                HStack(spacing: 8) {
                    Button {
                        addCard()
                    } label: {
                        Image(systemName: "plus")
                    }
                    .disabled(providerStore.providers.isEmpty)
                    Button {
                        if let id = selectedID {
                            cardStore.remove(id)
                            selectedID = nil
                        }
                    } label: {
                        Image(systemName: "minus")
                    }
                    .disabled(selectedID == nil)
                    Spacer()
                    Button("Suggested") {
                        cardStore.addSuggestedDefaults(from: providerStore.providers)
                    }
                    .disabled(providerStore.providers.isEmpty)
                }
                .padding(.horizontal, 8).frame(height: 52)
            }.frame(width: 220)

            Divider()

            if let id = selectedID, let card = cardStore.cards.first(where: { $0.id == id }) {
                CardEditor(card: card, providers: providerStore.providers) { updated in
                    cardStore.update(updated)
                }
                .frame(maxWidth: .infinity)
                .id(card.id)
            } else {
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: "rectangle.stack").font(.system(size: 36)).foregroundStyle(.tertiary)
                    if providerStore.providers.isEmpty {
                        Text("Add a provider in the Providers tab first.")
                            .foregroundStyle(.secondary)
                    } else if cardStore.cards.isEmpty {
                        Text("Click + or Suggested to create cards.")
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Select a card to edit.")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func addCard() {
        let providers = coordinator.providerStore.providers
        // Prefer an LLM provider for the default Refine action; fall back to first available.
        let llmProvider = providers.first { $0.kind.isLLMKind } ?? providers.first
        guard let provider = llmProvider else { return }
        let new = ActionCard(providerID: provider.id, action: .refine(.polish))
        coordinator.actionCardStore.add(new)
        selectedID = new.id
    }
}

private struct CardListRow: View {
    @Environment(Coordinator.self) private var coordinator
    let card: ActionCard
    let providers: [ProviderConfig]
    let onToggleEnabled: (Bool) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: card.action.symbol)
                .foregroundStyle(card.enabled ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            VStack(alignment: .leading, spacing: 1) {
                Text(coordinator.skills.list.first { $0.id == card.action.skillID }?.displayName ?? card.action.label)
                    .font(.body)
                    .foregroundStyle(card.enabled ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                Text(providers.first { $0.id == card.providerID }?.label ?? "Missing provider")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Toggle(
                "",
                isOn: Binding(
                    get: { card.enabled },
                    set: { onToggleEnabled($0) }
                )
            )
            .accessibilityLabel("Enabled")
            .controlSize(.mini)
            .toggleStyle(SettingsSwitch()).tint(.blue)
        }
    }
}

private struct CardEditor: View {
    @Environment(Coordinator.self) private var coordinator
    let card: ActionCard
    let providers: [ProviderConfig]
    let onSave: (ActionCard) -> Void

    @State private var providerID: UUID
    @State private var skillID: String
    @State private var refineOptions: RefineOptions

    init(card: ActionCard, providers: [ProviderConfig], onSave: @escaping (ActionCard) -> Void) {
        self.card = card
        self.providers = providers
        self.onSave = onSave
        _providerID = State(initialValue: card.providerID)
        _skillID = State(initialValue: card.action.skillID)
        if case .refine(let options) = card.action {
            _refineOptions = State(initialValue: options)
        } else {
            _refineOptions = State(initialValue: .polish)
        }
    }

    private var action: ActionKind {
        switch skillID {
        case "refine": .refine(refineOptions)
        case "translate": .translate
        case "reply": .reply
        case "dictionary": .dictionary
        default: .skill(skillID)
        }
    }

    private var filteredProviders: [ProviderConfig] {
        providers.filter { action.compatibleProviderKinds($0.kind) }
    }

    var body: some View {
        Form {
            Section("Action") {
                Picker("Skill", selection: $skillID) {
                    ForEach(coordinator.skills.list.filter { $0.enabled }) { Text($0.displayName).tag($0.id) }
                }
                .onChange(of: skillID) { _, _ in
                    if !filteredProviders.contains(where: { $0.id == providerID }), let first = filteredProviders.first
                    {
                        providerID = first.id
                    }
                }
                if skillID == "refine" {
                    RefineOptionsView(options: $refineOptions)
                }
            }
            Section("Provider") {
                if filteredProviders.isEmpty {
                    Label(
                        skillID == "dictionary"
                            ? "No dictionary provider configured. Add one in Settings → Providers."
                            : "No LLM provider configured. Add one in Settings → Providers.",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.caption)
                    .foregroundStyle(.orange)
                } else {
                    Picker("Provider", selection: $providerID) {
                        ForEach(filteredProviders) { provider in
                            Text(provider.label).tag(provider.id)
                        }
                    }
                }
            }
            HStack {
                Spacer()
                Button("Save") {
                    onSave(ActionCard(id: card.id, providerID: providerID, action: action, enabled: card.enabled))
                }
                .buttonStyle(.borderedProminent)
                .disabled(filteredProviders.isEmpty)
            }
        }
        .formStyle(.grouped)
        .id(card.id)
    }
}

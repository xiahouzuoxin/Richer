import SwiftUI

/// Each supported runtime has one entry. Agent selection is independent of model selection.
enum AgentEngine: String, CaseIterable, Identifiable {
    case richer, codex
    var id: String { rawValue }
    var title: String {
        switch self {
        case .richer: "Richer"
        case .codex: "Codex"
        }
    }
    var available: Bool {
        switch self {
        case .richer: true
        case .codex: CodexServer.executable != nil
        }
    }
}

struct AgentsSettingsView: View {
    @Bindable var store: ProviderStore
    var body: some View {
        Form {
            Section {
                ForEach(AgentEngine.allCases) { engine in
                    Button {
                        store.defaultAgent = engine
                    } label: {
                        HStack(spacing:12) {
                            if engine == .richer {
                                Image(nsImage:NSApp.applicationIconImage).resizable().frame(width:36,height:36)
                            } else {
                                Image(systemName:"terminal.fill").font(.system(size:28))
                                    .foregroundStyle(.primary).frame(width:36,height:36)
                            }
                            VStack(alignment:.leading,spacing:3) {
                                Text(verbatim:engine.title).font(.headline)
                                if !engine.available { Text("Not installed").foregroundStyle(.secondary) }
                                else if engine == .richer { Text("Built in").foregroundStyle(.secondary) }
                                else { Text("Local CLI").foregroundStyle(.secondary) }
                            }.font(.callout)
                            Spacer()
                            if engine == store.defaultAgent {
                                Image(systemName:"checkmark.circle.fill").foregroundStyle(.tint).font(.title3)
                            } else { Image(systemName:"circle").foregroundStyle(.tertiary).font(.title3) }
                        }.padding(.vertical,4).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).disabled(!engine.available)
                    .accessibilityAddTraits(engine == store.defaultAgent ? .isSelected : [])
                }
            } header: { Text("Default agent") } footer: {
                Text("Applies to new tasks. Switch agents or models in the input window.")
            }
        }.formStyle(.grouped).tint(.blue)
    }
}

import SwiftUI

struct CodexSettings: View {
    @Bindable var session: TaskSession
    @State var catalog: CodexCatalog?
    @State private var query = ""
    @State private var error = ""
    @State private var generation = 0
    @Environment(\.dismiss) private var dismiss

    private var folder: Material? { session.materials.items.first { $0.folder != nil } }

    var body: some View {
        VStack(alignment:.leading, spacing:12) {
            HStack {
                Label("Codex CLI", systemImage:"terminal").font(.headline)
                Spacer()
                if let catalog {
                    Text(verbatim:catalog.login == "chatgpt" ? "ChatGPT" : catalog.login)
                        .font(.caption).foregroundStyle(.secondary)
                }
                Button { catalog = nil; generation += 1 } label: { Image(systemName:"arrow.clockwise") }
                    .help("Refresh models").buttonStyle(.plain)
            }
            if let catalog {
                if catalog.login.isEmpty {
                    Text("Install Codex CLI and run codex login.").foregroundStyle(.orange)
                }
                Picker("Model", selection:Binding(get:{ session.override?.defaultModel ?? "" },
                    set:{ session.override = .codex($0) })) {
                    Text("CLI default").tag("")
                    ForEach(catalog.models, id:\.self) { model in Text(verbatim:model).tag(model) }
                }
                if !catalog.servers.isEmpty {
                    DisclosureGroup("MCP · \(catalog.servers.count)") {
                        ScrollView {
                            VStack(alignment:.leading) {
                                ForEach(catalog.servers, id:\.self) { name in Text(verbatim:name) }
                            }.frame(maxWidth:.infinity, alignment:.leading)
                        }.frame(maxHeight:75)
                    }
                }
                Divider()
                TextField("Search Codex skills", text:$query).textFieldStyle(.roundedBorder)
                ScrollView {
                    LazyVStack(alignment:.leading, spacing:4) {
                        skillRow(nil)
                        ForEach(catalog.skills.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }) {
                            skillRow($0)
                        }
                    }
                }.frame(height:148)
            } else if error.isEmpty {
                ProgressView().controlSize(.small).frame(maxWidth:.infinity)
            } else { Text(error).font(.callout).foregroundStyle(.orange).textSelection(.enabled) }
            Divider()
            if let folder {
                Toggle(isOn:Binding(get:{ session.codexOptions.writableFolder == folder.id },
                    set:{ session.codexOptions.writableFolder = $0 ? folder.id : nil })) {
                    Text(verbatim: String(localized:"Allow workspace edits") + " · " + folder.name).lineLimit(2).truncationMode(.middle)
                }.toggleStyle(.switch)
            } else {
                Label("Read-only · Attach a folder to enable edits", systemImage:"lock")
            }
            Text("Codex uses its own login, tools and permissions. Read-only limits local writes, not reads or MCP actions.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false, vertical:true)
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
        }.padding(16).frame(width:350).fixedSize(horizontal:false, vertical:true)
        .task(id:generation) {
            guard catalog == nil else { return }
            error = ""
            do {
                let loaded = try await CodexCatalog.load(directory:folder?.directory ?? CodexServer.workspace)
                if !Task.isCancelled { catalog = loaded }
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }

    private func skillRow(_ skill: CodexSkill?) -> some View {
        Button {
            session.codexOptions.skill = skill
            if skill != nil && session.retainsConversation {
                session.skill = .free
                session.routing = TaskRouting()
            }
        } label: {
            HStack {
                Image(systemName:session.codexOptions.skill == skill ? "checkmark" : "circle").foregroundStyle(.tint)
                Text(verbatim:skill?.name ?? String(localized:"Automatic")).lineLimit(1)
                Spacer()
            }.padding(4).contentShape(Rectangle())
        }.buttonStyle(.plain).help(skill?.path ?? String(localized:"Automatic"))
    }
}

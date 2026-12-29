import SwiftUI
import SwiftData
import UniformTypeIdentifiers

@MainActor @Observable
final class HistoryTransfer {
    static let shared = HistoryTransfer()
    var active = false
    var message: String?

    func run(_ container: ModelContainer, file: URL, importing: Bool) {
        guard !active else { return }
        active = true
        Task {
            defer { active = false }
            do {
                let result = try await Task.detached(priority: .utility) {
                    if importing { return try HistoryStorage.restore(container, from: file) }
                    return (added: try HistoryStorage.export(container, to: file), skipped: 0)
                }.value
                if importing {
                    NotificationCenter.default.post(name: HistoryWriter.changed, object: nil)
                    message = String(localized: "Imported \(result.added) chats. Skipped \(result.skipped) duplicates.")
                } else {
                    message = String(localized: "Exported \(result.added) chats.")
                }
            } catch { message = error.localizedDescription }
        }
    }
}

struct StoragePreferences: View {
    @Environment(\.modelContext) private var context
    @AppStorage(HistoryStorage.locationKey) private var stored: URL?
    @AppStorage(HistoryStorage.pendingKey) private var pending: URL?
    @State private var transfer = HistoryTransfer.shared
    private var store: URL { stored ?? HistoryStorage.defaultURL }

    var body: some View {
        Section {
            HStack {
                Image(systemName: "folder").foregroundStyle(.secondary)
                Text(verbatim: store.deletingLastPathComponent().path(percentEncoded: false))
                    .truncationMode(.middle).lineLimit(1).textSelection(.enabled).help(store.path)
                Spacer()
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([store]) }
                Button("Change…") { chooseFolder() }
                    .disabled(transfer.active || HistoryWriter.offline)
            }
            if let pending {
                VStack(alignment: .leading) {
                    Text("After restart, Richer will copy saved chats and images here and keep the original as a backup.")
                    Text(verbatim: pending.path).textSelection(.enabled)
                    Button("Cancel change") { self.pending = nil }
                }
            }
            if HistoryWriter.offline {
                Text("History is unavailable. Reconnect the drive or restore the folder, then restart Richer.")
            }
            HStack {
                Button("Import chats…") { importChats() }
                Button("Export chats…") { exportChats() }
                if transfer.active { ProgressView().controlSize(.small) }
            }.disabled(transfer.active || HistoryWriter.offline)
        } header: { Text("Chat storage") } footer: {
            Text("Use a local folder. Backups include saved images and file paths and are not encrypted. Only import trusted Richer backups. Existing chats are never replaced.")
        }
        .alert("Chat storage", isPresented: Binding(get: { transfer.message != nil }, set: { if !$0 { transfer.message = nil } })) {
            Button("OK") { transfer.message = nil }
        } message: { Text(verbatim: transfer.message ?? "") }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.message = String(localized: "Choose a parent folder for a new Richer history folder. The change takes effect after restart.")
        if panel.runModal() == .OK, let folder = panel.url { pending = folder }
    }

    private func importChats() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "richerhistory") ?? .data]
        panel.message = String(localized: "Only import a backup you trust. Chats with matching IDs will be skipped.")
        if panel.runModal() == .OK, let url = panel.url {
            transfer.run(context.container, file: url, importing: true)
        }
    }

    private func exportChats() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Richer.richerhistory"
        panel.allowedContentTypes = [UTType(filenameExtension: "richerhistory") ?? .data]
        panel.message = String(localized: "This backup contains private chat data. Choose a safe location.")
        if panel.runModal() == .OK, let url = panel.url, url.pathExtension.lowercased() == "richerhistory" {
            transfer.run(context.container, file: url, importing: false)
        }
    }
}

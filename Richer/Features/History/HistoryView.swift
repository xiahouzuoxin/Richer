import AppKit
import SwiftData
import SwiftUI

struct HistoryView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(Coordinator.self) private var coordinator
    @State private var query = ""
    @AppStorage(HistoryWriter.retentionKey) private var days = 0
    @State private var proposed = 0
    @State private var confirm = false
    @State private var failure: String?
    private let periods = [0, 1, 7, 30, 90, 365]
    @Query(sort: \HistoryEntry.timestamp, order: .reverse) private var allEntries: [HistoryEntry]

    private var filtered: [HistoryEntry] {
        guard !query.isEmpty else { return allEntries }
        return allEntries.filter {
            $0.originalText.localizedCaseInsensitiveContains(query)
                || $0.resultText.localizedCaseInsensitiveContains(query)
                || ((try? $0.conversation())?.contains {
                    $0.question.localizedCaseInsensitiveContains(query) || $0.answer.localizedCaseInsensitiveContains(query)
                } == true)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search history…", text: $query)
                    .textFieldStyle(.plain)
                Picker("Keep history", selection: Binding(get: { days }, set: { value in
                    if value > 0 && (days == 0 || value < days) {
                        proposed = value
                        confirm = true
                    } else { days = value }
                })) {
                    Text("Forever").tag(0)
                    ForEach(periods.dropFirst(), id: \.self) { value in
                        if value == 1 { Text("1 day").tag(value) }
                        else { Text("\(value) days").tag(value) }
                    }
                }.fixedSize()
            }
            .padding(9)
            .background(.quaternary, in: .rect(cornerRadius: 9)).padding(14)
            Divider()

            List {
                ForEach(filtered) { entry in
                    Button {
                        do { try coordinator.resume(entry) } catch { failure = error.localizedDescription }
                    } label: {
                        HistoryRow(entry: entry).contentShape(Rectangle())
                    }.buttonStyle(.plain).help("Continue session")
                        .contextMenu {
                            Button("Re-run") { coordinator.rerun(entry: entry) }
                            Button("Copy result") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(entry.resultText, forType: .string)
                            }
                            Divider()
                            Button("Delete", role: .destructive) {
                                modelContext.delete(entry)
                                try? modelContext.save()
                            }
                        }
                }
            }
            .listStyle(.inset)
            .overlay {
                if filtered.isEmpty {
                    if query.isEmpty {
                        ContentUnavailableView("No history yet", systemImage: "clock.arrow.circlepath")
                    } else {
                        ContentUnavailableView.search(text: query)
                    }
                }
            }
        }
        .frame(minWidth: 560, minHeight: 420)
        .onAppear { try? HistoryWriter.prune(modelContext) }
        .onChange(of:days) { _,_ in NotificationCenter.default.post(name:HistoryWriter.retentionChanged,object:nil) }
        .confirmationDialog("Delete expired sessions?", isPresented: $confirm) {
            Button("Apply and delete", role: .destructive) {
                do {
                    try HistoryWriter.prune(modelContext, days: proposed)
                    days = proposed
                } catch { failure = error.localizedDescription }
            }
        } message: {
            Text("Sessions older than the selected period will be deleted permanently. The period starts after the last answer.")
        }
        .alert("History", isPresented: Binding(get: { failure != nil }, set: { _ in failure = nil })) {
            Button("OK") { failure = nil }
        } message: { Text(failure ?? "") }
    }
}

private struct HistoryRow: View {
    let entry: HistoryEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: kindSymbol)
                    .foregroundStyle(.tint)
                Text(kindLabel)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                if let count = entry.turnCount, count > 1 {
                    Text("\(count) turns").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(entry.timestamp.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
            Text(entry.originalText)
                .lineLimit(2)
                .foregroundStyle(.secondary)
            if entry.kind == .reply, let notes = entry.replyContext, !notes.isEmpty {
                Text(notes).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            if entry.resultText.contains("<svg") {
                VectorAnswer(source: entry.resultText, history: true)
            } else {
                Text(verbatim: entry.resultText).font(.system(size: 15)).lineSpacing(2).lineLimit(3)
            }
        }
        .padding(.vertical, 9).padding(.horizontal, 6)
    }

    private var kindSymbol: String {
        switch entry.kind {
        case .refine: "wand.and.stars"
        case .translate: "globe"
        case .reply: "arrowshape.turn.up.left"
        case .agent: "sparkles"
        case .dictionary: "book"
        }
    }

    private var kindLabel: String {
        switch entry.kind {
        case .refine: String(localized: "Refine • \(entry.refineOptions.label)")
        case .reply: String(localized: "Reply")
        case .translate: String(localized: "Translate → \(entry.modeOrTargetLang)")
        case .agent: entry.modeOrTargetLang == "free" ? "Ask Richer" : "Richer · \(entry.modeOrTargetLang)"
        case .dictionary: String(localized: "Dictionary • \(entry.modeOrTargetLang)")
        }
    }
}

@MainActor
final class HistoryWindowController: NSObject, NSWindowDelegate {
    static let shared = HistoryWindowController()
    private var window: NSWindow?

    func hide() { window?.close() }

    func windowWillClose(_ notification: Notification) { window = nil }

    func show(coordinator: Coordinator, modelContainer: ModelContainer) {
        NSLog("[Richer] HistoryWindowController.show entered")
        NSApp.activate(ignoringOtherApps: true)

        if let w = window {
            w.makeKeyAndOrderFront(nil)
            return
        }

        let view = HistoryView().richerSurface()
            .environment(coordinator)
            .modelContainer(modelContainer)

        let hosting = NSHostingController(rootView: view)
        let w = NSWindow(contentViewController: hosting)
        w.title = "Richer History"
        w.styleMask = [.titled, .closable, .resizable, .miniaturizable]
        SettingsChrome.configure(w)
        w.setContentSize(NSSize(width: 700, height: 500))
        w.center()
        w.isReleasedWhenClosed = false
        w.delegate = self
        window = w
        w.makeKeyAndOrderFront(nil)
    }
}

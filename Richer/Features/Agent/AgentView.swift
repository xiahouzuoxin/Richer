import SwiftUI
import AppKit
import SwiftData

struct AgentView: View {
    @Environment(\.modelContext) private var modelContext
    let session: AgentSession<CardViewModel>
    @Binding var draft: String

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if session.turns.isEmpty && session.question.isEmpty && session.proposal == nil {
                    Label("What can I help with?", systemImage: "sparkles")
                        .font(.title3.weight(.semibold))
                    suggestion("Extract action items", "list.bullet.clipboard")
                    suggestion("Explain this code", "chevron.left.forwardslash.chevron.right")
                    Divider()
                    HStack {
                        ForEach(["/open", "/copy", "/shortcut"], id: \.self) { command in
                            Button(command) { draft = command + " " + draft }
                                .font(.system(.caption, design: .monospaced))
                        }
                    }
                    Text("Local commands · No model request").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(session.turns) { turn in
                    prompt(turn.question)
                    if turn.results.isEmpty {
                        Text(verbatim: turn.answer)
                    }
                    ForEach(turn.results, id: \.card.id) { result in
                        CardRow(viewModel: result, onTap: { result.isExpanded.toggle() }) {
                            result.run(input: turn.question, targetOverride: result.target,
                                       sourceOverride: result.source, modelContext: modelContext)
                        }
                        if result.isExpanded && !result.isStreaming && !result.result.isEmpty && result.errorMessage == nil {
                            Button("Use result as input") {
                                draft += (draft.isEmpty ? "" : "\n") + result.resultText
                            }
                            .font(.caption)
                            .buttonStyle(.link)
                        }
                    }
                }
                if !session.question.isEmpty && session.proposal == nil { prompt(session.question) }
                if let action = session.proposal {
                    confirmation(action)
                } else if session.running {
                    if session.partial.isEmpty {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(verbatim: session.partial)
                    }
                }
                if let notice = session.notice { Text(verbatim: notice).foregroundStyle(.secondary) }
                if let error = session.error {
                    Text(verbatim: error).foregroundStyle(.red)
                    if !session.question.isEmpty && draft.isEmpty {
                        Button("Edit and retry") { draft = session.question }
                    }
                }
            }
            .textSelection(.enabled)
            .lineSpacing(3)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .defaultScrollAnchor(.bottom)
    }

    private func prompt(_ text: String) -> some View {
        Text(verbatim: text)
            .padding(10)
            .background(Color.accentColor.opacity(0.09), in: .rect(cornerRadius: 12))
            .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private func suggestion(_ key: String.LocalizationValue, _ icon: String) -> some View {
        let title = String(localized: key)
        return Button {
            draft = title + "\n" + draft
        } label: {
            Label(title, systemImage: icon)
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
    }

    private func confirmation(_ action: AgentAction) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            switch action {
            case .copy(let text):
                Label("Replace clipboard", systemImage: "doc.on.clipboard")
                Text(verbatim: text)
            case .open(let url):
                Label("Open in browser", systemImage: "safari")
                Text(verbatim: url.absoluteString)
            case .shortcut(let name, _):
                Label("Run shortcut", systemImage: "square.stack.3d.up")
                Text(verbatim: name).font(.headline)
                Text("Only run shortcuts you trust. They can change files or send data.")
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button("Cancel") { session.resolve(String(localized: "Action cancelled")) }
                Button("Confirm") { perform(action) }.buttonStyle(.borderedProminent)
            }
        }
    }

    private func perform(_ action: AgentAction) {
        guard session.proposal == action else { return }
        let success: Bool
        switch action {
        case .copy(let text):
            NSPasteboard.general.clearContents()
            success = NSPasteboard.general.setString(text, forType: .string)
        case .open(let url), .shortcut(_, let url):
            success = NSWorkspace.shared.open(url)
        }
        session.resolve(success ? String(localized: "Request accepted by macOS") : String(localized: "Action failed"))
    }
}

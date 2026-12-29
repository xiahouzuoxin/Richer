import AppKit
import SwiftUI

struct LaneRow: View {
    @Bindable var lane: RunLane
    let stop: () -> Void
    let rerun: () -> Void
    let follow: () -> Void
    let busy: Bool
    @AppStorage(ChatText.sizeKey) private var size = ChatText.defaultSize

    var body: some View {
        let task = lane.session
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Button { lane.expanded.toggle() } label: {
                    HStack {
                        Image(systemName: lane.expanded ? "chevron.down" : "chevron.right")
                            .font(.caption).foregroundStyle(.secondary).frame(width: 12)
                        Label(task.routing.automatic ? Skill.automatic.displayName : task.skill.displayName,
                              systemImage: task.skill.symbol).labelStyle(.titleAndIcon).font(.headline)
                        Text(verbatim: lane.model.label + " · " + lane.model.defaultModel)
                            .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        Spacer()
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).help(lane.model.destination)
                if task.running || lane.queued {
                    if lane.queued { Text("Queued").foregroundStyle(.secondary) }
                    Button("Stop", action: stop)
                } else if lane.request != nil {
                    if task.error == nil && task.status != "Stopped" && !task.output.isEmpty {
                        Button(action: follow) { Label("Continue with this answer", systemImage: "arrowshape.turn.up.left") }
                            .disabled(busy).help("Continue with this answer")
                    }
                    Button(action: rerun) { Label("Re-run", systemImage: "arrow.clockwise") }.help("Re-run")
                }
            }.buttonStyle(.borderless).labelStyle(.iconOnly)
            if let grant = task.grant {
                ToolGrantView(session: task, grant: grant)
            } else if lane.expanded {
                AgentProgress(session:task)
                if let error = task.error {
                    Text(verbatim: error).foregroundStyle(.orange).textSelection(.enabled)
                } else if !task.output.isEmpty || !task.pictures.isEmpty {
                    AnswerContent(answer: task.output, images: task.pictures, parts: task.textParts, streaming: task.running)
                        .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                        .font(.system(size: CGFloat(size)))
                    if !task.running { AnswerActions(answer:task.output, turn:task.chat.pending ?? task.chat.turns.last) }
                }
                if !task.running && task.status == "Stopped" {
                    Label("Stopped",systemImage:"stop.circle").font(.caption).foregroundStyle(.secondary)
                }
            }
        }.padding(12).background(.primary.opacity(0.045), in: .rect(cornerRadius: 10))
    }
}

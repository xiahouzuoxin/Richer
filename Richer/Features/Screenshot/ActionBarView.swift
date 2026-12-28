import SwiftUI

struct ActionBarView: View {
    let recognizedText: String
    var onAction: (Action) -> Void

    enum Action {
        case refine, translate, reply, dictionary, copy, attach
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            previewLine
            Divider().opacity(0.6)
            HStack(spacing: 8) {
                actionButton(.translate, label: "Translate", systemImage: "globe")
                actionButton(.refine, label: "Refine", systemImage: "wand.and.stars")
                actionButton(.reply, label: "Reply", systemImage: "arrowshape.turn.up.left")
                actionButton(.dictionary, label: "Dictionary", systemImage: "book")
                actionButton(.attach, label: "Attach", systemImage: "paperclip")
                actionButton(.copy, label: "Copy", systemImage: "doc.on.doc")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.regularMaterial)
        .clipShape(.rect(cornerRadius: 15))
        .overlay(
            RoundedRectangle(cornerRadius: 15)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
        .shadow(radius: 6, y: 2)
    }

    private var previewLine: some View {
        HStack(spacing: 6) {
            Image(systemName: "text.viewfinder")
                .font(.system(size: 11))
                .foregroundStyle(.tint)
            Text(recognizedText)
                .font(.system(size: 15))
                .lineLimit(2)
                .truncationMode(.tail)
                .textSelection(.enabled)
                .foregroundStyle(.primary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func actionButton(_ action: Action, label: LocalizedStringKey, systemImage: String) -> some View {
        Button {
            onAction(action)
        } label: {
            Label(label, systemImage: systemImage)
                .font(.system(size: 12, weight: .medium))
                .frame(minWidth: 60)
        }
        .buttonStyle(.borderless)
        .controlSize(.regular).padding(.vertical, 4)
    }
}

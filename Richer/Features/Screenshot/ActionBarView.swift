import SwiftUI

struct ActionBarView: View {
    @State private var pending:Action?
    @State private var failed = false
    let image:CGImage
    var onAction:(Action,String?) -> Void

    enum Action {
        case refine, translate, dictionary, copy, attach
    }

    var body: some View {
        VStack(spacing: 6) {
            previewLine
            Divider().opacity(0.6)
            HStack(spacing: 8) {
                actionButton(.translate, label: "Translate", systemImage: "globe")
                actionButton(.refine, label: "Refine", systemImage: "wand.and.stars")
                actionButton(.dictionary, label: "Dictionary", systemImage: "book")
                actionButton(.attach, label: "Ask", systemImage: "bubble.left")
                actionButton(.copy, label: "Copy", systemImage: "doc.on.doc")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .richerSurface()
        .clipShape(.rect(cornerRadius: 15))
        .overlay(
            RoundedRectangle(cornerRadius: 15)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
        .task(id:pending) {
            guard let action = pending else { return }
            let text = (try? await OCRService.recognize(image))?.trimmingCharacters(in:.whitespacesAndNewlines) ?? ""
            guard !Task.isCancelled else { return }
            if text.isEmpty && action == .dictionary {
                failed = true
                pending = nil
            } else {
                onAction(action,text)
            }
        }
    }

    private var previewLine: some View {
        let height = min(180, max(48, 400 * CGFloat(image.height) / CGFloat(image.width)))
        return Image(decorative:image,scale:2)
            .resizable().scaledToFit()
            .frame(width:400,height:height)
            .background(Color.primary.opacity(0.035),in:.rect(cornerRadius:8))
            .clipShape(.rect(cornerRadius:8))
            .accessibilityLabel("Screenshot")
            .overlay(alignment:.bottom) {
                if pending != nil || failed {
                    Text(failed ? "No text detected" : "Recognizing text…")
                        .font(.caption).padding(.horizontal,10).padding(.vertical,4)
                        .background(.background,in:Capsule()).padding(4)
                }
            }
    }

    private func actionButton(_ action: Action, label: LocalizedStringKey, systemImage: String) -> some View {
        Button {
            if action == .attach || action == .copy {
                pending = nil
                onAction(action,failed ? "" : nil)
            } else if failed {
                onAction(action,"")
            } else { pending = action }
        } label: {
            Label(label, systemImage: systemImage)
                .font(.system(size: 12, weight: .medium))
                .frame(minWidth: 60)
        }
        .disabled(action != .attach && action != .copy && (pending != nil || (failed && action == .dictionary)))
        .buttonStyle(.borderless)
        .controlSize(.regular).padding(.vertical, 4)
    }
}

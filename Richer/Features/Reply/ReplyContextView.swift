import SwiftUI

struct ReplyContextView: View {
    @Binding var context: String
    var onGenerate: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            TextField("Reply notes (optional)", text: $context)
                .textFieldStyle(.roundedBorder)
                .help("For example: politely decline, or say Friday works for me.")
                .onSubmit(onGenerate)
            Button("Generate reply", action: onGenerate)
        }
    }
}

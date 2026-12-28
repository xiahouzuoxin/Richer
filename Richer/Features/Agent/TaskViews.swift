import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct MaterialsBar: View {
    @Bindable var materials: Materials
    @State private var preview: Material?
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack {
                ForEach(materials.items) { item in
                    HStack(spacing: 5) {
                        if !item.ready && item.error == nil { ProgressView().controlSize(.small) }
                        Button {
                            preview = item
                        } label: {
                            Label(
                                item.name,
                                systemImage: !item.usable && (item.ready || item.error != nil)
                                    ? "exclamationmark.triangle" : item.includeImage ? "photo" : "doc.text"
                            )
                            .lineLimit(1).truncationMode(.middle).frame(maxWidth: 175)
                        }.help(item.error ?? "Preview")
                        Button {
                            materials.remove(item.id)
                        } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }.help("Remove")
                    }.buttonStyle(.plain).padding(.horizontal, 10).frame(height: 32)
                        .background(Color.primary.opacity(0.065), in: .rect(cornerRadius: 8))
                        .contextMenu {
                            Button("Move left") { materials.move(item.id, by: -1) }
                            Button("Move right") { materials.move(item.id, by: 1) }
                            Button("Retry") { materials.load(item, range: item.range) }
                        }
                }
            }
        }.fixedSize(horizontal: false, vertical: true)
            .sheet(item: $preview) { item in
                MaterialPreview(item: item, materials: materials)
            }
        if let problem = materials.items.first(where: { $0.error != nil || ($0.ready && !$0.usable) }) {
            Text(problem.name + " · " + (problem.error ?? String(localized: "No OCR text. Click to include image.")))
                .font(.caption).foregroundStyle(.orange).lineLimit(1)
        }
        if let notice = materials.notice {
            HStack {
                Text(notice)
                Button("OK") { materials.notice = nil }
            }
        }
    }
}

struct MaterialPreview: View {
    let item: Material
    let materials: Materials
    @Environment(\.dismiss) private var dismiss
    @State private var start = 1
    @State private var end = 1
    var body: some View {
        VStack(alignment: .leading) {
            Text(item.name).font(.headline)
            if let error = item.error { Text(error).foregroundStyle(.orange) }
            if let jpeg = item.jpeg, let image = NSImage(data: jpeg) {
                Image(nsImage: image).resizable().scaledToFit().frame(maxHeight: 180)
                Toggle(
                    "Include image with OCR text (requires vision)",
                    isOn: Binding(
                        get: { materials.items.first { $0.id == item.id }?.includeImage ?? false },
                        set: { _ in materials.toggleImage(item.id) }))
            }
            if item.type == "PDF" {
                HStack {
                    TextField("First page", value: $start, format: .number)
                    TextField("Last page", value: $end, format: .number)
                    Button("Read pages") {
                        materials.load(item, range: start...end)
                        dismiss()
                    }
                    .disabled(start < 1 || start > end || end - start >= 100)
                }.onAppear {
                    start = item.range?.lowerBound ?? 1
                    end = item.range?.upperBound ?? max(1, min(100, item.pages))
                }
            }
            ScrollView { Text(item.text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
            HStack {
                Button("Retry") {
                    materials.load(item, range: item.range)
                    dismiss()
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding().frame(width: 520, height: 430)
    }
}

struct TaskResultView: View {
    @Bindable var session: TaskSession
    let store: ProviderStore
    private var wordbookHandler: (@MainActor () async throws -> Void)? {
        guard let provider = session.lastProvider, let entry = session.entry,
            (try? store.makeDictionaryClient(for: provider))?.canWriteWordbook == true
        else { return nil }
        return { try await DictionaryService(providerStore: store).addToWordbook(word: entry.word, provider: provider) }
    }
    @State private var preview: Material?
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                if session.running { ProgressView().controlSize(.small) }
                Text(session.status).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                if let retry = session.retry {
                    Button("Retry step \(retry.step + 1)") { session.pending = retry }
                }
                if !session.output.isEmpty {
                    Button {
                        SpeechSynthesizer.shared.toggle(session.output)
                    } label: {
                        Image(
                            systemName: SpeechSynthesizer.shared.isPlaying(session.output)
                                ? "stop.fill" : "speaker.wave.2")
                    }.help("Read aloud")
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(session.output, forType: .string)
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }.help("Copy result")
                }
            }
            if let error = session.error { Text(error).foregroundStyle(.orange).textSelection(.enabled) }
            ScrollView {
                if let entry = session.entry {
                    DictionaryEntryView(entry: entry, onAddToWordbook: wordbookHandler)
                } else {
                    Text(session.output).font(.system(size: 15)).lineSpacing(3).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if !session.output.isEmpty && !session.materials.items.isEmpty {
                ScrollView(.horizontal) {
                    HStack {
                        Text("Sources").foregroundStyle(.secondary)
                        ForEach(session.materials.items.filter { session.sourceIDs.contains($0.id) }) { item in
                            Button(item.name) { preview = item }.buttonStyle(.link)
                        }
                    }
                }.fixedSize(horizontal: false, vertical: true)
            }
        }.padding(12).background(.background, in: .rect(cornerRadius: 10))
            .sheet(item: $preview) { MaterialPreview(item: $0, materials: session.materials) }
    }
}

struct SendReview: View {
    let plan: TaskPlan
    let session: TaskSession
    var send: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Review before sending").font(.headline)
            Text(plan.provider.destination).textSelection(.enabled)
            Text("\(plan.requests.count - plan.step) request(s) · \(plan.requests[0].images.count) image(s)")
                .foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading) {
                    ForEach(Array(plan.requests.dropFirst(plan.step).enumerated()), id: \.offset) { _, request in
                        Text(request.messages.map { $0.role.rawValue + "\n" + $0.content }.joined(separator: "\n\n"))
                            .textSelection(.enabled)
                    }
                    if plan.batches > 0 {
                        Text("The final request combines all partial summaries.")
                    } else if plan.requests.count > 1 {
                        Text("Review also includes the first draft.")
                    }
                    if let draft = plan.completed.last { Text(draft).textSelection(.enabled) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Spacer()
                Button("Cancel") { session.pending = nil }.keyboardShortcut(.cancelAction)
                Button("Send and run", action: send).buttonStyle(.borderedProminent)
            }
        }.padding(20).frame(width: 540, height: 430)
    }
}

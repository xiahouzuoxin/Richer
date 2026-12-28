import SwiftData
import SwiftUI
import UniformTypeIdentifiers

private struct AttachmentThumbnail: View {
    let data: Data
    @State private var thumbnail: CGImage?
    var body: some View {
        Group {
            if let thumbnail {
                Image(decorative: thumbnail, scale: 2).resizable().scaledToFill()
            } else { Image(systemName: "photo") }
        }
        .frame(width: 36, height: 26).clipShape(.rect(cornerRadius: 4))
        .task(id: data) {
            let result = await ConversationPicture.thumbnail(data, size: 80)
            if !Task.isCancelled { thumbnail = result }
        }
    }
}

struct MaterialsBar: View {
    @Bindable var materials: Materials
    var codex: CodexOptions? = nil
    var agent: AgentEngine? = nil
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
                            if let data = item.jpeg {
                                AttachmentThumbnail(data: data)
                                Text(verbatim: item.name).lineLimit(1).truncationMode(.middle).frame(maxWidth: 145)
                            } else {
                                Label(item.folder == nil ? item.name + (item.pageInfo.isEmpty ? "" : " · " + item.pageInfo) : item.name + " · " + String(localized: "On demand"), systemImage: !item.usable && (item.ready || item.error != nil)
                                    ? "exclamationmark.triangle" : item.folder == nil ? "doc.text" : "folder")
                                .lineLimit(1).truncationMode(.middle).frame(maxWidth: 175)
                            }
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
                MaterialPreview(item: item, materials: materials, codex:codex,agent:agent)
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
    var codex: CodexOptions? = nil
    var agent: AgentEngine? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var start = 1
    @State private var end = 1
    var body: some View {
        VStack(alignment: .leading) {
            Label(item.name, systemImage: item.folder != nil ? "folder" : item.type == "PDF" ? "doc.richtext" : "doc.text").font(
                .title3.weight(.semibold))
            if let format = item.format {
                Text(verbatim: format + " · " + ByteCountFormatter.string(fromByteCount: Int64(item.bytes), countStyle: .file))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let error = item.error { Text(error).foregroundStyle(.orange) }
            if let jpeg = item.jpeg, let image = NSImage(data: jpeg) {
                Image(nsImage: image).resizable().scaledToFit().frame(maxHeight: 180)
                Toggle(
                    "Include image with OCR text (requires vision)",
                    isOn: Binding(
                        get: { materials.items.first { $0.id == item.id }?.includeImage ?? false },
                        set: { _ in materials.toggleImage(item.id) }))
            }
            if item.pages > 1 || item.type == "PDF" {
                if !item.pageInfo.isEmpty { Text(verbatim:item.pageInfo).font(.caption).foregroundStyle(.secondary) }
                HStack {
                    TextField("First page", value: $start, format: .number)
                    TextField("Last page", value: $end, format: .number)
                    Button("Read pages") {
                        materials.load(item, range: start...end)
                        dismiss()
                    }
                    .disabled(start < 1 || start > end || (item.pages > 0 && end > item.pages))
                    if item.pages > 0 && item.range?.count != item.pages {
                        Button("Read entire document") {
                            materials.load(item, range: 1...item.pages)
                            dismiss()
                        }
                    }
                }.onAppear {
                    start = item.range?.lowerBound ?? 1
                    end = item.range?.upperBound ?? max(1, item.pages)
                }
            }
            if item.folder != nil, let codex {
                Label(codex.writableFolder == item.id ? "Workspace edits enabled" : "Read-only · This task", systemImage:"terminal")
                Text("Codex uses this folder as its working directory. Richer’s file filters do not apply. Codex can read other paths and call configured tools.")
                Spacer()
            } else if item.folder != nil, let agent, agent != .richer {
                Label(agent.title, systemImage:"terminal")
                Text("The CLI uses its own permissions and may keep a separate history. Attach only trusted workspaces.")
                    .foregroundStyle(.secondary)
            } else if item.folder != nil {
                Label("Read-only · This task", systemImage: "lock").foregroundStyle(.secondary)
                Text("When you run a task, the model can list files, search text and request excerpts. Names and excerpts go to the selected provider. Remove the folder to end access.")
                Text("Only attach trusted folders. Hidden files, links and common keys are excluded. Other private files may still be readable.").foregroundStyle(.secondary)
                Spacer()
            } else {
                ScrollView {
                    Text(verbatim:item.text).textSelection(.enabled).lineSpacing(3).frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }.background(.background, in: .rect(cornerRadius: 10))
            }
            HStack {
                Button("Retry") {
                    materials.load(item, range: item.range)
                    dismiss()
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding().frame(width: 520, height: 430).richerSurface()
    }
}

/// Scroll to a new turn once. During streaming, follow the end only while the
/// reader is there, so scrolling back to a previous response stays possible.
private struct ChatTranscript: View {
    let session: TaskSession
    @State private var nearEnd = true
    @Namespace private var viewport
    @State private var end = UUID()
    @State private var position: UUID?

    @State private var layoutWidth: CGFloat?

    var body: some View {
        GeometryReader { bounds in
            content
                .frame(width: layoutWidth ?? bounds.size.width, height: bounds.size.height)
                .task(id:bounds.size.width) {
                    let width = bounds.size.width
                    guard width > 0 else { return }
                    // Keep the editor and window live. Coalesce expensive reflow
                    // in the transcript only, with immediate large jumps (fullscreen).
                    if let layoutWidth, abs(layoutWidth - width) < 180 {
                        do { try await Task.sleep(for:.milliseconds(75)) } catch { return }
                    }
                    layoutWidth = width
                }
        }.clipped()
    }

    private var content: some View {
        ScrollViewReader { scroll in
            let transcript = ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    ForEach(session.chat.turns) { turn in
                        ChatExchange(turn: turn, answer: turn.answer)
                    }
                    LiveExchange(session: session)
                    Color.clear.frame(height: 1).id(end)
                }
                .scrollTargetLayout().padding(.horizontal, 2).padding(.vertical, 5)
                .background {
                    if #unavailable(macOS 15) {
                        GeometryReader { content in
                            Color.clear.preference(key: TranscriptBottom.self,
                                value: content.frame(in: .named(viewport)).maxY)
                                .onChange(of: content.size) { old, new in
                                    if nearEnd && old.width == new.width && session.running {
                                        scroll.scrollTo(end, anchor: .bottom)
                                    }
                                }
                        }
                    }
                }
            }
            Group {
                if #available(macOS 15, *) {
                    transcript
                        .scrollPosition(id:$position, anchor:.bottom)
                        .onAppear { position = end }
                        .defaultScrollAnchor(nearEnd && session.running ? .bottom : nil, for:.sizeChanges)
                        .onScrollGeometryChange(for: Bool.self) { geometry in
                            geometry.visibleRect.maxY + 48 >= geometry.contentSize.height
                        } action: { _, value in nearEnd = value }
                } else {
                    GeometryReader { bounds in
                        transcript.coordinateSpace(name: viewport)
                            .onPreferenceChange(TranscriptBottom.self) { y in
                                let next = y <= bounds.size.height + 48
                                if next != nearEnd { nearEnd = next }
                            }
                            .onAppear { scroll.scrollTo(end, anchor:.bottom) }
                    }
                }
            }
            .onChange(of: session.chat.latestID) { _, id in
                guard id != nil else { return }
                nearEnd = true
                scroll.scrollTo(end, anchor:.bottom)
            }
            .overlay(alignment: .bottomTrailing) {
                if !nearEnd {
                    Button {
                        nearEnd = true
                        scroll.scrollTo(end, anchor:.bottom)
                    } label: {
                        Image(systemName: "arrow.down").frame(width: 22, height: 22)
                    }.buttonBorderShape(.circle).help("Jump to latest").padding(8)
                }
            }
        }
    }
}

// Keep token-by-token changes out of the completed transcript's ForEach.
private struct LiveExchange: View {
    let session: TaskSession
    var body: some View {
        if let pending = session.chat.pending {
            ChatExchange(turn: pending, answer: session.output, streaming: true, liveImages: session.pictures)
        } else if session.chat.turns.isEmpty {
            LinkedAnswer(text: session.output, streaming: session.running).lineSpacing(4)
                .textSelection(.enabled)
        }
    }
}

private struct TranscriptBottom: PreferenceKey {
    static let defaultValue = CGFloat.zero
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

private struct ChatExchange: View {
    @AppStorage(ChatText.sizeKey) private var size = ChatText.defaultSize
    let turn: ChatSession.Turn
    let answer: String
    var streaming = false
    var liveImages: [Data] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            VStack(alignment: .trailing, spacing: 5) {
                if let inputs = turn.inputs {
                    ForEach(inputs.indices, id: \.self) { i in
                        ConversationPicture(data: inputs[i].data, input: true)
                        if inputs[i].ocrOnly { Text("OCR only").font(.caption).foregroundStyle(.secondary) }
                    }
                }
                if !turn.attachments.isEmpty {
                    Label(turn.attachments.joined(separator: " · "), systemImage: "paperclip")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                if !turn.question.isEmpty {
                    Text(verbatim: turn.question).font(.system(size: CGFloat(size))).textSelection(.enabled)
                }
            }
            .padding(.horizontal, 13).padding(.vertical, 9)
            .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
            .frame(maxWidth: .infinity, alignment: .trailing).padding(.leading, 40)
            HStack(spacing: 6) {
                Text(verbatim: turn.skill).fontWeight(.medium)
                Text(verbatim: turn.model).lineLimit(1)
                Spacer()
                if !answer.isEmpty {
                    Button {
                        SpeechSynthesizer.shared.toggle(answer)
                    } label: {
                        Image(systemName: SpeechSynthesizer.shared.isPlaying(answer) ? "stop.fill" : "speaker.wave.2")
                    }.help("Read aloud")
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(answer, forType: .string)
                    } label: { Image(systemName: "doc.on.doc") }.help("Copy result")
                }
            }.buttonStyle(.borderless).font(.callout).foregroundStyle(.secondary)
            if let records = turn.tools, !records.isEmpty {
                DisclosureGroup("Tool activity (\(records.count))") {
                    ForEach(records.indices,id:\.self) { index in
                        let record = records[index]
                        HStack {
                            Image(systemName:record.status == "completed" ? "checkmark.circle" : "exclamationmark.circle")
                            Text(verbatim:record.name)
                            if let id = record.runID {
                                Text(verbatim:id).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                                Button {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(id,forType:.string)
                                } label: { Image(systemName:"doc.on.doc") }.buttonStyle(.plain).help("Copy task ID")
                            }
                        }.frame(maxWidth:.infinity,alignment:.leading)
                    }
                }.font(.caption).foregroundStyle(.secondary)
            }
            if let files = turn.fileReferences, !files.isEmpty {
                Menu("Reveal in Finder") {
                    ForEach(files,id:\.self) { path in
                        Button(URL(fileURLWithPath:path).lastPathComponent) {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:path)])
                        }
                    }
                }.fixedSize().font(.caption)
            }
            AnswerContent(answer: answer, images: turn.pictures ?? liveImages,
                          parts: turn.textParts, streaming: streaming).lineSpacing(4)
        }
    }
}

struct TaskResultView: View {
    @Environment(\.modelContext) private var modelContext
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
                    Button("Retry step \(retry.step + 1)") { session.run(retry, store: store, context: modelContext) }
                }
                if session.entry != nil && !session.output.isEmpty {
                    Button { SpeechSynthesizer.shared.toggle(session.output) } label: {
                        Image(systemName: SpeechSynthesizer.shared.isPlaying(session.output) ? "stop.fill" : "speaker.wave.2")
                    }.help("Read aloud")
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(session.output, forType: .string)
                    } label: { Image(systemName: "doc.on.doc") }.help("Copy result")
                }
            }
            AgentProgress(session: session)
            if let grant = session.grant { ToolGrantView(session: session, grant: grant) }
            if let error = session.error { Text(error).foregroundStyle(.orange).textSelection(.enabled) }
            if let entry = session.entry {
                ScrollView { DictionaryEntryView(entry: entry, onAddToWordbook: wordbookHandler) }
            } else {
                ChatTranscript(session: session)
            }
            if !session.output.isEmpty && session.materials.items.contains(where: { $0.jpeg == nil }) {
                ScrollView(.horizontal) {
                    HStack {
                        Text("Sources").foregroundStyle(.secondary)
                        ForEach(session.materials.items.filter { session.sourceIDs.contains($0.id) && $0.jpeg == nil }) { item in
                            Button {
                                preview = item
                            } label: {
                                Label(item.name, systemImage: "arrow.up.right")
                            }.buttonStyle(.link)
                        }
                    }
                }.fixedSize(horizontal: false, vertical: true)
            }
        }.padding(.top, 6).padding(.horizontal, 4).overlay(alignment: .top) { Divider() }
            .sheet(item: $preview) { MaterialPreview(item: $0, materials: session.materials, codex:session.lastProvider?.kind == .codex ? session.codexOptions : nil,agent:session.lastProvider?.kind.engine) }
    }
}

struct SendReview: View {
    let plan: TaskPlan
    let session: TaskSession
    var send: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Request preview", systemImage: "doc.text.magnifyingglass").font(.title2.weight(.semibold))
            if plan.batches > 0 {
                Text("This document needs multiple requests.")
            } else if session.requiresReview(plan) {
                Text("This will share earlier messages with a different connection.")
            }
            Text(plan.provider.destination).foregroundStyle(.secondary).textSelection(.enabled)
            Text("\(plan.requests.count - plan.step) request(s) · \(plan.requests[0].images.count) image(s)")
                .foregroundStyle(.secondary)
            ScrollView {
                LazyVStack(alignment: .leading) {
                    ForEach(Array(plan.requests.dropFirst(plan.step).enumerated()), id: \.offset) { _, request in
                        Text(request.messages.map { $0.role.rawValue + "\n" + $0.content }.joined(separator: "\n\n"))
                            .textSelection(.enabled)
                    }
                    if plan.batches > 0 {
                        Text("Each request updates the notes used for the final answer.")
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
        }.padding(22).frame(width: 540, height: 430).richerSurface()
    }
}

struct AgentProgress: View {
    let session: TaskSession
    @State private var expanded = false
    var body: some View {
        if !session.steps.isEmpty {
            DisclosureGroup(isExpanded: $expanded) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(session.steps.indices, id: \.self) { index in
                            Text(verbatim: "\(index + 1). " + session.steps[index])
                        }
                    }.frame(maxWidth: .infinity, alignment:.leading)
                }.frame(maxHeight: 88)
            } label: {
                Text(session.progressDetail.isEmpty ? String(localized: "Tool activity (\(session.steps.count))") : session.progressDetail)
                    .lineLimit(2).help(session.progressDetail)
            }.font(.caption).foregroundStyle(.secondary)
        }
    }
}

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

/// A drag updates a single one-shot timer. No repeating work remains at rest.
@MainActor final class TranscriptReflow {
    private var timer: Timer?
    private var target: CGFloat = 0

    func cancel() {
        timer?.invalidate()
        timer = nil
    }

    func resize(to width: CGFloat, current: CGFloat?, apply: @escaping (CGFloat) -> Void) {
        guard width > 0, width != current else { cancel(); return }
        guard let current, abs(current - width) < 180 else {
            cancel()
            apply(width)
            return
        }
        target = width
        if let timer {
            timer.fireDate = Date(timeIntervalSinceNow:0.12)
            return
        }
        let next = Timer(timeInterval:0.12, repeats:false) { [weak self] fired in
            MainActor.assumeIsolated {
                guard let self, self.timer === fired else { return }
                self.timer = nil
                apply(self.target)
            }
        }
        timer = next
        RunLoop.main.add(next, forMode:.common)
    }
}

/// Scroll to a new turn once. During streaming, follow the end only while the
/// reader is there, so scrolling back to a previous response stays possible.
private struct ChatTranscript: View {
    let session: TaskSession
    let store: ProviderStore
    @State private var layoutWidth: CGFloat?
    @State private var reflow = TranscriptReflow()

    var body: some View {
        GeometryReader { bounds in
            let width = min(1040,bounds.size.width)
            TranscriptScroll(session: session, store: store).equatable()
                .frame(width: layoutWidth ?? width, height: bounds.size.height)
                .offset(x:max(0,(bounds.size.width - 1040) / 2))
                .onChange(of:width, initial:true) { _, proposed in
                    reflow.resize(to:proposed, current:layoutWidth) { [binding = $layoutWidth] value in
                        binding.wrappedValue = value
                    }
                }
        }.clipped().onDisappear { reflow.cancel() }
    }
}

// Geometry changes resize the viewport without rebuilding the message tree.
private struct TranscriptScroll: View, Equatable {
    @Environment(\.compactTranscript) private var compact
    let session: TaskSession
    let store: ProviderStore
    @State private var nearEnd = true
    @State private var layout = TranscriptLayout()
    @Namespace private var viewport
    @State private var end = UUID()

    static func liveTail(_ turns:[ChatSession.Turn]) -> Int {
        var remaining = 12000
        var count = 0
        for turn in turns.suffix(8).reversed() {
            remaining -= turn.answer.utf8.count + turn.question.utf8.count
            if count >= 2 && (remaining < 0 || turn.answer.utf8.count > 3000
                || turn.inputs?.isEmpty == false || turn.pictures?.isEmpty == false) { break }
            count += 1
        }
        return count
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.session === rhs.session && lhs.store === rhs.store
    }

    var body: some View {
        ScrollViewReader { scroll in
            let transcript = ScrollView {
                VStack(alignment: .leading, spacing: compact ? 12 : 18) {
                    let turns = session.chat.turns
                    // Keep nearby short turns ready for wheel reversals. A single
                    // large answer can already fill several screens.
                    let tail = Self.liveTail(turns)
                    if turns.count > tail {
                        LazyVStack(alignment: .leading, spacing: compact ? 12 : 18) {
                            ForEach(turns.dropLast(tail)) { turn in ChatExchange(turn: turn) }
                        }
                    }
                    ForEach(turns.suffix(tail)) { turn in ChatExchange(turn: turn) }
                    LiveExchange(session:session,store:store).environment(\.transcriptLayout,nil)
                    Color.clear.frame(height: 1).id(end)
                }
                .environment(\.transcriptLayout,layout)
                .padding(.horizontal, 2).padding(.vertical, 5)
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
                        .environment(\.deferTranscriptPlots, true)
                        // Only the bottom sentinel is a scroll destination. Avoid
                        // tracking a target ID for every wheel event.
                        .defaultScrollAnchor(.bottom, for:.initialOffset)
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
            .onReceive(NotificationCenter.default.publisher(for: TranscriptLayout.pressure)) { _ in layout.purge() }
            .onDisappear { layout.purge() }
            .onChange(of: session.chat.latestID) { _, id in
                guard id != nil else { return }
                nearEnd = true
                scroll.scrollTo(end, anchor:.bottom)
            }
            .overlay(alignment: .bottom) {
                if !nearEnd {
                    Button {
                        nearEnd = true
                        scroll.scrollTo(end, anchor:.bottom)
                    } label: {
                        if session.grant != nil {
                            Label("Review request",systemImage:"hand.raised")
                        } else {
                            Label("Jump to latest",systemImage:"arrow.down").labelStyle(.iconOnly)
                                .frame(width:24,height:24)
                        }
                    }.buttonBorderShape(.capsule).help("Jump to latest").padding(8)
                }
            }
        }
    }
}

// Keep token-by-token changes out of the completed transcript's ForEach.
private struct LiveExchange: View {
    let session: TaskSession
    let store: ProviderStore
    @Environment(\.modelContext) private var context

    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            if let turn = session.chat.pending {
                QuestionBubble(turn:turn)
            }
            if session.chat.pending != nil || session.chat.turns.isEmpty {
                if !session.output.isEmpty || !session.pictures.isEmpty {
                    AnswerContent(answer:session.output,images:session.pictures,
                                  parts:session.textParts,streaming:session.running).lineSpacing(4)
                    if !session.running {
                        AnswerActions(answer:session.output,turn:session.chat.pending)
                    }
                }
            }
            if let grant = session.grant {
                ToolGrantView(session:session, grant:grant)
            } else if session.running {
                AgentProgress(session:session)
            }
            if let error = session.error {
                Text(verbatim:error).foregroundStyle(.orange).textSelection(.enabled)
            } else if session.status == "Stopped" {
                Label("Stopped",systemImage:"stop.circle").font(.callout).foregroundStyle(.secondary)
            }
            if let retry = session.retry, !session.running {
                Button {
                    session.run(retry,store:store,context:context)
                } label: {
                    Label("Retry",systemImage:"arrow.clockwise")
                }
            }
            if session.saveFailed {
                Label("Chat not saved. Keep this window open or copy your answer.", systemImage:"exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
            if session.needsReattachment && session.materials.items.isEmpty {
                Label("Reattach files to use their original contents.",systemImage:"paperclip")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth:.infinity,alignment:.leading)
    }
}

@MainActor
enum OriginalAttachment {
    static func open(_ path: String) {
        let url = URL(fileURLWithPath: path)
        if FileManager.default.fileExists(atPath: path), NSWorkspace.shared.open(url) { return }
        let alert = NSAlert()
        alert.messageText = String(localized: "Unable to open attachment")
        alert.informativeText = path
        if let window = NSApp.keyWindow { alert.beginSheetModal(for: window) }
        else { alert.runModal() }
    }
}

private struct QuestionBubble: View {
    @Environment(\.compactTranscript) private var compact
    @Environment(\.chatTextSize) private var size
    let turn: ChatSession.Turn

    var body: some View {
        VStack(alignment: .trailing, spacing: 5) {
            if let inputs = turn.inputs {
                ForEach(inputs.indices, id: \.self) { i in
                    ConversationPicture(data: inputs[i].data, input: true, localPath: inputs[i].localPath)
                    if inputs[i].ocrOnly { Text("OCR only").font(.caption).foregroundStyle(.secondary) }
                }
            }
            let paths = (turn.fileReferences ?? []).filter { path in !(turn.inputs?.contains { $0.localPath == path } ?? false) }
            ForEach(paths.indices, id: \.self) { index in
                let path = paths[index]
                let url = URL(fileURLWithPath: path)
                Button { OriginalAttachment.open(path) } label: {
                    Label(url.lastPathComponent, systemImage: "paperclip")
                        .lineLimit(1).truncationMode(.middle)
                }
                .buttonStyle(.link).font(.caption).help(path)
                .contextMenu {
                    Button("Reveal in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                }
            }
            let names = turn.attachments.filter { name in
                !(turn.fileReferences ?? []).contains { URL(fileURLWithPath: $0).lastPathComponent == name }
            }
            if !names.isEmpty {
                Label(names.joined(separator: " · "), systemImage: "paperclip")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            if !turn.question.isEmpty {
                Text(verbatim: turn.question).font(.system(size: CGFloat(size))).textSelection(.enabled)
            }
        }
        .padding(.horizontal, compact ? 10 : 13).padding(.vertical, compact ? 6 : 9)
        .background(Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 15, style:.continuous))
        .frame(maxWidth: .infinity, alignment: .trailing).padding(.leading, 40)
        .contextMenu {
            if !turn.question.isEmpty {
                Button("Copy input") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(turn.question,forType:.string)
                }
            }
        }
    }
}

struct AnswerActions: View {
    let answer: String
    var turn: ChatSession.Turn? = nil
    @State private var copied = false

    var body: some View {
        HStack(spacing:10) {
            if !answer.isEmpty {
                Button {
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(answer,forType:.string)
                } label: {
                    Label(copied ? "Copied" : "Copy result",systemImage:copied ? "checkmark" : "doc.on.doc")
                        .frame(width:24,height:24).contentShape(Rectangle())
                }
                .help(copied ? "Copied" : "Copy result")
                .overlay {
                    if copied {
                        Color.clear.allowsHitTesting(false).task {
                            do { try await Task.sleep(for:.milliseconds(1400)); copied = false } catch {}
                        }
                    }
                }
                let playing = SpeechSynthesizer.shared.isPlaying(answer)
                Button { SpeechSynthesizer.shared.toggle(answer) } label: {
                    Label(playing ? "Stop reading" : "Read aloud",systemImage:playing ? "stop.fill" : "speaker.wave.2")
                        .frame(width:24,height:24).contentShape(Rectangle())
                }.help(playing ? "Stop reading" : "Read aloud")
            }
            if let turn {
                let detail = turn.attribution
                Text(verbatim: detail).font(.caption).lineLimit(1).truncationMode(.middle)
                    .help(detail).accessibilityLabel(Text(verbatim: detail))
            }
        }.labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(.secondary)
    }
}

private struct TranscriptBottom: PreferenceKey {
    static let defaultValue = CGFloat.zero
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

private struct ChatExchange: View {
    let turn: ChatSession.Turn

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            QuestionBubble(turn:turn)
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
            AnswerContent(answer:turn.answer, images:turn.pictures ?? [],
                          parts:turn.textParts, streaming:false).lineSpacing(4)
            if let folder = turn.tools?.last(where:{ $0.outputFolder != nil })?.outputFolder {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([folder])
                } label: {
                    Label("Show temporary folder in Finder",systemImage:"folder")
                }.buttonStyle(.link).font(.callout)
            }
            AnswerActions(answer:turn.answer,turn:turn)
        }
    }
}

struct TaskResultView: View {
    let session: TaskSession
    let store: ProviderStore
    private var wordbookHandler: (@MainActor () async throws -> Void)? {
        guard let provider = session.lastProvider, let entry = session.entry,
            provider.canWriteWordbook
        else { return nil }
        return { try await DictionaryService(providerStore: store).addToWordbook(word: entry.word, provider: provider) }
    }
    var body: some View {
        Group {
            if let entry = session.entry, !session.running {
                ScrollView {
                    VStack(alignment:.leading) {
                        DictionaryEntryView(entry:entry,onAddToWordbook:wordbookHandler)
                        if !session.output.isEmpty { AnswerActions(answer:session.output) }
                        if let error = session.error { Text(verbatim:error).foregroundStyle(.orange) }
                    }
                }
            } else {
                ChatTranscript(session:session,store:store).id(session.chat.id)
            }
        }.padding(.horizontal,4)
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

/// A single status row belongs to the active reply. Poll details and internal
/// steps are available on demand without shifting the conversation on every poll.
struct AgentProgress: View {
    let session: TaskSession
    @State private var expanded = false

    private var indicator: some View {
        HStack(spacing:8) {
            ProgressView().controlSize(.small).accessibilityHidden(true)
            Text(verbatim:session.activityTitle).lineLimit(2)
                .accessibilityIdentifier("turn.activity")
        }.font(.callout).foregroundStyle(.secondary)
    }

    var body: some View {
        if session.showsActivity {
            if session.steps.isEmpty && session.progressDetail.isEmpty {
                indicator
            } else {
                DisclosureGroup(isExpanded:$expanded) {
                    if expanded {
                        VStack(alignment:.leading,spacing:5) {
                            ForEach(session.steps.indices,id:\.self) { index in
                                Text(verbatim:"\(index + 1). " + session.steps[index])
                            }
                            if !session.progressDetail.isEmpty {
                                Text(verbatim:session.progressDetail)
                            }
                        }
                        .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        .frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,6)
                    }
                } label: { indicator }
            }
        }
    }
}

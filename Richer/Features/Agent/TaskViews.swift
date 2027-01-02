import QuickLook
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
    @State private var quickLook: URL?
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack {
                ForEach(materials.items.filter { $0.chatReference == nil }) { item in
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
                            if let path = item.localPath {
                                Button("Quick Look") { quickLook = URL(fileURLWithPath:path) }
                                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:path)]) }
                                Divider()
                            }
                            Button("Move left") { materials.move(item.id, by: -1) }
                            Button("Move right") { materials.move(item.id, by: 1) }
                            if item.jpeg == nil || !item.usable {
                                Button("Retry") { materials.load(item, range: item.range) }
                            }
                        }
                }
            }
        }.fixedSize(horizontal: false, vertical: true)
            .quickLookPreview($quickLook)
            .sheet(item: $preview) { item in
                if let data = item.jpeg, item.includeImage, item.usable {
                    ConversationPicture.ImageInspector(data:data)
                } else {
                    MaterialPreview(item: item, materials: materials, codex:codex,agent:agent)
                }
            }
        if let problem = materials.items.first(where: { $0.error != nil || ($0.ready && !$0.usable) }) {
            Text(problem.name + " · " + (problem.error ?? String(localized: "No text detected. Try another selection.")))
                .interfaceFont(.caption).foregroundStyle(.orange).lineLimit(1)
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
        let item = materials.items.first { $0.id == self.item.id } ?? self.item
        VStack(alignment: .leading) {
            Label(item.name, systemImage: item.folder != nil ? "folder" : item.type == "PDF" ? "doc.richtext" : "doc.text").font(
                .title3.weight(.semibold))
            if let format = item.format {
                Text(verbatim: format + " · " + ByteCountFormatter.string(fromByteCount: Int64(item.bytes), countStyle: .file))
                    .interfaceFont(.caption).foregroundStyle(.secondary)
            }
            if let error = item.error { Text(error).foregroundStyle(.orange) }
            if let jpeg = item.jpeg, let image = NSImage(data: jpeg) {
                Image(nsImage: image).resizable().scaledToFit().frame(maxHeight: 180)
                if !item.ready { ProgressView("Recognizing text…") }
                else if !item.includeImage {
                    Text("Text only · Local OCR").font(.caption).foregroundStyle(.secondary)
                    ScrollView { Text(verbatim:item.text).textSelection(.enabled) }
                }
            }
            if item.pages > 1 || item.type == "PDF" {
                if !item.pageInfo.isEmpty { Text(verbatim:item.pageInfo).interfaceFont(.caption).foregroundStyle(.secondary) }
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
            } else if item.jpeg == nil {
                ScrollView {
                    Text(verbatim:item.text).textSelection(.enabled).lineSpacing(3).frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }.background(.background, in: .rect(cornerRadius: 10))
            }
            HStack {
                if item.jpeg == nil || !item.usable {
                    Button("Retry") {
                        materials.load(item, range: item.range)
                        dismiss()
                    }
                }
                Spacer()
                if item.jpeg == nil {
                    Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                }
            }
        }.padding().frame(width: 520, height: 430).richerSurface()
            .overlay(alignment:.topTrailing) {
                if item.jpeg != nil { ImageCloseButton() }
            }
    }
}

/// A drag updates a single one-shot timer. No repeating work remains at rest.
@MainActor final class TranscriptReflow {
    private var timer: Timer?
    private var target: CGFloat = 0
    weak var marker: NSView?

    // A lazy prefix can change its estimated height by several screens at
    // the settled width. Preserve a reader's offset in the last viewport
    // when AppKit would otherwise clamp it all the way to the bottom.
    private func commit(_ width: CGFloat, apply: (CGFloat) -> Void) {
        guard let scroll = marker?.enclosingScrollView, let doc = scroll.documentView else {
            apply(width)
            return
        }
        let clip = scroll.contentView
        let gap = doc.bounds.maxY - clip.bounds.maxY
        let oldWidth = clip.bounds.width
        apply(width)
        guard gap > 1, gap <= clip.bounds.height else { return }
        DispatchQueue.main.async { [weak self, weak scroll, weak doc] in
            guard let self, self.timer == nil, self.target == width, let scroll, let doc,
                  self.marker?.enclosingScrollView === scroll, scroll.documentView === doc else { return }
            scroll.window?.contentView?.layoutSubtreeIfNeeded()
            guard abs(scroll.contentView.bounds.width - oldWidth) > 0.5,
                  doc.bounds.maxY - scroll.contentView.bounds.maxY <= 1 else { return }
            let clip = scroll.contentView
            clip.scroll(to:NSPoint(x:clip.bounds.minX,y:max(0,doc.bounds.maxY - clip.bounds.height - gap)))
            scroll.reflectScrolledClipView(clip)
        }
    }

    func cancel() {
        timer?.invalidate()
        timer = nil
        target = 0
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
                self.commit(self.target,apply:apply)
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
            TranscriptScroll(reflow: reflow, session: session, store: store).equatable()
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
private struct FindMessages: View {
    @Bindable var session: TaskSession
    let jump: (UUID?) -> Void
    @FocusState private var focused: Bool
    @State private var hits: [UUID] = []
    @State private var index = 0

    private func step(_ delta:Int) {
        guard !hits.isEmpty else { return }
        index = (index + delta + hits.count) % hits.count
        jump(hits[index])
    }

    var body: some View {
        HStack {
            TextField("Find in chat",text:$session.findQuery)
                .textFieldStyle(.roundedBorder).focused($focused)
                .onSubmit { step(1) }
                .onExitCommand { session.finding = false }
            Text(hits.isEmpty ? "0" : "\(index + 1)/\(hits.count)").monospacedDigit()
            Button { step(-1) } label: { Image(systemName:"chevron.up") }.help("Previous match")
            Button { step(1) } label: { Image(systemName:"chevron.down") }.help("Next match")
            Button("Done") { session.finding = false }
        }.onAppear { focused = session.requestFindFocus }
        .onChange(of:session.requestFindFocus) { _, value in if value { focused = true } }
        .onChange(of:focused) { _, value in if !value { session.requestFindFocus = false } }
        .task(id:session.findQuery) {
            let text = session.findQuery.trimmingCharacters(in:.whitespacesAndNewlines)
            hits = []
            index = 0
            jump(nil)
            guard !text.isEmpty else { return }
            do {
                try await Task.sleep(for:.milliseconds(120))
                let found = try await ChatSession.find(text,in:session.chat.turns)
                try Task.checkCancellation()
                hits = found
                jump(hits.first)
            } catch {}
        }
    }
}

private struct TranscriptMarker: NSViewRepresentable {
    let reflow: TranscriptReflow
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        reflow.marker = view
        return view
    }
    func updateNSView(_ view:NSView, context:Context) {}
}

struct TranscriptScroll: View, Equatable {
    let reflow: TranscriptReflow
    @Environment(\.compactTranscript) private var compact
    let session: TaskSession
    let store: ProviderStore
    @State private var match: UUID?
    @State private var nearEnd = true
    @State private var atBottom = true

    // Lazy row estimates change as a window reflows. Preserve the bottom only
    // for readers actually there. Streaming keeps its wider follow threshold.
    struct EndPosition: Equatable {
        let pinned: Bool
        let nearby: Bool

        init(gap: CGFloat) {
            pinned = gap <= 1
            nearby = gap <= 48
        }
    }
    @State private var layout = TranscriptLayout()
    @Namespace private var viewport
    @State private var end = UUID()

    static func liveTail(_ turns:[ChatSession.Turn]) -> Int {
        // Keep the bottom anchor outside the lazy stack. A large final answer
        // already fills the viewport. Pinning its predecessor too can shift
        // the anchor when SwiftUI corrects estimated heights on reversal.
        if turns.count > 32, let last = turns.last, last.answer.utf8.count > 4096 { return 1 }
        // Bound the eager layout by content, including in medium-sized chats.
        // A dense pair typically fills the viewport. Tiny exchanges still keep eight rows.
        var bytes = 0
        var count = 0
        for turn in turns.suffix(8).reversed() {
            // A dense table owns a TextKit backing store. Virtualize it
            // as soon as a newer turn can cover the viewport.
            if turns.count > 32 && count > 0 && turn.answer.utf8.count > 4096 { break }
            bytes += turn.answer.utf8.count + turn.question.utf8.count
            // A single lazy row above the eager tail can shift the scroll
            // origin by its entire height when it leaves the viewport.
            let lonePrefix = count == turns.count - 1
            let budget = lonePrefix ? 12000 : 2400
            if count >= 2 && (bytes > budget
                || turn.inputs?.isEmpty == false || turn.pictures?.isEmpty == false) { break }
            count += 1
        }
        return count
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.session === rhs.session && lhs.store === rhs.store && lhs.reflow === rhs.reflow
    }

    var body: some View {
        ScrollViewReader { scroll in
            let transcript = ScrollView {
                VStack(alignment: .leading, spacing: compact ? 12 : 18) {
                    let turns = session.chat.turns
                    // Keep nearby short turns ready for wheel reversals. A single
                    // large answer can already fill several screens.
                    let tail = Self.liveTail(turns)
                    let selectedMatch = match
                    if turns.count > tail {
                        LazyVStack(alignment: .leading, spacing: compact ? 12 : 18) {
                            ForEach(turns.dropLast(tail)) { turn in ChatExchange(turn:turn, matched:selectedMatch == turn.id) }
                        }
                    }
                    let latest = turns.last?.id
                    ForEach(turns.suffix(tail)) { turn in
                        ChatExchange(turn:turn, matched:selectedMatch == turn.id, latest:turn.id == latest)
                    }
                    LiveExchange(session:session,store:store).environment(\.transcriptLayout,nil)
                    TranscriptMarker(reflow:reflow).frame(height:1).allowsHitTesting(false).id(end)
                }
                .environment(\.transcriptLayout,layout)
                .environment(\.historyMedia,session.chat.archive)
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
            VStack(spacing:0) {
                if session.finding {
                    FindMessages(session:session) { id in
                        match = id
                        if let id {
                            nearEnd = false
                            scroll.scrollTo(id,anchor:.top)
                        }
                    }.padding(6).background(.background)
                    .onDisappear { match = nil }
                }
                if #available(macOS 15, *) {
                    transcript
                        .environment(\.deferTranscriptPlots, true)
                        // Only the bottom sentinel is a scroll destination. Avoid
                        // tracking a target ID for every wheel event.
                        .defaultScrollAnchor(.bottom, for:.initialOffset)
                        .defaultScrollAnchor(nearEnd && (atBottom || session.running) ? .bottom : nil, for:.sizeChanges)
                        .onScrollGeometryChange(for: EndPosition.self) { geometry in
                            EndPosition(gap:geometry.contentSize.height - geometry.visibleRect.maxY)
                        } action: { _, value in
                            if atBottom != value.pinned { atBottom = value.pinned }
                            if nearEnd != value.nearby { nearEnd = value.nearby }
                        }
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
            .onChange(of: session.reviewRequest) { _, id in
                guard let id, session.grant?.id == id else { return }
                nearEnd = true
                scroll.scrollTo(end, anchor:.bottom)
            }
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
                        .environment(\.answerLink, OutputLink.action(folder:session.toolRecords.last { $0.outputFolder != nil }?.outputFolder))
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
            if let error = session.error, error != session.chat.turns.last?.failureReason {
                if error.utf8.count > 190 || error.contains("\n") {
                    DisclosureGroup {
                        Text(verbatim:error).interfaceFont(.callout).textSelection(.enabled)
                    } label: {
                        Text(verbatim:String(error.prefix(190).prefix(while:{ !$0.isNewline }))).lineLimit(2)
                    }.foregroundStyle(.orange)
                } else { Text(verbatim:error).foregroundStyle(.orange).textSelection(.enabled) }
            } else if session.status == "Stopped" && session.chat.turns.last?.stopped != true {
                Label("Stopped",systemImage:"stop.circle").interfaceFont(.callout).foregroundStyle(.secondary)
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
                    .interfaceFont(.caption).foregroundStyle(.orange)
            }
            if session.needsReattachment && session.materials.items.isEmpty {
                Label("Reattach files to use their original contents.",systemImage:"paperclip")
                    .interfaceFont(.caption).foregroundStyle(.secondary)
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

extension ChatSession.Turn {
    func highlightedQuestion(accent:Color) -> AttributedString? {
        let text = displayedQuestion
        guard text.utf8.contains(64) else { return nil }
        var result = AttributedString()
        var start = text.startIndex
        for hit in InlineMention.parse(text) {
            let link = references?.first { InlineMention.token($0.title) == hit.text }
            guard link != nil || (agentMention != nil && hit.agent == engine) || workspaceMentions?.contains(hit.text) == true,
                  let range = Range(hit.range,in:text) else { continue }
            result.append(AttributedString(text[start..<range.lowerBound]))
            var value = AttributedString(hit.text)
            value.foregroundColor = accent
            value.inlinePresentationIntent = .stronglyEmphasized
            if let link { value.link = URL(string:"richer-chat:/" + link.id.uuidString) }
            result.append(value)
            start = range.upperBound
        }
        guard start != text.startIndex else { return nil }
        result.append(AttributedString(text[start...]))
        return result
    }
}

// Keep the common row free of file controls. Menu construction and its
// draft/recording subscriptions belong to the menu, not to every scroll tick.
private struct QuestionBubble: View {
    @Environment(InputViewModel.self) private var vm
    @Environment(\.richerPalette) private var palette
    @Environment(\.richerInk) private var ink
    @Environment(\.compactTranscript) private var compact
    @Environment(\.chatTextSize) private var size
    let turn: ChatSession.Turn
    var matched = false

    private var question: some View {
        Group {
            if let rich = turn.highlightedQuestion(accent:Color(nsColor:palette.paint.accent)) {
                Text(rich).environment(\.openURL,OpenURLAction { url in
                    guard let link = turn.references?.first(where:{ $0.id.uuidString == url.lastPathComponent }) else { return .discarded }
                    vm.openReference(link.id)
                    return .handled
                })
            } else {
                Text(verbatim:turn.displayedQuestion)
            }
        }.foregroundStyle(ink).font(.system(size:CGFloat(size))).textSelection(.enabled)
    }

    var body: some View {
        Group {
            if turn.inputs == nil && turn.fileReferences == nil && turn.attachments.isEmpty {
                question
            } else {
                VStack(alignment:.trailing,spacing:5) {
                    QuestionFiles(turn:turn)
                    if !turn.question.isEmpty || turn.agentMention != nil { question }
                }
            }
        }
        .padding(.horizontal, compact ? 10 : 13).padding(.vertical, compact ? 6 : 9)
        .background {
            if palette == .linen && !matched {
                Capsule().fill(Color.accentColor).frame(width:3).frame(maxWidth:.infinity,alignment:.trailing)
            } else {
                RoundedRectangle(cornerRadius:min(16,palette.corner),style:.continuous)
                    .fill(Color.accentColor.opacity(matched ? 0.28 : 0.12))
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing).padding(.leading, 40)
        .contextMenu { QuestionCommands(turn:turn) }
    }
}

private struct QuestionCommands: View {
    @Environment(InputViewModel.self) private var vm
    let turn:ChatSession.Turn

    var body: some View {
        let question = turn.question
        let answer = turn.answer
        if !question.isEmpty || turn.agentMention != nil {
            Button("Copy input") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(turn.displayedQuestion,forType:.string)
            }
        }
        if !question.isEmpty {
            if vm.pluginHost != nil {
                Button("Schedule task…") {
                    var draft = Schedule(prompt:question,telegram:vm.pluginHost?.telegram.defaultScheduleDelivery == true)
                    draft.agent = (vm.session.override?.kind.engine ?? .richer).rawValue
                    vm.requestedSchedule = draft
                }
            }
            if !answer.isEmpty {
                BranchCommands(vm:vm,id:turn.id,answer:answer)
                Button("Edit as follow-up") { vm.editDraft(question) }
                    .disabled(vm.hasDraft || vm.isRecording)
                Button("Copy & Close") {
                    NSPasteboard.general.clearContents()
                    if NSPasteboard.general.setString(answer,forType:.string) { vm.hide() }
                }
            }
        }
    }
}

struct SentAttachments: View {
    let session: TaskSession

    var body: some View {
        let groups = session.chat.turns.reversed().filter(\.hasSources)
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Text("Attachments").interfaceFont(.headline)
                Spacer()
                Image(systemName:"info.circle").foregroundStyle(.secondary)
                    .help("Removing an attachment excludes it from future requests here. Original files and previous messages stay intact. External agents keep their own history.")
            }
            let rows = ForEach(groups) { turn in
                if groups.count > 1 {
                    Divider()
                    Text(verbatim:turn.question.isEmpty ? turn.attribution : turn.question)
                        .interfaceFont(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                QuestionFiles(turn:turn,managing:true)
            }
            // Size short lists to their rows. Bound the work before measuring a long chat.
            if groups.count <= 4 && groups.reduce(0, { $0 + $1.attachments.count + ($1.inputs?.count ?? 0) }) <= 8 {
                ViewThatFits(in:.vertical) {
                    VStack(alignment:.leading,spacing:8) { rows }.fixedSize(horizontal:false,vertical:true)
                    ScrollView { VStack(alignment:.leading,spacing:8) { rows } }
                }.frame(maxHeight:260)
            } else {
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:8) { rows }.padding(.vertical,3)
                }.frame(height:260)
            }
        }.padding(14).frame(width:380)
    }
}

private struct QuestionFiles: View {
    let turn: ChatSession.Turn
    var managing = false

    @ViewBuilder private func row(_ name:String, path:String?, source:ChatSession.Attachment?, content:Bool) -> some View {
        let range = turn.readRanges?.first { $0.hasPrefix(name + " · ") }
        HStack {
            if let path {
                Button { OriginalAttachment.open(path) } label: {
                    Label(name,systemImage:"paperclip").lineLimit(1).truncationMode(.middle)
                }.buttonStyle(.link).help(range.map { path + "\n" + $0 } ?? path)
            } else {
                Label(name,systemImage:"paperclip").foregroundStyle(.secondary).lineLimit(1)
            }
            if managing {
                Spacer()
                if let source {
                    if !content { Text("File name only").interfaceFont(.caption).foregroundStyle(.secondary) }
                    RemoveAttachmentAction(turnID:turn.id,source:source)
                        .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                        .frame(width:22,height:22).help("Remove from context")
                } else {
                    Text("Removed from context").interfaceFont(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .interfaceFont(managing ? .callout : .caption)
        .contextMenu {
            if let source { RemoveAttachmentAction(turnID:turn.id,source:source) }
            if let path {
                Button("Reveal in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:path)])
                }
            }
        }
    }

    var body: some View {
        let saved = turn.savedImageNames
        if let inputs = turn.inputs {
            ForEach(inputs.indices, id: \.self) { i in
                let input = inputs[i]
                if managing {
                    let names = turn.imageNames ?? Array(saved)
                    let name = names.indices.contains(i) ? names[i] : String(localized:"Image")
                    row(name,path:input.localPath,source:.image(i),content:true)
                } else {
                    ConversationPicture(data:input.data,input:true,localPath:input.localPath,
                                        removal:RemoveAttachmentAction(turnID:turn.id,source:.image(i)),key:turn.id.uuidString + "/i/\(i)")
                    if input.ocrOnly { Text("OCR only").interfaceFont(.caption).foregroundStyle(.secondary) }
                }
            }
        }
        let paths = (turn.fileReferences ?? []).filter { path in !(turn.inputs?.contains { $0.localPath == path } ?? false) }
        ForEach(paths.indices, id: \.self) { index in
            let path = paths[index]
            row((path as NSString).lastPathComponent,path:path,source:turn.retains(path) ? .file(path) : nil,
                content:turn.liveExcerpts?.contains { $0.source == .file(path) } == true)
        }
        ForEach(0..<(turn.attachments.count - saved.count),id:\.self) { i in
            let name = turn.attachments[i]
            if !(turn.fileReferences ?? []).contains(where:{ ($0 as NSString).lastPathComponent == name }) {
                row(name,path:nil,source:turn.excludedNames?.contains(i) == true ? nil : .name(i),content:false)
            }
        }
    }
}

struct ReplyTime: View {
    let date:Date

    var body: some View {
        let calendar = Calendar.current
        let style:Date.FormatStyle.DateStyle = calendar.isDateInToday(date) ? .omitted : .numeric
        Text(verbatim:date.formatted(date:style,time:.shortened))
            .interfaceFont(.caption).foregroundStyle(.secondary).monospacedDigit()
            .lineLimit(1).fixedSize()
            .help(date.formatted(date:.long,time:.standard))
    }
}

struct AnswerActions: View {
    let answer: String
    private let detail: String?
    private let finishedAt: Date?
    private let usage: RunUsage?
    private let menu: ReplyTarget?

    init(answer:String,turn:ChatSession.Turn? = nil,showActions:Bool = true,lookupTime:Date? = nil) {
        finishedAt = turn?.finishedAt ?? lookupTime
        self.answer = answer
        detail = turn?.attribution
        usage = turn?.usage
        menu = showActions ? turn.map { ReplyTarget(id:$0.id,question:$0.question,skillID:$0.skillID) } : nil
    }

    @State private var copied = false

    @discardableResult private func copyAnswer() -> Bool {
        NSPasteboard.general.clearContents()
        copied = NSPasteboard.general.setString(answer,forType:.string)
        return copied
    }

    // Bound worst-case diff cost for large pastes. No work during streaming.
    static func comparison(_ before:String,_ after:String) -> AttributedString {
        guard before.utf8.count + after.utf8.count < 4000 else {
            return AttributedString(before + "\n\n→\n\n" + after)
        }
        let a = Array(before), b = Array(after)
        let diff = b.difference(from:a)
        var removed = Set<Int>(), added = Set<Int>()
        for change in diff {
            switch change {
            case .remove(let i,_,_): removed.insert(i)
            case .insert(let i,_,_): added.insert(i)
            }
        }
        var i = 0, j = 0, result = AttributedString()
        while i < a.count || j < b.count {
            if removed.contains(i) {
                var part = AttributedString(String(a[i]))
                part.strikethroughStyle = .single
                part.foregroundColor = Color.red
                result += part
                i += 1
            } else if added.contains(j) {
                var part = AttributedString(String(b[j]))
                part.foregroundColor = Color.green
                part.underlineStyle = .single
                result += part
                j += 1
            } else {
                let start = j
                repeat { i += 1; j += 1 } while j < b.count && !removed.contains(i) && !added.contains(j)
                result += AttributedString(String(b[start..<j]))
            }
        }
        return result
    }

    var body: some View {
        HStack(spacing:6) {
            if !answer.isEmpty {
                Button {
                    copyAnswer()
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
            if let turn = menu, !answer.isEmpty {
                ReplyMenu(turn:turn,answer:answer,copyAnswer:copyAnswer)
            }
            if let detail {
                Text(verbatim: detail).interfaceFont(.caption).lineLimit(1).truncationMode(.middle)
                    .help(detail + (usage.map { "\n" + $0.summary } ?? "")).accessibilityLabel(Text(verbatim: detail))
            }
            if let finishedAt {
                if detail != nil { Text("·").interfaceFont(.caption) }
                ReplyTime(date:finishedAt)
            }
        }.labelStyle(.iconOnly).buttonStyle(.borderless)
            .foregroundStyle(.secondary)
    }
}

private struct ReplyTarget {
    let id: UUID
    let question: String
    let skillID: String
}

private struct BranchCommands: View {
    let vm:InputViewModel
    let id:UUID
    let answer:String

    var body: some View {
        Button("Quote and ask") {
            let view = NSApp.keyWindow?.firstResponder as? NSTextView
            if let view, !view.isEditable, view.selectedRange().length > 0,
               let range = Range(view.selectedRange(), in:view.string), answer.contains(view.string[range]) {
                vm.quoteAnswer(String(view.string[range]))
            } else { vm.quoteAnswer(answer) }
        }.disabled(vm.isRecording)
        if let turn = vm.session.chat.turns.first(where:{ $0.id == id }), !turn.question.isEmpty {
            Button("Edit in new chat") { vm.branchQuestion?(id,nil,false) }
                .disabled(vm.executing || vm.isRecording)
            if turn.canRegenerateText, !vm.session.privateTools,
               turn.skillID == Skill.free.id || vm.library.list.contains(where:{ $0.id == turn.skillID && $0.enabled }) {
                Menu("Answer again in new chat") {
                    Button("Current model") { vm.branchQuestion?(id,nil,true) }
                    ForEach(vm.providerStore.providers.filter { $0.kind.isRicherConnection }) { provider in
                        Menu(provider.label) {
                            ForEach(provider.modelChoices,id:\.self) { model in
                                Button(model) {
                                    var target = provider
                                    target.defaultModel = model
                                    vm.branchQuestion?(id,target,true)
                                }
                            }
                        }
                    }
                }.disabled(vm.executing || vm.isRecording)
            }
        }
    }
}

private struct ReplyMenu: View {
    let turn: ReplyTarget
    let answer: String
    let copyAnswer: () -> Bool
    @Environment(InputViewModel.self) private var vm
    @State private var changes = false
    @State private var fallback = false

    @ViewBuilder private func actions(for turn:ReplyTarget) -> some View {
        BranchCommands(vm:vm,id:turn.id,answer:answer)
        if !vm.session.temporary {
            Button("Share conversation") { vm.shareConversation(turn.id) }
        }
        Button("Copy & Close") { if copyAnswer() { vm.hide() } }
        if !turn.question.isEmpty {
            Button("Edit as follow-up") { vm.editDraft(turn.question) }
                .disabled(vm.hasDraft || vm.isRecording)
            if turn.skillID == "refine" {
                Button("Show changes") { changes = true }
            }
        }
    }

    var body: some View {
        if let target = vm.selectionTarget, vm.session.chat.turns.first?.id == turn.id, !vm.executing {
            Button("Replace") {
                if target.replace(answer,original:turn.question) {
                    vm.selectionTarget = nil
                    vm.hide()
                } else { fallback = true }
            }.foregroundStyle(.tint)
            .alert("Couldn’t verify the original selection",isPresented:$fallback) {
                Button("Copy result") { _ = copyAnswer() }
                Button("Cancel",role:.cancel) {}
            } message: { Text("Select the text again or copy this answer and paste it yourself.") }
        }
        WindowMenu { actions(for:turn) } label: { Label("More actions",systemImage:"ellipsis") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("More actions")
            .popover(isPresented:$changes) {
                ScrollView {
                    Text(AnswerActions.comparison(turn.question,answer)).textSelection(.enabled)
                        .frame(maxWidth:.infinity,alignment:.leading).padding()
                }.frame(width:400,height:240)
            }
    }
}

private struct TranscriptBottom: PreferenceKey {
    static let defaultValue = CGFloat.zero
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

private struct RecordedTools: View {
    let records: [ChatSession.ToolRecord]
    let elapsed: Int?
    let usage: RunUsage?
    @State private var showingTools = false

    var body: some View {
        DisclosureGroup("Tool activity (\(records.count))" + (elapsed.map { " · \($0)s" } ?? ""),isExpanded:$showingTools) {
            if showingTools {
                if let usage { Text(verbatim:usage.summary).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading) }
                ForEach(records.indices,id:\.self) { index in
                    let record = records[index]
                    HStack {
                        Image(systemName:["completed","verified"].contains(record.status) ? "checkmark.circle" : "exclamationmark.circle")
                        Text(verbatim:record.name).textSelection(.enabled)
                        Text(LocalizedStringKey(record.status)).foregroundStyle(.secondary)
                        if let mode = record.approval { Text(LocalizedStringKey(mode)) }
                        if let ms = record.durationMS { Text(verbatim:"\(ms) ms").monospacedDigit() }
                        if let id = record.runID {
                            Text(verbatim:id).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(id,forType:.string)
                            } label: { Image(systemName:"doc.on.doc") }.buttonStyle(.plain).help("Copy task ID")
                        }
                    }.frame(maxWidth:.infinity,alignment:.leading)
                }
            }
        }.interfaceFont(.caption).foregroundStyle(.secondary)
    }
}

private struct ChatSources: View {
    @Environment(InputViewModel.self) private var vm
    let sources: ChatSession.Sources

    private func link(_ item:ChatSession.Link) -> some View {
        Button { vm.openReference(item.id) } label: {
            Label { Text(verbatim:item.title).lineLimit(1) } icon: { Image(systemName:"bubble.left") }
        }.help(item.title)
    }

    var body: some View {
        let opened = !sources.opened.isEmpty
        let primary = opened ? sources.opened : sources.matches
        VStack(alignment:.leading,spacing:5) {
            Text(opened ? "Chats read" : "Matching chats").foregroundStyle(.secondary)
            ForEach(primary.prefix(2)) { item in link(item).buttonStyle(.link) }
            if primary.count > 2 || (opened && !sources.matches.isEmpty) {
                Menu {
                    ForEach(primary.dropFirst(2)) { item in link(item) }
                    if opened && !sources.matches.isEmpty {
                        Section("Matching chats") {
                            ForEach(sources.matches) { item in link(item) }
                        }
                    }
                } label: { Text("More chats…") }
                .menuStyle(.borderlessButton).fixedSize()
            }
        }.interfaceFont(.callout)
    }
}

private struct ChatExchange: View {
    let turn: ChatSession.Turn
    let matched: Bool
    var latest = false

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let date = turn.scheduledAt {
                Label(date.formatted(date:.abbreviated,time:.standard),systemImage:"clock")
                    .interfaceFont(.caption).foregroundStyle(.secondary).frame(maxWidth:.infinity)
            }
            QuestionBubble(turn:turn,matched:matched)
            if let records = turn.tools, !records.isEmpty {
                RecordedTools(records:records,elapsed:turn.elapsedSeconds,usage:turn.usage)
            }
            if !turn.answer.isEmpty || turn.pictures?.isEmpty == false {
                AnswerContent(answer:turn.answer, images:turn.pictures ?? [],
                              parts:turn.textParts, streaming:false,turnID:turn.id).lineSpacing(4)
                    .environment(\.answerLink, OutputLink.action(folder:turn.outputDirectory, turn:turn))
            }
            if let reason = turn.failureReason {
                Label { Text(verbatim:"Failed · " + reason).textSelection(.enabled) } icon: { Image(systemName:"exclamationmark.triangle") }
                    .interfaceFont(.callout).foregroundStyle(.orange)
            } else if turn.stopped == true {
                Label("Stopped",systemImage:"stop.circle").interfaceFont(.callout).foregroundStyle(.secondary)
            }
            if let records = turn.tools, records.contains(where:ScheduleReceipt.matches) {
                ScheduleReceipt(records:records)
            }
            if let sources = turn.sources { ChatSources(sources:sources) }
            if let folder = turn.outputDirectory {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([folder])
                } label: {
                    Label("Show temporary folder in Finder",systemImage:"folder")
                }.buttonStyle(.link).interfaceFont(.callout)
            }
            if turn.stopped != true || !turn.answer.isEmpty || turn.pictures?.isEmpty == false {
                AnswerActions(answer:turn.answer,turn:turn,showActions:latest || turn.skillID == "refine")
            }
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
                        if !session.output.isEmpty { AnswerActions(answer:session.output,lookupTime:session.lookupTime) }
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
            Label("Request preview", systemImage: "doc.text.magnifyingglass").interfaceFont(.title2).fontWeight(.semibold)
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
            Text(session.startedAt,style:.timer).monospacedDigit().fixedSize().interfaceFont(.caption)
        }.interfaceFont(.callout).foregroundStyle(.secondary)
    }

    var body: some View {
        if session.showsActivity || !session.steps.isEmpty {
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
                        .interfaceFont(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        .frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,6)
                    }
                } label: { indicator }
                if !expanded, let latest = session.steps.last, latest != session.activityTitle {
                    Text(verbatim:latest).interfaceFont(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
        }
    }
}

import SwiftUI

enum ChatText {
    // Preserve the existing answer preference when upgrading.
    static let sizeKey = "richer.answerSize"
    static let defaultSize = 13
    static let range = 10...22
}

// Observe defaults at each window root, not once per message and table block.
private enum TextSizeKey: EnvironmentKey { static let defaultValue = ChatText.defaultSize }
private enum AutomaticAnswerKey: EnvironmentKey { static let defaultValue = true }
extension EnvironmentValues {
    // Hosts can resolve relative destinations. Standalone Markdown never
    // delegates non-web schemes to the system.
    @Entry var answerLink = OpenURLAction { url in
        ["http", "https"].contains(url.scheme?.lowercased() ?? "") ? .systemAction : .discarded
    }

    var chatTextSize: Int {
        get { self[TextSizeKey.self] }
        set { self[TextSizeKey.self] = newValue }
    }
    var automaticAnswer: Bool {
        get { self[AutomaticAnswerKey.self] }
        set { self[AutomaticAnswerKey.self] = newValue }
    }
}

enum AnswerFormat {
    case plain, rich(AttributedString), code(String), blocks([MarkdownBlock])

    static func detect(_ source: String, size: Int = ChatText.defaultSize) async -> AnswerFormat {
        parse(source,size:size)
    }

    nonisolated static func parse(_ source: String, size: Int) -> AnswerFormat {
        guard !Task.isCancelled else { return .plain }
        let text = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= 256_000 else { return .plain }
        if text.first == "{" || text.first == "[" {
            // Never reserialize numbers, reorder keys or lose duplicate fields.
            if (try? JSONSerialization.jsonObject(with: Data(text.utf8))) != nil { return .code(source) }
        }
        if let blocks = MarkdownBlock.parse(source,size:size) { return .blocks(blocks) }
        if ["import ", "func ", "def ", "class ", "const ", "function ", "SELECT ", "#!","<?xml", "<!DOCTYPE", "<html"].contains(where: text.hasPrefix)
            || (text.hasPrefix("<") && text.hasSuffix(">")) { return .code(source) }
        // Do not fetch embedded resources or hide HTML / links in a Markdown preview.
        if text.contains("![") || text.contains("://") && !text.contains("](") && !text.contains("\n") { return .plain }
        if let inline = MathText.inline(source,size:size) {
            return .blocks([.inline(inline)])
        }
        guard text.rangeOfCharacter(from: CharacterSet(charactersIn: "*_~#[]>`|-+")) != nil
            || text.range(of: #"(?m)^\s*\d+\.\s"#, options: .regularExpression) != nil else { return .plain }
        if let styled = MarkdownAnswer.parse(source, size: size) { return .rich(styled) }
        return .plain
    }
}

struct AnswerView: View {
    let source: String
    var streaming = false
    @Environment(\.automaticAnswer) private var automatic

    @Environment(\.transcriptLayout) private var layout

    private var completedBlocks: [AnswerTable.Block]? {
        guard automatic else { return nil }
        if let layout { return layout.parsedBlocks(source) }
        return AnswerTable.blocks(source)
    }

    var body: some View {
        if streaming && automatic {
            LiveAnswer(source:source)
        } else {
            AnswerBlocks(source:source, streaming:streaming, blocks:completedBlocks)
        }
    }
}

private struct LiveAnswer: View {
    let source: String
    @State private var parser = AnswerTable.Stream()
    @State private var stream = MarkdownStream()
    @Environment(\.chatTextSize) private var size

    var body: some View {
        let snapshot = stream.read(source)
        VStack(alignment:.leading,spacing:10) {
            ForEach(snapshot.completed.indices,id:\.self) { index in
                StableMarkdown(source:snapshot.completed[index]).equatable()
            }
            if let language = snapshot.fence {
                if ["svg","mermaid"].contains(language.lowercased()) {
                    Label("Drawing chart…",systemImage:"chart.xyaxis.line").foregroundStyle(.secondary)
                } else {
                    StreamingText(text:snapshot.tail,size:size,code:true)
                        .padding(10).background(Color.primary.opacity(0.04),in:.rect(cornerRadius:9))
                }
            } else if !snapshot.tail.isEmpty {
                AnswerBlocks(source:snapshot.tail, streaming:true, blocks:parser.blocks(snapshot.tail))
            }
        }
    }
}

private struct AnswerBlocks: View {
    @Environment(\.answerLink) private var answerLink
    let source: String
    let streaming: Bool
    let blocks: [AnswerTable.Block]?
    @Environment(\.chatTextSize) private var size

    var body: some View {
        if let blocks {
            // The transcript virtualizes turns. Nested lazy stacks estimate each
            // block's height independently and can leave the viewport empty.
            VStack(alignment: .leading, spacing: 12) {
                ForEach(blocks.indices, id: \.self) { i in
                    switch blocks[i] {
                    case .prose(let text):
                        AnswerParagraph(source: text, streaming: streaming && i == blocks.count - 1)
                    case .table(let table):
                        TableCard(table: table, size: size).equatable()
                    }
                }
            }
            .environment(\.openURL, answerLink)
        } else { AnswerParagraph(source: source, streaming: streaming) }
    }
}

private struct AnswerParagraph: View {
    @Environment(\.answerLink) private var answerLink
    let source: String
    var streaming: Bool = false
    @Environment(\.automaticAnswer) private var automatic
    @Environment(\.chatTextSize) private var size
    @Environment(\.transcriptLayout) private var layout
    var body: some View {
        Group {
            if streaming && source.utf8.count > 512 {
                StreamingText(text: source, size: size).frame(maxWidth:820, alignment:.leading)
            } else if streaming || !automatic {
                Text(verbatim: source).frame(maxWidth:820,alignment:.leading)
            } else {
                if let cached = layout?.prepared(source,size:size) {
                    AnswerBody(source:source,format:cached)
                } else {
                    DeferredParagraph(source:source,size:size,layout:layout)
                }
            }
        }
        .font(.system(size: CGFloat(size)))
        .environment(\.openURL, answerLink)
    }
}

// A completed cache hit needs no per-row State slot, retained render key or task.
private struct DeferredParagraph: View {
    let source: String
    let size: Int
    let layout: TranscriptLayout?
    private struct RenderKey: Equatable {
        let source: String
        let size: Int
    }
    @State private var rendered: (key: RenderKey, format: AnswerFormat)?


    var body: some View {
        let key = RenderKey(source:source,size:size)
        if let rendered, rendered.key == key {
            AnswerBody(source:source,format:rendered.format)
        } else {
            AnswerBody(source:source,format:.plain)
                .task(id:key) {
                    let next = await AnswerFormat.detect(source,size:size)
                    guard !Task.isCancelled else { return }
                    layout?.insert(next,for:source,size:size)
                    rendered = (key,next)
                }
        }
    }
}

struct AnswerBody: View {
    @Environment(\.chatTextSize) private var size
    let source: String
    let format: AnswerFormat

    var body: some View {
        switch format {
        case .plain: Text(verbatim: source).frame(maxWidth:820,alignment:.leading)
        case .rich(let text): Text(text).frame(maxWidth:820,alignment:.leading)
        case .code(let code):
            CodePanel(language:"",code:code,highlight:nil)
        case .blocks(let blocks):
            VStack(alignment:.leading,spacing:10) {
                ForEach(blocks.indices,id:\.self) { index in
                    switch blocks[index] {
                    case .prose(let text): Text(text).frame(maxWidth:820,alignment:.leading)
                    case .code(let language,let code,let style):
                        CodePanel(language:language,code:code,highlight:style)
                    case .diagram(let graph,let raw):
                        FlowCanvas(graph:graph).contextMenu { CopyCode(code:raw) }
                    case .inline(let math): math.text
                    case .equation(let latex,let raw):
                        if let typeset = MathText.layout(latex,size:size,display:true) {
                            let image = Image(nsImage:typeset.image).renderingMode(.template).padding(4)
                            ViewThatFits(in:.horizontal) {
                                image.fixedSize()
                                ScrollView(.horizontal) { image.fixedSize() }
                            }
                            .frame(maxWidth:.infinity).contextMenu { CopyCode(code:raw) }
                        } else {
                            Text(verbatim:raw)
                        }
                    case .svg(let raw): SafeVector(source:raw)
                    }
                }
            }
        }
    }
}

private struct CopyCode: View {
    let code:String
    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(code,forType:.string)
        } label: {
            Label("Copy code",systemImage:"doc.on.doc")
        }.help("Copy code")
    }
}

private struct CodePanel: View {
    let language:String
    let code:String
    let highlight:AttributedString?
    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            if !language.isEmpty {
                HStack {
                    Text(verbatim:language).lineLimit(1)
                    Spacer()
                    CopyCode(code:code).labelStyle(.iconOnly).buttonStyle(.borderless)
                }.font(.caption).foregroundStyle(.secondary)
            }
            (highlight.map { Text($0) } ?? Text(verbatim:code)).monospaced()
        }.padding(10)
            .frame(maxWidth:.infinity,alignment:.leading)
            .background(Color.primary.opacity(0.04),in:.rect(cornerRadius:9))
            .contextMenu { CopyCode(code:code) }
    }
}

private struct SafeVector: View {
    let source:String
    @State private var image:CGImage?
    @State private var failed = false
    var body: some View {
        Group {
            if let image { Image(decorative:image,scale:2).resizable().scaledToFit().background(.white) }
            else if failed { CodePanel(language:"svg",code:source,highlight:nil) }
            else { ProgressView().controlSize(.small) }
        }.contextMenu { CopyCode(code:source) }
        .task(id:source) {
            image = nil
            failed = false
            let result = await VectorPreview.render(source,size:2048)
            guard !Task.isCancelled else { return }
            image = result
            failed = result == nil
        }
    }
}

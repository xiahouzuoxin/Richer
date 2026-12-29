import SwiftUI
import UniformTypeIdentifiers

enum ChatText {
    // Preserve the existing answer preference when upgrading.
    static let sizeKey = "richer.answerSize"
    static let defaultSize = 16
}

// Observe defaults at each window root, not once per message and table block.
private enum TextSizeKey: EnvironmentKey { static let defaultValue = ChatText.defaultSize }
private enum AutomaticAnswerKey: EnvironmentKey { static let defaultValue = true }
extension EnvironmentValues {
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
    case plain, rich(AttributedString), code(String)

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
        if text.hasPrefix("```"), text.hasSuffix("```"), let start = text.firstIndex(of: "\n") {
            let body = text[text.index(after: start)...]
            if body.count >= 3, !body.dropLast(3).contains("```") {
                return .code(String(body.dropLast(3).dropLast(body.dropLast(3).last == "\n" ? 1 : 0)))
            }
        }
        if ["import ", "func ", "def ", "class ", "const ", "function ", "SELECT ", "#!","<?xml", "<!DOCTYPE", "<html"].contains(where: text.hasPrefix)
            || (text.hasPrefix("<") && text.hasSuffix(">")) { return .code(source) }
        // Do not fetch embedded resources or hide HTML / links in a Markdown preview.
        if text.contains("![") || text.contains("://") && !text.contains("](") && !text.contains("\n") { return .plain }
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

    var body: some View {
        AnswerBlocks(source:source, streaming:true, blocks:parser.blocks(source))
    }
}

private struct AnswerBlocks: View {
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
            .environment(\.openURL, OpenURLAction { url in
                ["http", "https"].contains(url.scheme?.lowercased() ?? "") ? .systemAction : .discarded
            })
        } else { AnswerParagraph(source: source, streaming: streaming) }
    }
}

private struct AnswerParagraph: View {
    let source: String
    var streaming: Bool = false
    @Environment(\.automaticAnswer) private var automatic
    @Environment(\.chatTextSize) private var size
    @Environment(\.transcriptLayout) private var layout
    private struct RenderKey: Equatable {
        let source: String
        let size: Int
    }
    @State private var rendered: (key: RenderKey, format: AnswerFormat)?

    var body: some View {
        Group {
            if streaming && source.utf8.count > 512 {
                StreamingText(text: source, size: size).frame(maxWidth: .infinity, alignment: .leading)
            } else if streaming || !automatic {
                Text(verbatim: source)
            } else {
                let key = RenderKey(source: source, size: size)
                if let rendered, rendered.key == key {
                    AnswerBody(source: source, format: rendered.format)
                } else if let cached = layout?.prepared(source,size:size) {
                    AnswerBody(source:source,format:cached)
                } else {
                    AnswerBody(source: source, format: .plain)
                        .task(id: key) {
                            let next = await AnswerFormat.detect(source, size: size)
                            if !Task.isCancelled {
                                layout?.insert(next,for:source,size:size)
                                rendered = (key, next)
                            }
                        }
                }
            }
        }
        .font(.system(size: CGFloat(size)))
        .frame(maxWidth: 820, alignment:.leading)
        .environment(\.openURL, OpenURLAction { url in
            ["http", "https"].contains(url.scheme?.lowercased() ?? "") ? .systemAction : .discarded
        })
    }
}

private struct AnswerBody: View {
    let source: String
    let format: AnswerFormat

    var body: some View {
        switch format {
        case .plain: Text(verbatim: source)
        case .rich(let text): Text(text)
        case .code(let code):
            Text(verbatim: code).monospaced().padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.055), in: .rect(cornerRadius: 9))
        }
    }
}

@MainActor enum AnswerImage {
    static func send(_ png: Data, save: Bool) throws {
        if save {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.png]
            panel.nameFieldStringValue = "Richer.png"
            guard panel.runModal() == .OK, let url = panel.url else { return }
            try png.write(to: url, options: .atomic)
        } else {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setData(png, forType: .png)
        }
    }
}

enum OutputPicture {
    // No remote image loads. Accept only a bounded local raster.
    nonisolated static func inline(_ value: String) -> Data? {
        guard value.hasPrefix("data:image/"), let comma = value.prefix(50).firstIndex(of: ","),
              value[..<comma].hasSuffix(";base64") else { return nil }
        return decode(String(value[value.index(after: comma)...]))
    }
    nonisolated static func decode(_ value: String) -> Data? {
        guard value.utf8.count <= 16_000_000, let bytes = Data(base64Encoded: value) else { return nil }
        return raster(bytes)
    }
    nonisolated static func raster(_ bytes: Data) -> Data? {
        guard let src = CGImageSourceCreateWithData(bytes as CFData, nil),
              let type = CGImageSourceGetType(src) as String?, ["public.png", "public.jpeg", "org.webmproject.webp"].contains(type),
              let bitmap = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 3072
              ] as CFDictionary) else { return nil }
        return NSBitmapImageRep(cgImage: bitmap).representation(using: .png, properties: [:])
    }
}

import SwiftUI
import UniformTypeIdentifiers

enum AnswerFormat {
    case plain, rich(AttributedString), code(String), table([[String]])

    static func detect(_ source: String) async -> AnswerFormat {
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
        if text.contains("|"), !text.contains("\\|") {
            let lines = text.components(separatedBy: .newlines)
            if (3...101).contains(lines.count) {
                var rows = lines.map { line in
                    line.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "|"))
                        .split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
                }
                if (2...8).contains(rows[0].count), rows.allSatisfy({ $0.count == rows[0].count }),
                    rows[1].allSatisfy({ $0.range(of: "^:?-{3,}:?$", options: .regularExpression) != nil })
                {
                    rows.remove(at: 1)
                    return .table(rows)
                }
            }
        }
        // Do not fetch embedded resources or hide HTML / links in a Markdown preview.
        if text.contains("![") || text.contains("://") && !text.contains("](") && !text.contains("\n") { return .plain }
        guard text.rangeOfCharacter(from: CharacterSet(charactersIn: "*_~#[]>`|-+")) != nil
            || text.range(of: #"(?m)^\s*\d+\.\s"#, options: .regularExpression) != nil else { return .plain }
        if let styled = await MarkdownAnswer.render(source) { return .rich(styled) }
        return .plain
    }
}

struct AnswerView: View {
    let source: String
    var streaming: Bool = false
    @AppStorage("richer.markdown") private var automatic = true
    @AppStorage("richer.answerSize") private var size = 16
    @State private var format: AnswerFormat = .plain

    var body: some View {
        Group {
            if streaming || !automatic {
                Text(verbatim: source)
            } else {
                AnswerBody(source: source, format: format)
                    .task(id: source) {
                        let next = await AnswerFormat.detect(source)
                        if !Task.isCancelled { format = next }
                    }
            }
        }
        .font(.system(size: CGFloat(size)))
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
        case .table(let rows):
            Grid(alignment: .topLeading, horizontalSpacing: 12, verticalSpacing: 6) {
                ForEach(rows.indices, id: \.self) { i in
                    GridRow {
                        ForEach(rows[i].indices, id: \.self) { j in
                            Text(verbatim: rows[i][j]).fontWeight(i == 0 ? .semibold : .regular)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if i == 0 { Divider().gridCellUnsizedAxes(.horizontal) }
                }
            }.padding(10).background(Color.primary.opacity(0.045), in: .rect(cornerRadius: 9))
        }
    }
}

@MainActor enum AnswerImage {
    static func png(_ text: String, automatic: Bool, size: Int, scheme: ColorScheme) async throws -> Data {
        let format: AnswerFormat = automatic ? await AnswerFormat.detect(text) : .plain
        let content = AnswerBody(source: text, format: format)
            .font(.system(size: CGFloat(size))).lineSpacing(4).foregroundStyle(.primary)
            .frame(minWidth: 180, maxWidth: 624, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            .padding(28).background(scheme == .dark ? Color(white: 0.12) : .white)
            .environment(\.colorScheme, scheme)
        let renderer = ImageRenderer(content: content)
        renderer.proposedSize = ProposedViewSize(width: min(624, max(180, CGFloat(text.count) * CGFloat(size))), height: nil)
        // Check the proposed size before allocating a full-resolution canvas.
        var height: CGFloat = 0
        renderer.render { size, _ in height = size.height }
        guard height > 0, height <= 10000 else { throw TaskIssue(String(localized: "Answer too long for one image.")) }
        renderer.scale = height > 3200 ? 1 : 2
        guard let image = renderer.cgImage,
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        else { throw TaskIssue(String(localized: "Could not create image.")) }
        return data
    }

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

struct AnswerExport: View {
    let answer: String
    @AppStorage("richer.markdown") private var automatic = true
    @AppStorage("richer.answerSize") private var size = 16
    @Environment(\.colorScheme) private var scheme
    @State private var working = false

    var body: some View {
        Menu {
            Button("Copy as image") { export(false) }
            Button("Save as PNG…") { export(true) }
        } label: { Image(systemName: "photo") }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().disabled(working)
        .help("Export answer as image")
    }

    private func export(_ save: Bool) {
        working = true
        Task {
            defer { working = false }
            do {
                let data = try await AnswerImage.png(answer, automatic: automatic, size: size, scheme: scheme)
                try AnswerImage.send(data, save: save)
            } catch { NSApp.presentError(error) }
        }
    }
}

struct OutputPicture: View {
    let data: Data

    // No remote image loads. Accept only a bounded local raster.
    nonisolated static func inline(_ value: String) -> Data? {
        guard value.hasPrefix("data:image/"), let comma = value.prefix(50).firstIndex(of: ","),
              value[..<comma].hasSuffix(";base64") else { return nil }
        return decode(String(value[value.index(after: comma)...]))
    }
    nonisolated static func decode(_ value: String) -> Data? {
        guard value.utf8.count <= 16_000_000, let bytes = Data(base64Encoded: value),
              let src = CGImageSourceCreateWithData(bytes as CFData, nil),
              let type = CGImageSourceGetType(src) as String?, ["public.png", "public.jpeg", "org.webmproject.webp"].contains(type),
              let bitmap = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 3072
              ] as CFDictionary) else { return nil }
        return NSBitmapImageRep(cgImage: bitmap).representation(using: .png, properties: [:])
    }

    var body: some View {
        if let image = NSImage(data: data) {
            VStack(alignment: .leading) {
                Image(nsImage: image).resizable().scaledToFit().frame(maxHeight: 280)
                HStack {
                    Button("Copy as image") { try? AnswerImage.send(data, save: false) }
                    Button("Save as PNG…") {
                        do { try AnswerImage.send(data, save: true) } catch { NSApp.presentError(error) }
                    }
                }.buttonStyle(.borderless)
            }
        }
    }
}

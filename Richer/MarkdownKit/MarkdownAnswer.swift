import SwiftUI

/// Parse completed answers only. Keep the original string for copy, history and replay.
enum MarkdownAnswer {
    nonisolated static func parse(_ source: String, size: Int) -> AttributedString? {
        // Keep plain prose (including line breaks) byte-for-byte when no formatting is present.
        guard source.rangeOfCharacter(from: CharacterSet(charactersIn: "*_~#[]>`|-+.")) != nil,
            let parsed = try? AttributedString(markdown: source) else { return nil }
        if parsed.runs.allSatisfy({ run in
            run.inlinePresentationIntent == nil && run.link == nil
                && run.presentationIntent?.components.map(\.kind) == [.paragraph]
        }) { return nil }
        var output = AttributedString()
        var previous: Int?
        for (intent, range) in parsed.runs[\.presentationIntent] {
            guard !Task.isCancelled else { return nil }
            var block = AttributedString(parsed[range])
            var prefix = ""
            var separator = "\n\n"
            var table = false
            for component in intent?.components ?? [] {
                switch component.kind {
                case .header(let level):
                    block.font = .system(size: CGFloat(size + max(0, 8 - level * 2)), weight: .semibold)
                case .listItem(let number):
                    // Foundation lists presentation intents from the leaf up.
                    if !prefix.isEmpty { prefix = "    " + prefix; continue }
                    let ordered = intent?.components.first(where: {
                        $0.kind == .orderedList || $0.kind == .unorderedList
                    })?.kind == .orderedList
                    prefix = ordered ? "\(number).  " : "•  "
                    separator = "\n"
                case .blockQuote:
                    prefix = "┃  " + prefix
                    block.foregroundColor = .secondary
                case .codeBlock:
                    block.font = .system(size: CGFloat(size), design: .monospaced)
                    block.backgroundColor = Color.primary.opacity(0.06)
                case .tableCell(let column):
                    separator = column == 0 ? "\n" : "   │   "
                    table = true
                case .tableHeaderRow: block.font = .system(size: CGFloat(size), weight: .semibold)
                case .thematicBreak: block = AttributedString("─────────")
                default: break
                }
            }
            if !output.characters.isEmpty {
                output += AttributedString(previous == intent?.components.last?.identity || table ? separator : "\n\n")
            }
            previous = intent?.components.last?.identity
            output += AttributedString(prefix)
            output += block
        }
        return output.characters.isEmpty ? nil : output
    }
}

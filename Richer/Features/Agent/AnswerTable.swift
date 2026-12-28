import SwiftUI

struct AnswerTable: Equatable {
    enum Block {
        case prose(String), table(AnswerTable)
    }
    let headers: [String]
    let rules: [String]
    let rows: [[String]]

    // A pipe escaped by the author or inside a code span belongs to the cell.
    private static func cells(_ line: String) -> [String]? {
        let line = line.trimmingCharacters(in: .whitespaces)
        guard line.contains("|") else { return nil }
        var result: [String] = []
        var cell = ""
        var escaped = false
        var code = false
        var lastWasPipe = false
        for c in line {
            lastWasPipe = false
            if escaped {
                if c != "|" { cell.append("\\") }
                cell.append(c)
                escaped = false
            } else if c == "\\" {
                escaped = true
            } else if c == "|" && !code {
                result.append(cell.trimmingCharacters(in: .whitespaces))
                cell = ""
                lastWasPipe = true
            } else {
                if c == "`" { code.toggle() }
                cell.append(c)
            }
        }
        if escaped { cell.append("\\") }
        if !lastWasPipe { result.append(cell.trimmingCharacters(in: .whitespaces)) }
        if line.hasPrefix("|") { result.removeFirst() }
        return result.count >= 2 ? result : nil
    }

    static func blocks(_ source: String, streaming: Bool = false) -> [Block]? {
        guard source.utf8.count <= 256_000, source.contains("|"), source.contains("--") else { return nil }
        let lines = source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        var parts: [Block] = []
        var start = 0
        var i = 0
        var fence: String?
        func addText(until end: Int) {
            let body = lines[start..<end].joined(separator: "\n").trimmingCharacters(in: .newlines)
            if !body.isEmpty { parts.append(.prose(body)) }
        }
        while i + 1 < lines.count {
            let trimmed = lines[i].trimmingCharacters(in: .whitespaces)
            if let marker = fence {
                if trimmed.hasPrefix(marker) { fence = nil }
                i += 1
                continue
            }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                fence = String(trimmed.prefix(3))
                i += 1
                continue
            }
            guard lines[i+1].contains("--"), let rules = cells(lines[i+1]),
                  rules.count <= 32, rules.allSatisfy({ $0.range(of: "^:?-{2,}:?$", options: .regularExpression) != nil }),
                  let headers = cells(lines[i]), headers.count == rules.count else { i += 1; continue }
            addText(until: i)
            i += 2
            var rows: [[String]] = []
            while i < lines.count {
                if streaming && i == lines.count - 1 && lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("|") {
                    i += 1
                    break
                }
                guard let row = cells(lines[i]), row.count == headers.count else { break }
                rows.append(row)
                i += 1
            }
            parts.append(.table(Self(headers: headers, rules: rules, rows: rows)))
            start = i
        }
        guard !parts.isEmpty else { return nil }
        addText(until: lines.count)
        return parts
    }

    func alignment(_ column: Int) -> Alignment {
        let rule = rules[column]
        if rule.hasPrefix(":") { return rule.hasSuffix(":") ? .center : .leading }
        if rule.hasSuffix(":") { return .trailing }
        let sample = rows.prefix(32).map { $0[column].trimmingCharacters(in: CharacterSet(charactersIn: "*`")) }
            .filter { !["", "-", "–", "—", "N/A"].contains($0) }
        let allowed = CharacterSet(charactersIn: "0123456789,. +-−%％$€¥£()↑↓千万元亿倍").union(.decimalDigits)
        return !sample.isEmpty && sample.allSatisfy {
            $0.rangeOfCharacter(from: .decimalDigits) != nil && $0.rangeOfCharacter(from: allowed.inverted) == nil
        } ? .trailing : .leading
    }
}

struct TableCard: View, Equatable {
    let table: AnswerTable
    let size: Int
    @State private var limit = 40

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.size == rhs.size && lhs.table == rhs.table
    }

    private func cell(_ value: String) -> Text {
        guard !value.contains("!["), value.contains("*") || value.contains("`") || value.contains("]("),
              let styled = try? AttributedString(markdown: value, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        else { return Text(verbatim: value) }
        return Text(styled)
    }

    var body: some View {
        let alignments = table.headers.indices.map(table.alignment)
        let visible = Array(table.rows.prefix(limit))
        let font = NSFont.monospacedDigitSystemFont(ofSize: CGFloat(size), weight: .regular)
        let widths: [CGFloat] = table.headers.indices.map { col in
            let values = [table.headers[col]] + visible.map { $0[col] }
            let longest = values.reduce(CGFloat(size * 3)) { width, text in
                let sample = String(text.prefix(48)).replacingOccurrences(of: "**", with: "")
                return max(width, (sample as NSString).size(withAttributes: [.font: font]).width)
            }
            return min(ceil(longest) + 24, CGFloat(size * 16))
        }
        let compact = widths.map { min($0, CGFloat(size * 7) + 20) }
        let flexible = widths != compact
        let grid = VStack(alignment: .leading, spacing: 0) {
            ForEach(0...visible.count, id: \.self) { index in
                let row = index == 0 ? table.headers : visible[index - 1]
                HStack(spacing: 0) {
                    ForEach(row.indices, id: \.self) { col in
                        let alignment = alignments[col]
                        cell(row[col])
                            .fontWeight(index == 0 ? .semibold : .regular)
                            .monospacedDigit()
                            .multilineTextAlignment(alignment == .trailing ? .trailing : alignment == .center ? .center : .leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 10).padding(.vertical, 7)
                            .frame(minWidth: compact[col], maxWidth: flexible && widths[col] == compact[col] ? compact[col] : .infinity,
                                   alignment: alignment)
                    }
                }
                .background(Color.primary.opacity(index == 0 ? 0.085 : index.isMultiple(of: 2) ? 0.033 : 0))
                if index == 0 { Divider() }
            }
        }
        .font(.system(size: CGFloat(size))).lineSpacing(2).textSelection(.enabled)
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                grid.frame(minWidth: compact.reduce(0, +))
                ScrollView(.horizontal) { grid.frame(width: widths.reduce(0, +)) }
                    .fixedSize(horizontal: false, vertical: true)
                    .scrollIndicators(.visible, axes: .horizontal)
                    .scrollIndicatorsFlash(onAppear: true)
            }
            if table.rows.count > limit {
                Divider()
                Button("Show more rows") { limit += 40 }.buttonStyle(.link).padding(8)
            }
        }
        .clipShape(.rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.12)))
    }
}

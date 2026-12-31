import SwiftUI

extension String {
    // Swift String equality normalizes Unicode. Incremental renderers need exact byte boundaries.
    func hasBytePrefix(_ prefix:String) -> Bool {
        if prefix.isEmpty { return true }
        guard utf8.count >= prefix.utf8.count else { return false }
        return utf8.withContiguousStorageIfAvailable { bytes in
            prefix.utf8.withContiguousStorageIfAvailable { old in
                memcmp(bytes.baseAddress!,old.baseAddress!,old.count) == 0
            } ?? utf8.starts(with:prefix.utf8)
        } ?? utf8.starts(with:prefix.utf8)
    }
}

struct AnswerTable: Equatable {
    enum Block: Equatable {
        case prose(String), table(AnswerTable)
    }
    let headers: [String]
    let rules: [String]
    private(set) var rows: [[String]]

    // A pipe escaped by the author or inside a code span belongs to the cell.
    private static func cells(_ line: String) -> [String]? {
        guard line.utf8.contains(124) else { return nil }
        let line = line.utf8.first == 124 && line.utf8.last == 124 ? line : line.trimmingCharacters(in:.whitespaces)
        // ASCII separators cannot occur inside a multibyte UTF-8 scalar.
        // Keep the character parser for escaped pipes and inline code spans.
        if let fields = line.utf8.withContiguousStorageIfAvailable({ bytes -> [String]? in
            guard let base = bytes.baseAddress, memchr(base, 92, bytes.count) == nil,
                  memchr(base, 96, bytes.count) == nil else { return nil }
            var fields: [String] = []
            var start = bytes.first == 124 ? 1 : 0
            while start < bytes.count {
                let end = memchr(base + start, 124, bytes.count - start).map {
                    base.distance(to: $0.assumingMemoryBound(to: UInt8.self))
                } ?? bytes.count
                var last = end
                while start < last && bytes[start] == 32 { start += 1 }
                while last > start && bytes[last - 1] == 32 { last -= 1 }
                let value = String(decoding: bytes[start..<last], as: UTF8.self)
                if start < last && (bytes[start] >= 128 || bytes[last - 1] >= 128 || bytes[start] == 9 || bytes[last - 1] == 9) {
                    fields.append(value.trimmingCharacters(in: .whitespaces))
                } else { fields.append(value) }
                start = end + 1
            }
            return fields
        }) ?? nil {
            return fields.count >= 2 ? fields : nil
        }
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

    // Most responses use LF. Preserve CRLF and Unicode newline behavior.
    private static func lines(_ source:String) -> [String] {
        if let fast = source.utf8.withContiguousStorageIfAvailable({ bytes -> [String]? in
            guard let base = bytes.baseAddress, memchr(base,13,bytes.count) == nil,
                  memchr(base,11,bytes.count) == nil, memchr(base,12,bytes.count) == nil,
                  // Potential U+0085 or U+2028/U+2029. False positives just use the fallback.
                  memchr(base,0xc2,bytes.count) == nil, memchr(base,0xe2,bytes.count) == nil else { return nil }
            var output: [String] = []
            var start = 0
            while let end = memchr(base+start,10,bytes.count-start) {
                let index = base.distance(to:end.assumingMemoryBound(to:UInt8.self))
                output.append(String(decoding:bytes[start..<index],as:UTF8.self))
                start = index+1
            }
            output.append(String(decoding:bytes[start...],as:UTF8.self))
            return output
        }) ?? nil { return fast }
        return source.split(omittingEmptySubsequences:false,whereSeparator:\.isNewline).map(String.init)
    }

    static func blocks(_ source: String, streaming: Bool = false) -> [Block]? {
        guard source.utf8.count <= 256_000, source.utf8.contains(124), source.contains("--") else { return nil }
        let lines = lines(source)
        var parts: [Block] = []
        var start = 0
        var i = 0
        var fence: String?
        func addText(until end: Int) {
            let body = lines[start..<end].joined(separator: "\n").trimmingCharacters(in: .newlines)
            if !body.isEmpty { parts.append(.prose(body)) }
        }
        while i + 1 < lines.count {
            let trimmed = lines[i].utf8.first == 124 ? lines[i] : lines[i].trimmingCharacters(in:.whitespaces)
            if let marker = fence {
                if trimmed.hasPrefix(marker), trimmed.allSatisfy({ $0 == marker.first }) { fence = nil }
                i += 1
                continue
            }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                fence = String(trimmed.prefix { $0 == trimmed.first })
                i += 1
                continue
            }
            guard lines[i+1].utf8.contains(45), lines[i+1].contains("--"), let rules = cells(lines[i+1]),
                  rules.count <= 32, rules.allSatisfy(isDivider),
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

    // One memo per live answer. Only reuse rows terminated by LF. Any edit,
    // non-row or ambiguous newline is handled by the full Markdown parser.
    final class Stream {
        private var prefix = ""
        // Store the last table outside the enum so appending a complete
        // row can reuse the buffer when the previous frame was released.
        private var leading = [Block]()
        private var current: AnswerTable?
        private var snapshot: [Block]? {
            guard let current else { return nil }
            var result = leading
            result.append(.table(current))
            return result
        }

        func blocks(_ source: String) -> [Block]? {
            guard source.utf8.count <= 256_000 else { prefix = ""; current = nil; leading = []; return nil }
            if current != nil, source.hasBytePrefix(prefix) {
                let suffix = source.utf8.dropFirst(prefix.utf8.count)
                if suffix.isEmpty { return snapshot }
                // No complete row yet. Avoid allocating a String and an array
                // for each token. Other Unicode line separators use lines().
                if suffix.first == 124 && !suffix.contains(where: {
                    $0 == 10 || $0 == 13 || $0 == 11 || $0 == 12 || $0 == 0xc2 || $0 == 0xe2
                }) { return snapshot }
                let tail = String(decoding:suffix, as:UTF8.self)
                let lines = AnswerTable.lines(tail)
                if let partial = lines.last, partial.isEmpty || partial.hasPrefix("|") {
                    if lines.count == 1 { return snapshot }
                    for line in lines.dropLast() {
                        guard line.hasPrefix("|"), let row = cells(line), row.count == current?.headers.count else {
                            return restart(source)
                        }
                        current?.rows.append(row)
                    }
                    prefix = partial.isEmpty ? source : String(source.dropLast(partial.count))
                    // Only an LF boundary is stable when the next chunk arrives.
                    if !prefix.hasSuffix("\n") { return restart(source) }
                    return snapshot
                }
            }
            return restart(source)
        }

        private func restart(_ source: String) -> [Block]? {
            prefix = ""
            current = nil
            leading = []
            let result = AnswerTable.blocks(source, streaming:true)
            if let result, case .table(let last) = result.last, let end = source.lastIndex(of:"\n"),
               source[..<end].last == "|" {
                let tail = source[source.index(after:end)...]
                if tail.isEmpty {
                    prefix = source
                    current = last
                    leading = Array(result.dropLast())
                } else if tail.hasPrefix("|"), !tail.contains(where:\.isNewline) {
                    let stable = String(source[...end])
                    if AnswerTable.blocks(stable, streaming:true) == result {
                        prefix = stable
                        current = last
                        leading = Array(result.dropLast())
                    }
                }
            }
            return result
        }
    }

    private static func isDivider(_ rule: String) -> Bool {
        var bytes = rule.utf8[...]
        if bytes.first == 58 { bytes = bytes.dropFirst() }
        if bytes.last == 58 { bytes = bytes.dropLast() }
        return bytes.count >= 2 && bytes.allSatisfy { $0 == 45 }
    }

    private static let nonNumeric = CharacterSet(charactersIn: "0123456789,. +-−%％$€¥£()↑↓千万元亿倍")
        .union(.decimalDigits).inverted
    private static let emphasis = CharacterSet(charactersIn: "*`")

    func alignment(_ column: Int) -> Alignment {
        let rule = rules[column]
        if rule.hasPrefix(":") { return rule.hasSuffix(":") ? .center : .leading }
        if rule.hasSuffix(":") { return .trailing }
        var found = false
        for row in rows.prefix(32) {
            // Avoid Foundation bridging for plain numeric cells. Unicode and styled
            // values still use the full classifier below.
            let raw = row[column]
            if raw.isEmpty || raw == "-" { continue }
            var digit = false
            let simple = raw.utf8.allSatisfy { byte in
                switch byte {
                case 48...57: digit = true; return true
                case 32, 36, 37, 40, 41, 43, 44, 45, 46: return true
                default: return false
                }
            }
            if simple {
                guard digit else { return .leading }
                found = true
                continue
            }
            let value = raw.trimmingCharacters(in: Self.emphasis)
            if ["", "-", "–", "—", "N/A"].contains(value) { continue }
            guard value.rangeOfCharacter(from: .decimalDigits) != nil,
                  value.rangeOfCharacter(from: Self.nonNumeric) == nil else { return .leading }
            found = true
        }
        return found ? .trailing : .leading
    }
}

struct TableCard: View, Equatable {
    let table: AnswerTable
    let size: Int
    @State private var limit = 40

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.size == rhs.size && lhs.table == rhs.table
    }

    var body: some View {
        let page = table.rows.count <= limit ? table : AnswerTable(headers: table.headers, rules: table.rules, rows: Array(table.rows.prefix(limit)))
        if table.rows.count <= limit {
            TablePage(table:page,size:size,standalone:true).equatable()
        } else {
            VStack(spacing: 0) {
                TablePage(table:page,size:size,standalone:false).equatable()
                HStack(spacing:16) {
                    Button("Show more rows") { limit += 40 }
                    Button("Copy table") { table.copyAllRows() }
                }.buttonStyle(.link).padding(8)
                .frame(maxWidth:.infinity)
                .overlay {
                    UnevenRoundedRectangle(bottomLeadingRadius:10,bottomTrailingRadius:10)
                        .strokeBorder(.primary.opacity(0.085),lineWidth:0.5).allowsHitTesting(false)
                }
            }
        }
    }

}

extension AnswerTable {
    var tabSeparated: String {
        var text = headers.joined(separator:"\t")
        for row in rows {
            text.append("\n")
            text.append(row.joined(separator:"\t"))
        }
        return text
    }

    @MainActor fileprivate func copyAllRows() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(tabSeparated,forType:.string)
    }
}

private extension View {
    func tableBorder() -> some View {
        clipShape(.rect(cornerRadius:10))
            .overlay(RoundedRectangle(cornerRadius:10).strokeBorder(.primary.opacity(0.085),lineWidth:0.5))
    }
}

// Streaming rows beyond the visible page must not invalidate TextKit layout.
private struct TablePage: View, Equatable {
    static func == (lhs:Self, rhs:Self) -> Bool {
        lhs.size == rhs.size && lhs.standalone == rhs.standalone && lhs.table == rhs.table
    }
    let table: AnswerTable
    let size: Int

    let standalone: Bool
    @Environment(\.transcriptLayout) private var layout

    private func cell(_ value: String) -> Text {
        if let math = MathText.inline(value,size:size) { return math.text }
        guard !value.contains("!["), value.contains("*") || value.contains("`") || value.contains("]("),
              let styled = try? AttributedString(markdown: value, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        else { return Text(verbatim: value) }
        return Text(styled)
    }

    var body: some View {
        let visible = table.rows
        let alignments = { table.headers.indices.map(table.alignment) }
        let native = if let layout { layout.sheet(table,size:size,alignments:alignments()) }
                     else { TabularText(table:table,rows:visible,size:size,alignments:alignments()) }
        if let sheet = native {
            SelectableSheet(sheet:sheet,standalone:standalone)
                .fixedSize(horizontal:false,vertical:true)
                .frame(maxWidth:sheet.width)
        } else if standalone {
            wrappingGrid(visible, alignments:alignments()).tableBorder()
                .contextMenu { Button("Copy table") { table.copyAllRows() } }
        } else {
            wrappingGrid(visible, alignments:alignments()).tableBorder()
        }
    }

    private func wrappingGrid(_ visible:[[String]], alignments:[Alignment]) -> some View {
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
                .background(Color.primary.opacity(index == 0 ? 0.065 : index.isMultiple(of: 2) ? 0.027 : 0))
                if index == 0 { Divider() }
            }
        }
        .font(.system(size: CGFloat(size))).lineSpacing(2).textSelection(.enabled)
        return ViewThatFits(in: .horizontal) {
                grid.frame(minWidth: compact.reduce(0, +))
                ScrollView(.horizontal) { grid.frame(width: widths.reduce(0, +)) }
                    .fixedSize(horizontal: false, vertical: true)
                    .scrollIndicators(.visible, axes: .horizontal)
                    .scrollIndicatorsFlash(onAppear: true)
            }
    }
}

// Dense single-line tables share one TextKit layout and one selection range.
// Keep the wrapping SwiftUI grid for prose, links and unsupported styles.
struct TabularText {
    // Resolve the primary ink once per appearance. Opaque glyphs avoid a
    // separate alpha mask for each wide, tab-separated TextKit line.
    private static let ink = NSColor(name:nil) { appearance in
        var result = NSColor.labelColor
        appearance.performAsCurrentDrawingAppearance {
            if let label = NSColor.labelColor.usingColorSpace(.sRGB),
               let paper = NSColor.textBackgroundColor.usingColorSpace(.sRGB),
               let color = paper.blended(withFraction:label.alphaComponent, of:label.withAlphaComponent(1)) {
                result = color.usingColorSpace(.deviceGray) ?? color
            }
        }
        return result
    }

    let body: NSAttributedString
    let width: CGFloat

    init?(table:AnswerTable, rows:[[String]], size:Int, alignments:[Alignment]) {
        // A single answer can contain several modest tables. Bound the number
        // of SwiftUI cells per table even when no individual table is large.
        guard rows.count * table.headers.count >= 8 else { return nil }
        let lines = [table.headers] + rows
        let bodyFont = NSFont.monospacedDigitSystemFont(ofSize:CGFloat(size), weight:.regular)
        let headerFont = NSFont.monospacedDigitSystemFont(ofSize:CGFloat(size), weight:.semibold)
        var widths = Array(repeating:CGFloat.zero, count:table.headers.count)
        var measured = [String:CGFloat]()
        var boldCells = [String:(String,[NSRange])]()
        var boldRanges = [NSRange]()
        var text = ""
        var utf16Offset = 0
        let boldFont = NSFont.monospacedDigitSystemFont(ofSize:CGFloat(size), weight:.bold)
        for (i, row) in lines.enumerated() {
            if i > 0 { text.append("\n"); utf16Offset += 1 }
            for (c, raw) in row.enumerated() {
                guard raw.utf8.count <= 120, !MathText.possible(raw), !raw.contains("`"),
                      !raw.contains("]("), !raw.contains("\t") else { return nil }
                // TextKit offsets use UTF-16, including emoji and combining marks.
                let value: String
                let runs: [NSRange]
                if !raw.contains("*") { value = raw; runs = [] }
                else if let cached = boldCells[raw] { (value,runs) = cached }
                else {
                    guard !raw.contains("!["), let styled = try? AttributedString(markdown:raw,
                        options:.init(interpretedSyntax:.inlineOnlyPreservingWhitespace)) else { return nil }
                    var plain = ""
                    var ranges = [NSRange]()
                    for run in styled.runs {
                        let intent = run.inlinePresentationIntent
                        guard run.link == nil, intent == nil || intent == .stronglyEmphasized else { return nil }
                        let fragment = String(styled[run.range].characters)
                        if intent == .stronglyEmphasized {
                            ranges.append(NSRange(location:plain.utf16.count,length:fragment.utf16.count))
                        }
                        plain.append(fragment)
                    }
                    guard !ranges.isEmpty, !plain.contains(where:\.isNewline), !plain.contains("\t") else { return nil }
                    (value,runs) = (plain,ranges)
                    boldCells[raw] = (value,runs)
                }
                let length: CGFloat
                if i > 0, let cached = measured[raw] { length = cached }
                else {
                    let font = i == 0 ? headerFont : bodyFont
                    if runs.isEmpty {
                        length = ceil((value as NSString).size(withAttributes:[.font:font]).width)
                    } else {
                        let label = NSMutableAttributedString(string:value,attributes:[.font:font])
                        for run in runs { label.addAttribute(.font,value:boldFont,range:run) }
                        length = ceil(label.size().width)
                    }
                    if i > 0 { measured[raw] = length }
                }
                guard length <= CGFloat(size * 16) else { return nil }
                widths[c] = max(widths[c], length + 26, CGFloat(size * 3 + 20))
                text.append("\t")
                let count = value.utf16.count
                for run in runs {
                    boldRanges.append(NSRange(location:utf16Offset + 1 + run.location,length:run.length))
                }
                utf16Offset += 1 + count
                text.append(value)
            }
        }
        var x: CGFloat = 0
        let style = NSMutableParagraphStyle()
        style.tabStops = widths.indices.map { col in
            let w = widths[col]
            defer { x += w }
            if alignments[col] == .trailing { return NSTextTab(textAlignment:.right, location:x + w - 12) }
            if alignments[col] == .center { return NSTextTab(textAlignment:.center, location:x + w/2) }
            return NSTextTab(textAlignment:.left, location:x + 12)
        }
        width = x
        let stride = ceil(bodyFont.ascender - bodyFont.descender + bodyFont.leading) + 16
        style.minimumLineHeight = stride
        style.maximumLineHeight = stride
        let result = NSMutableAttributedString(string:text, attributes:[
            .font:bodyFont, .foregroundColor:Self.ink, .paragraphStyle:style, .baselineOffset:7
        ])
        result.addAttribute(.font, value:headerFont, range:(text as NSString).lineRange(for:NSRange(location:0,length:0)))
        for range in boldRanges { result.addAttribute(.font, value:boldFont, range:range) }
        body = result
    }
}

struct SelectableSheet: NSViewRepresentable {
    @Environment(\.transcriptLayout) private var layout
    let sheet: TabularText
    let standalone: Bool
    final class View: NSTextView {
        override func menu(for event:NSEvent) -> NSMenu? {
            let menu = super.menu(for:event) ?? NSMenu()
            let position = characterIndexForInsertion(at:convert(event.locationInWindow,from:nil))
            let value = string as NSString
            guard position <= value.length else { return menu }
            let breaks = CharacterSet(charactersIn:"\t\n")
            let left = value.rangeOfCharacter(from:breaks,options:.backwards,range:NSRange(location:0,length:position))
            let right = value.rangeOfCharacter(from:breaks,options:[],range:NSRange(location:position,length:value.length-position))
            let start = left.location == NSNotFound ? 0 : NSMaxRange(left)
            let end = right.location == NSNotFound ? value.length : right.location
            let title = (enclosingScrollView as? HorizontalScroll)?.bordered == true
                ? String(localized:"Copy table") : String(localized:"Copy visible rows")
            for (label,range) in [(title,NSRange(location:0,length:value.length)),(String(localized:"Copy cell"),NSRange(location:start,length:end-start))] {
                let option = menu.insertItem(withTitle:label,action:#selector(copyRange(_:)),keyEquivalent:"",at:0)
                option.target = self
                option.representedObject = NSValue(range:range)
            }
            return menu
        }

        @objc private func copyRange(_ sender:NSMenuItem) {
            guard let range = (sender.representedObject as? NSValue)?.rangeValue,
                  NSMaxRange(range) <= (string as NSString).length else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString((string as NSString).substring(with:range),forType:.string)
        }

        // Sheet bodies are immutable after construction. Do not retain the layout cache.
        weak var laidOutBody: NSAttributedString?
        var stripes = [CGRect]()
        var contentHeight: CGFloat = 0
        override func drawBackground(in rect:NSRect) {
            // TextKit paints the glyphs *after* this pass. The document owns
            // a transparent backing layer, so each non-overlapping band can
            // replace its pixels directly. Printing still composites normally.
            let replace = wantsLayer && NSGraphicsContext.current?.isDrawingToScreen == true
            // Expanded tables can have thousands of lines. Seek to the first
            // dirty stripe without walking the rows above the viewport.
            var lo = 0, hi = stripes.count
            while lo < hi {
                let mid = (lo+hi)/2
                if stripes[mid].maxY <= rect.minY { lo = mid+1 } else { hi = mid }
            }
            for stripe in stripes[lo...] {
                if stripe.minY >= rect.maxY { break }
                guard rect.intersects(stripe) else { continue }
                NSColor.labelColor.withAlphaComponent(stripe.minY == 0 ? 0.065 : 0.027).setFill()
                stripe.intersection(rect).fill(using:replace ? .copy : .sourceOver)
            }
        }
    }
    // Let the transcript handle vertical wheels. A single AppKit clip view
    // and text view serve narrow and wide tables without nested hosting trees.
    final class HorizontalScroll: NSScrollView {
        weak var reuse: TranscriptLayout?
        let text: View
        init(text:View) {
            self.text = text
            super.init(frame:.zero)
        }
        required init?(coder:NSCoder) { return nil }

        // A SwiftUI stroke above the AppKit surface allocates a second
        // table-sized backing store. Composite the border on the clip instead.
        var bordered = false {
            didSet { if oldValue != bordered { updateBorder() } }
        }
        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            updateBorder()
        }
        func updateBorder() {
            guard let layer else { return }
            layer.cornerRadius = 10
            layer.maskedCorners = bordered ? [.layerMinXMinYCorner,.layerMaxXMinYCorner,.layerMinXMaxYCorner,.layerMaxXMaxYCorner]
                : (isFlipped ? [.layerMinXMinYCorner,.layerMaxXMinYCorner] : [.layerMinXMaxYCorner,.layerMaxXMaxYCorner])
            layer.cornerCurve = .continuous
            layer.masksToBounds = true
            layer.borderWidth = 0.5
            effectiveAppearance.performAsCurrentDrawingAppearance {
                layer.borderColor = NSColor.labelColor.withAlphaComponent(0.085).cgColor
            }
        }
        override func scrollWheel(with event:NSEvent) {
            if abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) || text.frame.width <= contentSize.width {
                nextResponder?.scrollWheel(with:event)
            } else {
                super.scrollWheel(with:event)
            }
        }
    }

    func makeNSView(context:Context) -> HorizontalScroll {
        let scroll = HorizontalScroll(text:layout?.takeDocument() ?? View(frame:.zero))
        scroll.wantsLayer = true
        if standalone { scroll.bordered = true } else { scroll.updateBorder() }
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.hasVerticalScroller = false
        scroll.verticalScrollElasticity = .none
        scroll.borderType = .noBorder
        scroll.reuse = layout
        let view = scroll.text
        view.wantsLayer = true
        scroll.documentView = view
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.isVerticallyResizable = false
        view.textContainer?.widthTracksTextView = false
        view.textContainer?.heightTracksTextView = false
        view.textContainer?.lineFragmentPadding = 0
        return scroll
    }

    static func dismantleNSView(_ scroll:HorizontalScroll, coordinator:()) {
        guard let layout = scroll.reuse, let view = scroll.documentView as? View,
              view.window?.firstResponder !== view else { return }
        scroll.documentView = nil
        // Keep the TextKit layout, never a detached high-DPI backing store.
        view.wantsLayer = false
        layout.recycle(view)
    }

    func updateNSView(_ scroll:HorizontalScroll, context:Context) {
        scroll.bordered = standalone
        let view = scroll.text
        if view.laidOutBody === sheet.body { return }
        guard let manager = view.layoutManager, let container = view.textContainer else { return }
        view.laidOutBody = sheet.body
        if container.size.width == sheet.width, view.textStorage?.isEqual(to:sheet.body) == true { return }
        container.size = NSSize(width:sheet.width,height:CGFloat.greatestFiniteMagnitude)
        view.textStorage?.setAttributedString(sheet.body)
        manager.ensureLayout(for:container)
        // TextKit rounds line fragments differently across fonts and scales.
        // Use its actual geometry for the stripes and the final row.
        view.stripes.removeAll(keepingCapacity:true)
        var row = 0
        manager.enumerateLineFragments(forGlyphRange:manager.glyphRange(for:container)) { rect,_,_,_,_ in
            if row.isMultiple(of:2) { view.stripes.append(rect) }
            row += 1
        }
        view.contentHeight = ceil(manager.usedRect(for:container).maxY)
        view.setFrameSize(NSSize(width:sheet.width,height:view.contentHeight))
        scroll.invalidateIntrinsicContentSize()
        view.needsDisplay = true
    }

    func sizeThatFits(_ proposal:ProposedViewSize, nsView:HorizontalScroll, context:Context) -> CGSize? {
        let width = min(sheet.width,proposal.width ?? sheet.width)
        let extra = width < sheet.width && nsView.scrollerStyle == .legacy
            ? NSScroller.scrollerWidth(for:.regular,scrollerStyle:.legacy) : 0
        return CGSize(width:width,height:nsView.text.contentHeight + extra)
    }
}

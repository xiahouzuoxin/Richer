import SwiftUI

// One transcript owns a small reuse pool for virtualized rows. The live answer
// bypasses it. Nothing here observes scroll events or schedules background work.
@MainActor final class TranscriptLayout {
    static let pressure = Notification.Name("Richer.transcriptPressure")
    // One detached TextKit document, with no window, scroll view or selection.
    private var spare: SelectableSheet.View?
    func takeDocument() -> SelectableSheet.View? {
        defer { spare = nil }
        return spare
    }
    func recycle(_ view: SelectableSheet.View) {
        guard view.superview == nil, (view.textStorage?.length ?? 0) <= 12000 else { return }
        view.setSelectedRange(NSRange(location: 0, length: 0))
        spare = view
    }

    private struct FormatKey: Hashable {
        let source: String
        let size: Int

        // Canonically equivalent code snippets may have different original bytes.
        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.size == rhs.size && lhs.source.utf8.elementsEqual(rhs.source.utf8)
        }
    }
    private var formats = [FormatKey: AnswerFormat]()
    private var order = [FormatKey]()
    private var bytes = 0
    private var blocks = [(String, [AnswerTable.Block], Int)]()

    func parsedBlocks(_ source: String) -> [AnswerTable.Block]? {
        guard source.utf8.count <= 65536 else { return AnswerTable.blocks(source) }
        guard source.utf8.contains(124) else { return nil }
        if let hit = blocks.first(where: { $0.0.utf8.elementsEqual(source.utf8) }) { return hit.1 }
        guard let result = AnswerTable.blocks(source) else { return nil }
        // Do not pin arbitrarily many tiny cells behind a small source string.
        var cells = 0
        for case .table(let table) in result { cells += (table.rows.count + 1) * table.headers.count }
        if cells <= 1200 && result.count <= 32 {
            // Mixed conversations contain several small tables. Bound retained work
            // by cell and byte costs rather than evicting after two messages.
            while blocks.count >= 12 || blocks.reduce(cells, { $0 + $1.2 }) > 1600 ||
                    blocks.reduce(source.utf8.count, { $0 + $1.0.utf8.count }) > 98304 {
                blocks.removeFirst()
            }
            blocks.append((source,result,cells))
        }
        return result
    }

    func purge() {
        spare = nil
        formats = [:]
        order = []
        bytes = 0
        sheets = []
        blocks = []
    }
    private var sheets = [(AnswerTable, Int, TabularText)]()

    func lookup(_ source: String, size: Int) -> AnswerFormat? {
        guard source.utf8.count <= 8192 else { return nil }
        return formats[FormatKey(source: source, size: size)]
    }

    func prepared(_ source: String, size: Int) -> AnswerFormat? {
        if let found = lookup(source, size: size) { return found }
        // A short completed paragraph is cheaper to format once than to
        // invalidate the row after measuring an intermediate plain version.
        // Keep long blocks, typesetting and syntax highlighting off this path.
        guard source.utf8.count <= 1280, !source.contains("```"), !source.contains("~~~"), !MathText.possible(source), !Task.isCancelled else { return nil }
        let result = AnswerFormat.parse(source, size: size)
        insert(result, for: source, size: size)
        return result
    }
    func insert(_ format: AnswerFormat, for source: String, size: Int) {
        guard source.utf8.count <= 8192 else { return }
        let key = FormatKey(source: source, size: size)
        if formats[key] != nil { return }
        while order.count >= 64 || bytes + source.utf8.count > 32768 {
            let victim = order.removeFirst()
            formats[victim] = nil
            bytes -= victim.source.utf8.count
        }
        order.append(key)
        formats[key] = format
        bytes += source.utf8.count
    }

    func sheet(_ table: AnswerTable, size: Int, alignments: @autoclosure () -> [Alignment]) -> TabularText? {
        if let entry = sheets.first(where: { $0.1 == size && $0.0 == table }) {
            return entry.2
        }
        guard
            let result = TabularText(table: table, rows: table.rows, size: size, alignments: alignments())
        else { return nil }
        if result.body.length <= 12000 && table.rows.count <= 40 {
            while sheets.count >= 20 || sheets.reduce(result.body.length, { $0 + $1.2.body.length }) > 24000 {
                sheets.removeFirst()
            }
            sheets.append((table, size, result))
        }
        return result
    }
}

extension EnvironmentValues {
    @Entry var compactTranscript = false
    @Entry var transcriptLayout: TranscriptLayout?
}

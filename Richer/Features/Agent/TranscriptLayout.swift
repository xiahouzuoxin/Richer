import SwiftUI

// One transcript owns a small reuse pool for virtualized rows. The live answer
// bypasses it. Nothing here observes scroll events or schedules background work.
@MainActor final class TranscriptLayout {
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
    private var bytes = 0
    private var sheets = [(AnswerTable, Int, TabularText)]()

    func lookup(_ source: String, size: Int) -> AnswerFormat? {
        guard source.utf8.count <= 8192 else { return nil }
        return formats[FormatKey(source: source, size: size)]
    }

    func prepared(_ source: String, size: Int) -> AnswerFormat? {
        if let found = lookup(source, size: size) { return found }
        // A short completed paragraph is cheaper to format once than to
        // invalidate the row after measuring an intermediate plain version.
        // Keep large documents and multiline blocks on the async path.
        guard source.utf8.count <= 1280, !source.utf8.contains(10), !Task.isCancelled else { return nil }
        let result = AnswerFormat.parse(source, size: size)
        insert(result, for: source, size: size)
        return result
    }
    func insert(_ format: AnswerFormat, for source: String, size: Int) {
        guard source.utf8.count <= 8192 else { return }
        let key = FormatKey(source: source, size: size)
        if formats[key] != nil { return }
        if formats.count >= 24 || bytes + source.utf8.count > 32768 {
            formats.removeAll(keepingCapacity: true)
            bytes = 0
        }
        formats[key] = format
        bytes += source.utf8.count
    }

    func sheet(_ table: AnswerTable, size: Int, alignments: [Alignment]) -> TabularText? {
        if let entry = sheets.first(where: { $0.1 == size && $0.0 == table }) {
            return entry.2
        }
        guard
            let result = TabularText(table: table, rows: table.rows, size: size, alignments: alignments)
        else { return nil }
        if result.body.length <= 12000 && table.rows.count <= 40 {
            if sheets.count == 3 { sheets.removeFirst() }
            sheets.append((table, size, result))
        }
        return result
    }
}

extension EnvironmentValues {
    @Entry var transcriptLayout: TranscriptLayout?
}

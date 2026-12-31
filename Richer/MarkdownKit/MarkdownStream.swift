import SwiftUI

/// One per active reply. Only newline-terminated lines commit structural changes.
/// A replacement, including a canonically equivalent byte change, resets the cursor.
final class MarkdownStream {
    struct Snapshot {
        var completed: [String]
        var tail: String
        var fence: String?
    }
    private var previous = ""
    private var scanned = 0
    private var start = 0
    private var completed = [String]()
    private var closer: String?
    private var language: String?
    private var codeStart = 0

    private func reset() {
        previous = ""
        scanned = 0
        start = 0
        completed = []
        closer = nil
        language = nil
        codeStart = 0
    }

    func read(_ source:String) -> Snapshot {
        guard source.utf8.count <= 256_000 else {
            reset()
            return Snapshot(completed:[],tail:source,fence:nil)
        }
        if !source.hasBytePrefix(previous) { reset() }
        let bytes = source.utf8
        func slice(_ a:Int,_ b:Int) -> String {
            String(decoding:bytes.dropFirst(a).prefix(b-a),as:UTF8.self)
        }
        func commit(_ end:Int) {
            let block = slice(start,end).trimmingCharacters(in:.newlines)
            if !block.isEmpty { completed.append(block) }
            start = end
        }
        var cursor = max(previous.utf8.count,scanned)
        while completed.count < 96, let index = bytes.dropFirst(cursor).firstIndex(of:10) {
            cursor = bytes.distance(from:bytes.startIndex,to:index)+1
            let line = slice(scanned,cursor).trimmingCharacters(in:.whitespacesAndNewlines)
            if let marker = closer {
                let closed = language == nil ? line == marker :
                    line.hasPrefix(marker) && line.allSatisfy { $0 == marker.first }
                if closed {
                    commit(cursor)
                    closer = nil
                    language = nil
                }
            } else if line.hasPrefix("```") || line.hasPrefix("~~~") {
                commit(scanned)
                let marker = line.prefix { $0 == line.first }
                closer = String(marker)
                language = line.dropFirst(marker.count).split(whereSeparator:\.isWhitespace).first.map(String.init) ?? ""
                codeStart = cursor
            } else if line == "$$" || line == "\\[" {
                commit(scanned)
                closer = line == "$$" ? "$$" : "\\]"
            } else if line.isEmpty || (line.hasPrefix("$$") && line.hasSuffix("$$")) ||
                      (line.hasPrefix("\\[") && line.hasSuffix("\\]")) {
                commit(cursor)
            }
            scanned = cursor
        }
        previous = source
        // A final fence may have no newline. Preview it without advancing the
        // cursor, since another delta may turn the delimiter back into text.
        if let marker = closer, completed.count < 96, scanned < bytes.count,
           bytes.count - scanned <= 256 {
            let line = slice(scanned,bytes.count).trimmingCharacters(in:.whitespacesAndNewlines)
            if language == nil ? line == marker : (line.hasPrefix(marker) && line.allSatisfy { $0 == marker.first }) {
                return Snapshot(completed:completed + [slice(start,bytes.count).trimmingCharacters(in:.newlines)],
                                tail:"",fence:nil)
            }
        }
        if completed.count >= 96 && closer != nil {
            return Snapshot(completed:completed,tail:slice(start,bytes.count),fence:nil)
        }
        return Snapshot(completed:completed,tail:slice(language == nil ? start : codeStart,bytes.count),fence:language)
    }
}

struct StableMarkdown: View, Equatable {
    let source:String
    var body: some View { AnswerView(source:source) }
}

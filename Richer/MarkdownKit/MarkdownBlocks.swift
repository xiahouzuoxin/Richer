import SwiftUI

enum MarkdownBlock {
    case prose(AttributedString)
    case code(String, String, AttributedString?)
    case diagram(FlowGraph, String)
    case equation(String, String)
    case inline(MathText)
    case svg(String)

    // Only complete, top-level blocks are promoted. Incomplete fences stay literal.
    static func parse(_ source:String, size:Int) -> [Self]? {
        guard source.utf8.count <= 256_000, source.utf8.contains(10) || source.hasPrefix("$$") || source.hasPrefix("\\[") || source.first?.isWhitespace == true,
              source.contains("```") || source.contains("~~~") || source.contains("$$") || source.contains("\\[") else { return nil }
        let lines = source.split(omittingEmptySubsequences:false,whereSeparator:\.isNewline)
        var result = [Self]()
        var start = 0, i = 0
        func prose(_ end:Int) {
            let raw = lines[start..<end].joined(separator:"\n").trimmingCharacters(in:.newlines)
            if !raw.isEmpty {
                if !raw.contains("!["), let inline = MathText.inline(raw,size:size) {
                    result.append(.inline(inline))
                    return
                }
                let rich = raw.contains("![") ? nil : MarkdownAnswer.parse(raw,size:size)
                result.append(.prose(rich ?? AttributedString(raw)))
            }
        }
        while i < lines.count {
            guard !Task.isCancelled, result.count < 96 else { return nil }
            let line = lines[i].trimmingCharacters(in:.whitespaces)
            if line.hasPrefix("$$") || line.hasPrefix("\\[") {
                let close = line.hasPrefix("$$") ? "$$" : "\\]"
                var j = i
                if line.count < 4 || !line.hasSuffix(close) {
                    j += 1
                    while j < lines.count && !lines[j].trimmingCharacters(in:.whitespaces).hasSuffix(close) { j += 1 }
                }
                guard j < lines.count else { return nil }
                let raw = lines[i...j].joined(separator:"\n").trimmingCharacters(in:.whitespaces)
                prose(i)
                let body = String(raw.dropFirst(2).dropLast(2)).trimmingCharacters(in:.whitespacesAndNewlines)
                result.append(.equation(body,raw))
                i = j+1
                start = i
                continue
            }
            guard line.hasPrefix("```") || line.hasPrefix("~~~") else { i += 1; continue }
            let marker = line.prefix { $0 == line.first }
            let language = line.dropFirst(marker.count).split(whereSeparator:\.isWhitespace).first.map(String.init) ?? ""
            var j = i+1
            while j < lines.count {
                let tail = lines[j].trimmingCharacters(in:.whitespaces)
                if tail.hasPrefix(marker) && tail.allSatisfy({ $0 == marker.first }) { break }
                j += 1
            }
            guard j < lines.count else { return [.prose(AttributedString(source))] }
            prose(i)
            let code = lines[(i+1)..<j].joined(separator:"\n")
            switch language.lowercased() {
            case "mermaid":
                if let graph = FlowGraph(code) { result.append(.diagram(graph,code)) }
                else { result.append(.code(language,code,nil)) }
            case "math","latex","tex":
                let trimmed = code.trimmingCharacters(in:.whitespacesAndNewlines)
                if trimmed.count > 4 && ((trimmed.hasPrefix("$$") && trimmed.hasSuffix("$$")) ||
                    (trimmed.hasPrefix("\\[") && trimmed.hasSuffix("\\]"))) {
                    result.append(.equation(String(trimmed.dropFirst(2).dropLast(2)),code))
                } else { result.append(.equation(code,code)) }
            case "svg": result.append(.svg(code))
            default: result.append(.code(language,code,CodeStyle.highlight(code, language:language.lowercased())))
            }
            i = j+1
            start = i
        }
        guard !result.isEmpty else { return nil }
        prose(lines.count)
        return result
    }
}

enum CodeStyle {
    private static let literals = #""(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'"# + #"|\b(?:[0-9]+(?:\.[0-9]+)?|[A-Za-z_][A-Za-z_0-9]*)\b"#
    private static let slash = try! NSRegularExpression(pattern: #"//[^\n]*|/\*[\s\S]*?\*/|"# + literals)
    private static let hash = try! NSRegularExpression(pattern: #"#[^\n]*|"# + literals)
    private static let sql = try! NSRegularExpression(pattern: #"--[^\n]*|/\*[\s\S]*?\*/|"# + literals)
    private static let generic = try! NSRegularExpression(pattern: #"//[^\n]*|#[^\n]*|--[^\n]*|"# + literals)
    private static let words = Set("import from let var if else guard switch case default return break continue for while in of func function def async await throws throw try catch do struct class enum protocol public private static final self const new export true false nil null none select insert into update delete where and or as join on group by order limit distinct create table left right inner outer having union with asc desc end then when yield except raise lambda elif pass finally extends interface type actor override mutating guard defer internal package fn pub impl match".split(separator:" ").map(String.init))
    static func highlight(_ source:String, language:String = "") -> AttributedString? {
        guard source.utf8.count <= 32000 else { return nil }
        let tokens: NSRegularExpression
        switch language {
        case "sql", "postgresql", "mysql": tokens = sql
        case "python", "py", "sh", "zsh", "bash", "ruby", "yaml", "toml": tokens = hash
        case "swift", "java", "js", "ts", "tsx", "jsx", "javascript", "typescript", "kotlin", "scala", "csharp", "c++", "go", "c", "cpp", "rust", "json": tokens = slash
        default: tokens = generic
        }
        let output = NSMutableAttributedString(string:source)
        let original = source as NSString
        var count = 0
        tokens.enumerateMatches(in:source,range:NSRange(source.startIndex...,in:source)) { match,_,stop in
            guard let match, count < 1500, !Task.isCancelled else { stop.pointee = true; return }
            let token = original.substring(with:match.range)
            let color:NSColor
            if token.hasPrefix("/") || token.hasPrefix("#") || token.hasPrefix("--") { color = .secondaryLabelColor }
            else if token.first == "\"" || token.first == "'" { color = .systemRed }
            else if token.first?.isNumber == true { color = .systemBlue }
            else if words.contains(token.lowercased()) { color = .systemPurple }
            else { return }
            count += 1
            output.addAttribute(.foregroundColor,value:color,range:match.range)
        }
        return count > 0 ? try? AttributedString(output,including:\.appKit) : nil
    }
}

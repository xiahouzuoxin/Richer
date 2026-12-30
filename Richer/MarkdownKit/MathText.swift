import SwiftUI
import SwiftMath

/// Keep parsing independent of AppKit. Only visible, complete expressions
/// create a native display list. Never execute macros or load external content.
struct MathText {
    enum Part {
        case prose(AttributedString)
        case formula(String, original:String)
    }
    let parts:[Part]
    let size:Int

    final class Layout {
        let image:NSImage
        let descent:CGFloat
        init(_ image:NSImage, descent:CGFloat) {
            self.image = image
            self.descent = descent
        }
    }

    @MainActor private static let cache: NSCache<NSString,Layout> = {
        let cache = NSCache<NSString,Layout>()
        cache.countLimit = 64
        cache.totalCostLimit = 2 * 1024 * 1024 // bound both display lists and backing surface estimates
        return cache
    }()

    @MainActor static func purge() { cache.removeAllObjects() }

    @MainActor static func layout(_ input:String, size:Int, display:Bool) -> Layout? {
        guard !input.isEmpty, input.utf8.count <= 2048, (1...96).contains(size) else { return nil }
        let key = "\(size):\(display):\(input)" as NSString
        if let hit = cache.object(forKey:key) { return hit }
        var depth = 0, commands = 0, escaped = false
        for byte in input.utf8 {
            if escaped { escaped = false; continue }
            switch byte {
            case 92: commands += 1; escaped = true
            case 123: depth += 1
            case 125: depth -= 1
            default: continue
            }
            guard depth >= 0, depth <= 32, commands <= 160 else { return nil }
        }
        guard depth == 0, !escaped else { return nil }
        var math = MathImage(latex:input,fontSize:CGFloat(size),textColor:.black,
                             labelMode:display ? .display : .text)
        let (error,image,metrics) = math.asImage()
        guard error == nil, let image, let metrics,
              image.size.width > 0, image.size.width <= 4096,
              image.size.height > 0, image.size.height <= 1024 else { return nil }
        image.isTemplate = true
        image.accessibilityDescription = input
        let result = Layout(image,descent:metrics.descent)
        // Keep resolution-independent drawing, without retaining secondary AppKit caches.
        image.cacheMode = .never
        let cost = input.utf8.count * 128 + Int(ceil(image.size.width) * ceil(image.size.height)) * 16
        if cost <= cache.totalCostLimit { cache.setObject(result,forKey:key,cost:cost) }
        return result
    }

    @MainActor var text: Text {
        parts.reduce(Text("")) { result, part in
            switch part {
            case .prose(let rich): return result + Text(rich)
            case .formula(let latex,let raw):
                guard let typeset = Self.layout(latex,size:size,display:false) else {
                    return result + Text(verbatim:raw)
                }
                return result + Text(Image(nsImage:typeset.image)).baselineOffset(-typeset.descent)
            }
        }
    }

    private static let spans = try! NSRegularExpression(pattern:
        #"`+[^`\n]*`+|\\\((.+?)\\\)|\\\[(.+?)\\\]|\$\$(.+?)\$\$|(?<![\\$\d])\$([^\s$\n](?:[^$\n]*?[^\s$\n])?)\$(?![\d$])"#)
    static func possible(_ source:String) -> Bool {
        (source.utf8.contains(92) && (source.contains("\\(") || source.contains("\\["))) ||
            (source.utf8.contains(36) && source.utf8.firstIndex(of:36) != source.utf8.lastIndex(of:36))
    }

    static func inline(_ input:String, size:Int) -> MathText? {
        guard input.utf8.count <= 32000, possible(input), !input.contains("\u{E000}") else { return nil }
        var fragments = [Part]()
        var remaining = input[...]
        var masked = ""
        for match in spans.matches(in:input,range:NSRange(input.startIndex...,in:input)) {
            guard fragments.count < 128, !Task.isCancelled else { return nil }
            guard let range = Range(match.range,in:input), input[range].first != "`",
                  let inner = (1..<match.numberOfRanges).compactMap({ Range(match.range(at:$0),in:input) }).first else { continue }
            let raw = String(input[range])
            let math = String(input[inner])
            if match.range(at:4).location != NSNotFound && !math.contains(where:{ $0.isLetter || "^_\\".contains($0) }) { continue }
            masked += remaining[..<range.lowerBound]
            masked += "\u{E000}"
            remaining = input[range.upperBound...]
            fragments.append(.formula(math,original:raw))
        }
        guard !fragments.isEmpty else { return nil }
        masked += remaining
        let base = MarkdownAnswer.parse(masked,size:size) ?? AttributedString(masked)
        var result = [Part]()
        var start = base.startIndex, index = 0
        for pos in base.characters.indices where base.characters[pos] == "\u{E000}" {
            guard index < fragments.count else { return nil }
            if start != pos { result.append(.prose(AttributedString(base[start..<pos]))) }
            result.append(fragments[index])
            start = base.characters.index(after:pos)
            index += 1
        }
        guard index == fragments.count else { return nil }
        if start != base.endIndex { result.append(.prose(AttributedString(base[start...]))) }
        return MathText(parts:result,size:size)
    }
}

import AppKit

/// Only local drawing primitives enter AppKit. No HTML, scripts, references to
/// external files, external stylesheets or network requests.
final class VectorPreview: NSObject, XMLParserDelegate {
    private var nodes = 0
    private var depth = 0
    private var valid = true

    static func extract(_ source: String) -> (before: String, svg: String, after: String)? {
        guard source.utf8.count <= 256_000, source.contains("<svg"),
              let range = source.range(of: #"(?is)```[ \t]*(?:svg|xml)?[ \t]*\r?\n\s*<svg\b.*?</svg>\s*```|<svg\b.*?</svg>"#, options: .regularExpression),
              let start = source[range].range(of: "<svg"),
              let end = source[range].range(of: "</svg>") else { return nil }
        return (String(source[..<range.lowerBound]), String(source[start.lowerBound..<end.upperBound]),
                String(source[range.upperBound...]))
    }

    static func render(_ svg: String, size: Int) async -> CGImage? {
        guard size > 0, svg.utf8.count <= 256_000, !Task.isCancelled else { return nil }
        let markup = svg.replacingOccurrences(of: #"(?s)<!--.*?-->"#, with: "", options: .regularExpression)
        guard !markup.contains("<!"), !markup.contains("<?"),
              !markup.contains("\\"), !markup.contains("@"), !markup.contains("/*") else { return nil }
        let data = Data(markup.utf8)
        let validator = VectorPreview()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = validator
        guard parser.parse(), validator.valid, validator.nodes > 0, !Task.isCancelled else { return nil }
        guard let image = NSImage(data: data) else { return nil }
        let extent = image.size
        guard (1...16384).contains(extent.width), (1...16384).contains(extent.height) else { return nil }
        let scale = min(2, CGFloat(min(size,2048)) / max(extent.width, extent.height))
        let w = max(1, Int(extent.width * scale))
        let h = max(1, Int(extent.height * scale))
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: NSRect(x: 0, y: 0, width: w, height: h))
        return context.makeImage()
    }

    private static let allowed: Set<String> = [
        "svg", "g", "title", "desc", "defs", "rect", "circle", "ellipse", "line", "polyline",
        "polygon", "path", "text", "tspan", "linearGradient", "radialGradient", "stop",
        "symbol", "pattern", "clipPath", "mask", "marker", "style", "filter", "feDropShadow", "feGaussianBlur"
    ]

    private func safe(_ value: String) -> Bool {
        guard value.range(of:"url",options:.caseInsensitive) != nil else {
            return !value.contains("@") && !value.contains("\\")
        }
        let local = value.replacingOccurrences(of: #"(?i)url\(\s*#[\w.-]+\s*\)"#, with: "", options: .regularExpression)
        return !local.lowercased().contains("url") && !local.contains("@") && !local.contains("\\")
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes attrs: [String: String]) {
        depth += 1
        nodes += 1
        if nodes > 2500 || depth > 40 || (nodes == 1 && name != "svg") || !Self.allowed.contains(name) {
            valid = false
        }
        for (key, value) in attrs {
            let key = key.lowercased()
            if key.hasPrefix("on") || key.hasSuffix("href") || key == "src" || key == "xml:base" || !safe(value) {
                valid = false
            }
        }
        if !valid { parser.abortParsing() }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        depth -= 1
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if !safe(string) { valid = false; parser.abortParsing() }
    }
}

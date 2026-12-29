import AppKit
import simd
import ImageIO
import UniformTypeIdentifiers
import ZIPFoundation

/// Page selection shared by PDF, Office and text attachments.
struct DocumentPages {
    static let key = "richer.documentPageLimit"
    static let standard = 10
    static let characters = 4000

    let total: Int
    let range: ClosedRange<Int>
    let automatic: Bool

    static func limit(in defaults: UserDefaults = .standard) -> Int {
        guard let n = defaults.object(forKey:key) as? Int, n >= 0 else { return standard }
        return n
    }

    init(total:Int, requested:ClosedRange<Int>?, limit:Int) throws {
        guard total > 0 else { throw DocumentReader.invalid }
        let selected = requested ?? 1...(limit > 0 ? min(limit,total) : total)
        guard selected.lowerBound >= 1, selected.upperBound <= total else {
            throw TaskIssue(String(localized:"Choose a valid page range."))
        }
        self.total = total
        range = selected
        automatic = requested == nil && selected.count < total
    }

    // Keep UTF-8 graphemes intact. Prefer explicit page breaks to estimated pages.
    static func excerpt(_ text:String, requested:ClosedRange<Int>?, limit:Int) throws -> (String,Self?) {
        if text.utf8.contains(12) {
            let total = text.utf8.reduce(1) { $0 + ($1 == 12 ? 1 : 0) }
            let pages = try Self(total:total,requested:requested,limit:limit)
            var page = 1, start = text.startIndex
            var end = text.endIndex
            for i in text.utf8.indices where text.utf8[i] == 12 {
                if page == pages.range.upperBound { end = i; break }
                page += 1
                if page == pages.range.lowerBound { start = text.utf8.index(after:i) }
            }
            return (text[start..<end].replacingOccurrences(of:"\u{c}",with:"\n"),pages)
        }
        if text.utf8.count <= characters && requested == nil { return (text,nil) }
        let count = text.count
        if count <= characters && requested == nil { return (text,nil) }
        let pages = try Self(total:max(1,(count + characters - 1)/characters),requested:requested,limit:limit)
        if pages.range.count == pages.total { return (text,pages) }
        let start = text.index(text.startIndex,offsetBy:(pages.range.lowerBound-1)*characters)
        let end = text.index(start,offsetBy:pages.range.count*characters,limitedBy:text.endIndex) ?? text.endIndex
        return (String(text[start..<end]),pages)
    }
}

/// File extensions are hints for legacy encodings, never sufficient to classify binary data.
enum DocumentReader {
    enum Content {
        case text(String, String)
        case paged(String,String,DocumentPages)
        case pdf
        case image
    }
    static var invalid: TaskIssue { TaskIssue(String(localized: "Cannot read this document. It may be encrypted or damaged.")) }
    static var tooLarge: TaskIssue { TaskIssue(String(localized: "Document exceeds the extraction limit.")) }
    static var binary: TaskIssue { TaskIssue(String(localized: "Unsupported binary file. No data was sent.")) }

    static func read(_ data: Data, name: String, requested:ClosedRange<Int>? = nil, limit:Int = DocumentPages.limit()) throws -> Content {
        guard !data.isEmpty else { throw TaskIssue(String(localized: "Empty text file.")) }
        if data.starts(with: "%PDF-".utf8) { return .pdf }
        if data.starts(with: [0x50, 0x4b, 3, 4]) { return try office(data,requested:requested,limit:limit) }
        if data.starts(with: "bplist00".utf8) {
            let value = try PropertyListSerialization.propertyList(from: data, format: nil)
            let xml = try PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0)
            guard xml.count <= MaterialReader.maxBytes else { throw tooLarge }
            return .text(String(decoding: xml, as: UTF8.self), String(localized: "Property list"))
        }
        if data.starts(with: "{\\rtf".utf8) {
            guard let text = NSAttributedString(rtf: data, documentAttributes: nil)?.string else { throw invalid }
            return .text(text, String(localized: "Rich text"))
        }
        if let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
           let identifier = CGImageSourceGetType(source), UTType(identifier as String)?.conforms(to: .image) == true,
           identifier as String != UTType.svg.identifier { return .image }
        // For large plain ASCII logs and source files every byte is a whole
        // grapheme. Validate the entire input before decoding only selected pages.
        if data.count > DocumentPages.characters, (requested != nil || (limit > 0 && limit <= (data.count-1)/DocumentPages.characters)),
           simpleText(data) {
            let width = DocumentPages.characters
            let pages = try DocumentPages(total:1 + (data.count-1)/width,requested:requested,limit:limit)
            let lo = data.startIndex + (pages.range.lowerBound-1)*width
            let hi = data.startIndex + min(data.count,pages.range.upperBound*width)
            return .paged(String(decoding:data[lo..<hi],as:UTF8.self),"UTF-8",pages)
        }
        return try decode(data, name: name)
    }

    // CRLF, explicit page breaks, legacy encodings and binary formats must
    // go through the general decoder. No sampling of unvalidated bytes.
    static func simpleText(_ data: Data) -> Bool {
        data.withUnsafeBytes { bytes in
            var offset = 0
            while offset + 16 <= bytes.count {
                let b = bytes.loadUnaligned(fromByteOffset:offset, as:SIMD16<UInt8>.self)
                // Wrapping subtraction maps printable ASCII to 0...94.
                // TAB/LF map to zero in the other vector. All other bytes map
                // to 129...255, so the minimum accepts exactly the union.
                let control = SIMD16<UInt8>.zero &- ((b &- 9) &>> 1)
                if simd_reduce_max(simd_min(b &- 32,control)) > 94 { return false }
                offset += 16
            }
            return bytes[offset...].allSatisfy { (32...126).contains($0) || $0 == 9 || $0 == 10 }
        }
    }

    static func readable(_ text: String) -> Bool {
        !text.unicodeScalars.contains {
            switch $0.value {
            case 0...8, 11, 14...26, 28...31, 127...159, 0xfffe, 0xffff: return true
            default: return false
            }
        }
    }

    private static func decode(_ data: Data, name: String) throws -> Content {
        let signatures: [([UInt8], String.Encoding, String)] = [
            ([0xff,0xfe,0,0], .utf32LittleEndian, "UTF-32 LE"),
            ([0,0,0xfe,0xff], .utf32BigEndian, "UTF-32 BE"),
            ([0xff,0xfe], .utf16LittleEndian, "UTF-16 LE"),
            ([0xfe,0xff], .utf16BigEndian, "UTF-16 BE"),
            ([0xef,0xbb,0xbf], .utf8, "UTF-8")
        ]
        for (prefix, encoding, label) in signatures where data.starts(with: prefix) {
            guard let value = String(data: data.dropFirst(prefix.count), encoding: encoding), readable(value) else { throw binary }
            return .text(value, label)
        }
        if data.contains(0) {
            // Only infer unmarked UTF-16 from repeated alternating ASCII and null bytes.
            let sample = data.prefix(2048)
            guard data.count.isMultiple(of: 2), sample.count >= 10 else { throw binary }
            let pairs = sample.count / 2
            for (offset, encoding, label) in [(1, String.Encoding.utf16LittleEndian, "UTF-16 LE"), (0, .utf16BigEndian, "UTF-16 BE")] {
                let ascii = (0..<pairs).filter { sample[2*$0+offset] == 0 && (9...126).contains(sample[2*$0+1-offset]) }
                if ascii.count * 3 >= pairs * 2, let value = String(data: data, encoding: encoding), readable(value) {
                    return .text(value, label)
                }
            }
            throw binary
        }
        if let text = String(data: data, encoding: .utf8) {
            guard readable(text) else { throw binary }
            return .text(text, "UTF-8")
        }
        let ext = (name as NSString).pathExtension.lowercased()
        let likelyText = UTType(filenameExtension: ext)?.conforms(to: .text) == true ||
            ["csv","tsv","log","ini","srt","cfg","conf","properties","sql"].contains(ext)
        if likelyText {
            let gb = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
            if let value = String(data: data, encoding: gb), readable(value), value.data(using: gb) == data,
               value.unicodeScalars.contains(where: { (0x3400...0x9fff).contains($0.value) }) {
                return .text(value, "GB18030")
            }
        }
        throw binary
    }

    // Only read known XML members in memory. Never extract paths, attachments or macros.
    private static func office(_ data: Data, requested:ClosedRange<Int>?, limit:Int) throws -> Content {
        guard let archive = try? Archive(data: data, accessMode: .read, pathEncoding: nil) else { throw invalid }
        var entries: [String: Entry] = [:]
        for entry in archive {
            try Task.checkCancellation()
            guard entries.count < 4096 else { throw tooLarge }
            guard entries[entry.path] == nil else { throw invalid }
            entries[entry.path] = entry
        }
        var budget = 32 * 1024 * 1024
        func parse(_ path: String, _ mode: OfficeText.Mode, strings: [String] = []) throws -> OfficeText {
            guard let entry = entries[path], entry.type == .file else { throw invalid }
            guard entry.uncompressedSize <= UInt64(budget) else { throw tooLarge }
            var bytes = Data()
            let checksum = try archive.extract(entry, bufferSize: 32768) { chunk in
                try Task.checkCancellation()
                guard chunk.count <= budget else { throw tooLarge }
                budget -= chunk.count
                bytes.append(chunk)
            }
            guard checksum == entry.checksum, !bytes.contains(0),
                  bytes.range(of: Data("<!DOCTYPE".utf8)) == nil, bytes.range(of: Data("<!ENTITY".utf8)) == nil else { throw invalid }
            let parser = XMLParser(data: bytes)
            parser.shouldProcessNamespaces = true
            parser.shouldResolveExternalEntities = false
            parser.externalEntityResolvingPolicy = .never
            let reader = OfficeText(mode: mode, strings: strings)
            parser.delegate = reader
            let success = parser.parse()
            try Task.checkCancellation()
            if reader.overflow { throw tooLarge }
            guard success && !reader.failed else { throw invalid }
            return reader
        }
        if entries["word/document.xml"] != nil {
            return .text(try parse("word/document.xml", .document).output, String(localized: "Word document"))
        }
        if entries["content.xml"] != nil && entries["META-INF/manifest.xml"] != nil {
            return .text(try parse("content.xml", .openDocument).output, "OpenDocument")
        }
        let slides = entries["ppt/presentation.xml"] != nil
        let excel = entries["xl/workbook.xml"] != nil
        guard slides || excel else { throw TaskIssue(String(localized: "Unsupported archive. Select a document inside it.")) }
        let prefix = slides ? "ppt/slides/slide" : "xl/worksheets/sheet"
        let members = entries.keys.filter {
            $0.hasPrefix(prefix) && $0.hasSuffix(".xml") && Int($0.dropFirst(prefix.count).dropLast(4)) != nil
        }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        guard !members.isEmpty else { throw invalid }
        let pages = try DocumentPages(total:members.count,requested:requested,limit:limit)
        let strings = excel && entries["xl/sharedStrings.xml"] != nil ? try parse("xl/sharedStrings.xml", .shared).strings : []
        var output = ""
        for number in pages.range {
            let path = members[number-1]
            let part = try parse(path, slides ? .document : .sheet, strings: strings)
            let value = part.output.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { continue }
            guard output.utf8.count + value.utf8.count + 128 < MaterialReader.maxBytes else { throw tooLarge }
            output += "[\((path as NSString).lastPathComponent.dropLast(4))]\n" + value + "\n\n"
        }
        return .paged(output, slides ? String(localized: "Presentation") : String(localized: "Spreadsheet"),pages)
    }
}

private final class OfficeText: NSObject, XMLParserDelegate {
    enum Mode { case document, openDocument, shared, sheet }
    let mode: Mode
    var strings: [String]
    var output = ""
    var overflow = false
    var failed = false
    private var startedPage = false
    private var spreadsheet = false
    private var collecting = false
    private var current = ""
    private var cellType = ""
    private var address = ""
    private var written = 0
    private var depth = 0

    init(mode: Mode, strings: [String]) { self.mode = mode; self.strings = strings }

    private func append(_ text: String, _ parser: XMLParser) {
        guard !failed && !overflow else { return }
        written += text.utf8.count
        guard written <= MaterialReader.maxBytes else { overflow = true; parser.abortParsing(); return }
        output += text
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        depth += 1
        guard !Task.isCancelled && depth <= 128 else { overflow = true; parser.abortParsing(); return }
        switch mode {
        case .document:
            if name == "t" { collecting = true }
            if name == "tab" { append("\t", parser) }
            if name == "br" {
                let page = attributes["type"] == "page" || attributes["w:type"] == "page"
                append(page ? "\u{c}" : "\n",parser)
            }
        case .openDocument:
            if name == "page" || (name == "table" && spreadsheet && namespaceURI?.hasSuffix(":table:1.0") == true) {
                if startedPage { append("\u{c}",parser) }
                startedPage = true
            }
            if name == "spreadsheet" { spreadsheet = true }
            if name == "soft-page-break" { append("\u{c}",parser) }
            if name == "p" || name == "h" { collecting = true }
            if name == "s" { append(" ", parser) }
        case .shared:
            if name == "si" { current = "" }
            if name == "t" { collecting = true }
        case .sheet:
            if name == "c" {
                current = ""
                cellType = attributes["t"] ?? ""
                address = String((attributes["r"] ?? "").prefix(24))
            }
            if name == "v" || name == "t" { collecting = true }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters text: String) {
        guard collecting else { return }
        if mode == .sheet || mode == .shared { current += text } else { append(text, parser) }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        depth -= 1
        switch mode {
        case .document, .openDocument:
            if name == "t" && mode == .document { collecting = false }
            if name == "p" || name == "h" { collecting = false; append("\n", parser) }
        case .shared:
            if name == "t" { collecting = false }
            if name == "si" {
                guard strings.count < 250000 else { overflow = true; parser.abortParsing(); return }
                strings.append(current)
            }
        case .sheet:
            if name == "v" || name == "t" { collecting = false }
            if name == "c" && !current.isEmpty {
                if cellType == "s" {
                    guard let index = Int(current), strings.indices.contains(index) else { failed = true; parser.abortParsing(); return }
                    current = strings[index]
                }
                if !address.isEmpty { append(address + "=", parser) }
                append(current, parser)
                append("\t", parser)
            }
            if name == "row" { append("\n", parser) }
        }
    }
}

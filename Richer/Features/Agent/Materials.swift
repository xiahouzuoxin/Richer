import AppKit
import CryptoKit
import ImageIO
import Observation
import PDFKit

struct Material: Identifiable, Sendable {
    enum Source: Sendable {
        case file(URL)
        case image(Data)
        case capture(CGImage)
        case selection(String)
    }
    let id = UUID()
    let name: String
    var source: Source
    var chatReference: UUID?
    var localPath: String? {
        guard case .file(let url) = source, url.isFileURL else { return nil }
        return url.path
    }
    var folder: FolderSource?
    var text = ""
    var bytes = 0
    var pages = 0
    var error: String?
    var ready = false
    var jpeg: Data?
    enum ImageMode: CaseIterable, Sendable {
        case image, text, both
        var title: String {
            switch self {
            case .image: String(localized:"Image")
            case .text: String(localized:"Text")
            case .both: String(localized:"Image + text")
            }
        }
    }
    var includeImage = false
    var imageMode: ImageMode = .image
    var imageChoice: ImageMode?
    var recognized: String?
    var captureText: Task<String, Error>?
    var range: ClosedRange<Int>?
    var automaticPreview = false
    var scannedPreviewDigest: SHA256.Digest?
    mutating func apply(_ pages:DocumentPages?) {
        self.pages = pages?.total ?? 0
        range = pages?.range
        automaticPreview = pages?.automatic ?? false
    }
    var pageInfo: String {
        guard let range, pages > 0 else { return "" }
        return "\(range.lowerBound)–\(range.upperBound) / \(pages)"
    }
    var format: String?
    var detectedType: String?
    var type: String {
        if let detectedType { return detectedType }
        switch source {
        case .selection: return "Text"
        case .image, .capture: return "Image"
        case .file(let url): return url.pathExtension.lowercased() == "pdf" ? "PDF" : "File"
        }
    }
    var usable: Bool { ready && error == nil && (folder != nil || !text.isEmpty || (includeImage && jpeg != nil)) }
    var payload: String {
        if folder != nil { return "[Read-only folder: \(name)]" }
        let scope = pages > 0 && range?.count != pages ? " [Excerpt, pages \(pageInfo). Do not infer unseen pages.]" : ""
        return "[\(name)]" + scope + "\n" + text
    }
}

struct TaskIssue: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

actor MaterialReader {
    static let shared = MaterialReader()
    static let maxBytes = 20 * 1024 * 1024

    func read(_ source: Material, limit:Int = DocumentPages.limit(), extending previous:Material? = nil) async throws -> Material {
        var item = source
        item.scannedPreviewDigest = nil
        let data: Data
        switch source.source {
        case .selection(let value):
            item.text = value
            item.ready = true
            return item
        case .capture(let image):
            try Task.checkCancellation()
            try encode(image, into:&item)
            item.bytes = item.jpeg?.count ?? 0
            item.ready = true
            return item
        case .image(let bytes): data = bytes
        case .file(let url):
            let attrs = try url.resourceValues(forKeys: [
                .isDirectoryKey, .isRegularFileKey, .fileSizeKey, .ubiquitousItemDownloadingStatusKey,
            ])
            if attrs.isDirectory == true {
                item.folder = try FolderSource(url)
                item.detectedType = "Text"
                item.includeImage = false
                item.ready = true
                item.bytes = 0
                return item
            }
            guard attrs.isRegularFile == true else { throw DocumentReader.binary }
            guard attrs.ubiquitousItemDownloadingStatus != .notDownloaded else {
                throw TaskIssue("Download in Finder first.")
            }
            guard (attrs.fileSize ?? 0) <= Self.maxBytes else {
                throw TaskIssue(String(localized: "File exceeds 20 MB."))
            }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            data = try handle.read(upToCount: Self.maxBytes + 1) ?? Data()
        }
        return try await extract(item,data:data,limit:limit,previous:previous)
    }

    private func encode(_ image:CGImage, into item:inout Material) throws {
        guard let jpeg = NSBitmapImageRep(cgImage:image).representation(
            using:.jpeg, properties:[.compressionFactor:0.87]) else { throw DocumentReader.invalid }
        item.detectedType = "Image"
        item.jpeg = jpeg
        if case .file = item.source { return }
        item.source = .image(jpeg)
    }

    func extract(_ source:Material, data:Data, limit:Int, previous:Material?) async throws -> Material {
        var item = source
        try Task.checkCancellation()
        guard data.count <= Self.maxBytes else { throw TaskIssue(String(localized: "File exceeds 20 MB.")) }
        item.bytes = data.count
        let content: DocumentReader.Content
        if case .image = item.source { content = .image }
        else { content = try DocumentReader.read(data, name:item.name, requested:item.range, limit:limit) }
        switch content {
        case .text(let text, let format):
            item.detectedType = "Text"
            item.format = format
            item.includeImage = false
            let (excerpt,pages) = try DocumentPages.excerpt(text,requested:item.range,limit:limit)
            item.apply(pages)
            item.text = excerpt
        case .paged(let text, let format, let pages):
            item.detectedType = "Text"
            item.format = format
            item.includeImage = false
            item.apply(pages)
            item.text = text
        case .pdf:
            item.detectedType = "PDF"
            item.format = "PDF"
            item.includeImage = false
            guard let doc = PDFDocument(data: data), !doc.isLocked else {
                throw TaskIssue("Unlock or repair the PDF first.")
            }
            guard doc.pageCount > 0 else { throw TaskIssue("Empty PDF.") }
            let pages = try DocumentPages(total:doc.pageCount,requested:item.range,limit:limit)
            item.apply(pages)
            item.text = ""
            var first = pages.range.lowerBound
            // Only extend an unchanged scan. A replacement at the same URL must
            // never be combined with text extracted from the previous file.
            if let previous, previous.id == item.id, let digest = previous.scannedPreviewDigest,
               let prefix = previous.range, prefix.lowerBound == first, prefix.upperBound < pages.range.upperBound,
               SHA256.hash(data:data) == digest {
                first = prefix.upperBound + 1
                item.text = previous.text
            }
            for number in first...pages.range.upperBound {
                try Task.checkCancellation()
                // Drain PDFKit's temporary strings and bitmap wrappers page by page.
                var (text, raster) = try autoreleasepool { () throws -> (String, CGImage?) in
                    guard let page = doc.page(at: number - 1) else { throw TaskIssue("Cannot load page \(number).") }
                    let content = page.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    guard content.isEmpty else { return (content, nil) }
                    let thumb = page.thumbnail(of: CGSize(width: 1440, height: 1920), for: .mediaBox)
                    guard let image = thumb.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                        throw TaskIssue("Cannot render page \(number).")
                    }
                    return ("", image)
                }
                if let image = raster {
                    if pages.automatic && item.scannedPreviewDigest == nil {
                        item.scannedPreviewDigest = SHA256.hash(data:data)
                    }
                    do { text = try await OCRService.recognize(image) } catch OCRError.noText {
                        text = "[No text detected]"
                    }
                }
                item.text += "[p.\(number)]\n\(text)\n"
                guard item.text.utf8.count <= Self.maxBytes else { throw TaskIssue("Choose fewer pages.") }
            }
        case .image:
            item.detectedType = "Image"
            guard let src = CGImageSourceCreateWithData(data as CFData, nil),
                let image = CGImageSourceCreateThumbnailAtIndex(
                    src, 0,
                    [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: 2048,
                    ] as CFDictionary)
            else { throw DocumentReader.invalid }
            try encode(image, into:&item)
        }
        guard item.text.utf8.count <= Self.maxBytes else { throw DocumentReader.tooLarge }
        guard item.jpeg != nil || item.text.contains(where: { !$0.isWhitespace }) else {
            throw TaskIssue(String(localized: "No content found."))
        }
        item.ready = true
        return item
    }
}

@Observable @MainActor
final class Materials {
    private(set) var items: [Material] = []
    var notice: String?
    private var reads: [UUID: Task<Void, Never>] = [:]
    var revision = UUID()
    var issue: String? {
        if items.contains(where: { !$0.usable }) {
            return String(localized: "Wait for files, include images or remove unavailable items.")
        }
        if items.reduce(0, { $0 + $1.bytes }) > 50 * 1024 * 1024 { return "Total exceeds 50 MB." }
        return notice
    }

    static func requestsFullDocument(_ input: String) -> Bool {
        let query = input.lowercased()
        let pattern = #"(?:全文|全篇|全部页|所有页|所有幻灯片|所有工作表|全部工作表|全部幻灯片|每一页|整[份本篇个](?:文档|报告|文件|书|pdf)|通读|逐页|\b(?:all (?:pages|slides|sheets|worksheets)|every (?:page|slide|sheet|worksheet)|(?:full|entire|whole) (?:text|file|document|book|report|presentation|spreadsheet|pdf))\b)"#
        let negative = #"(?:不用|不要|无需|不必|不需要|只读|只看|don't|do not|no need|only)"#
        return query.range(of:pattern,options:.regularExpression) != nil &&
            query.range(of:negative + #".{0,16}"# + pattern,options:.regularExpression) == nil
    }

    func expandPreviews() async throws {
        let expected = revision
        var expanded = items
        for i in expanded.indices where expanded[i].automaticPreview {
            var source = expanded[i]
            source.range = 1...source.pages
            expanded[i] = try await MaterialReader.shared.read(source, extending:expanded[i])
            try Task.checkCancellation()
            guard revision == expected else { throw TaskIssue(String(localized:"Input or permissions changed. Run again.")) }
        }
        items = expanded
        revision = UUID()
    }

    // Freeze a transient text input alongside the submitted files without
    // changing the editor's revision or starting an asynchronous file read.
    func including(_ snapshot: Material?) throws -> Materials {
        guard let snapshot else { return self }
        guard items.count < 8 else { throw TaskIssue("Only 8 items fit. Review the list before continuing.") }
        let copy = Materials()
        copy.items = items + [snapshot]
        copy.revision = revision
        copy.notice = notice
        return copy
    }

    func add(_ incoming: [Material]) {
        for item in incoming {
            if case .file(let url) = item.source,
                items.contains(where: {
                    if case .file(let existing) = $0.source {
                        return existing.standardizedFileURL == url.standardizedFileURL
                    }
                    return false
                })
            {
                continue
            }
            guard items.count < 8 else {
                notice = "Only 8 items fit. Review the list before continuing."
                break
            }
            items.append(item)
            load(item)
        }
    }

    func load(_ item: Material, range: ClosedRange<Int>? = nil) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        reads[item.id]?.cancel()
        revision = UUID()
        var pending = item
        pending.folder = nil
        pending.text = ""
        pending.jpeg = nil
        if item.ready { pending.recognized = nil; pending.captureText = nil }
        pending.detectedType = nil
        pending.format = nil
        pending.error = nil
        pending.range = range
        pending.ready = false
        items[index] = pending
        reads[item.id] = Task { [weak self] in
            guard !Task.isCancelled else { return }
            var resolved = pending
            do { resolved = try await MaterialReader.shared.read(pending, extending:item) } catch {
                resolved.error = error.localizedDescription
            }
            guard !Task.isCancelled, let self, let i = self.items.firstIndex(where: { $0.id == item.id }) else {
                return
            }
            self.items[i] = resolved
            self.reads[item.id] = nil
            self.applyMode(i)
        }
    }

    func remove(_ id: UUID) {
        reads.removeValue(forKey: id)?.cancel()
        items.removeAll { $0.id == id }
        revision = UUID()
    }

    func move(_ id: UUID, by offset: Int) {
        guard let i = items.firstIndex(where: { $0.id == id }), items.indices.contains(i + offset) else { return }
        items.swapAt(i, i + offset)
        revision = UUID()
    }

    struct Policy:Equatable {
        var vision = true
        var writing = false
    }
    private(set) var policy = Policy()
    static var legacyTextOnly: Bool { UserDefaults.standard.object(forKey:"richer.sendImage") as? Bool == false }

    func configureImages(vision:Bool, writing:Bool) {
        let next = Policy(vision:vision,writing:writing)
        guard next != policy else { return }
        policy = next
        for i in items.indices { applyMode(i) }
    }

    func chooseImage(_ id:UUID, _ mode:Material.ImageMode) {
        guard let i = items.firstIndex(where:{ $0.id == id }), items[i].jpeg != nil else { return }
        items[i].imageChoice = mode
        applyMode(i)
    }

    func editText(_ id:UUID, _ value:String) {
        guard let i = items.firstIndex(where:{ $0.id == id }), items[i].imageMode != .image else { return }
        items[i].recognized = value
        items[i].text = value
        revision = UUID()
    }

    private func applyMode(_ i:Int) {
        guard let jpeg = items[i].jpeg else { return }
        let id = items[i].id
        let fallback: Material.ImageMode = policy.writing || Self.legacyTextOnly ? .text : .image
        let mode = policy.vision ? items[i].imageChoice ?? fallback : .text
        revision = UUID()
        items[i].imageMode = mode
        items[i].includeImage = mode != .text
        items[i].text = mode == .image ? "" : items[i].recognized ?? ""
        items[i].error = nil
        items[i].ready = mode == .image || items[i].recognized != nil
        guard !items[i].ready, reads[id] == nil else { return }
        let capture = items[i].captureText
        reads[id] = Task { [weak self] in
            let text:String
            var failure:String?
            do {
                if let capture { text = try await capture.value }
                else { text = try await OCRService.recognize(jpeg:jpeg) }
            } catch {
                text = ""
                failure = error.localizedDescription
            }
            guard !Task.isCancelled, let self, let index = self.items.firstIndex(where:{ $0.id == id }) else { return }
            self.reads[id] = nil
            self.items[index].captureText = nil
            self.items[index].recognized = text
            self.applyMode(index)
            if self.items[index].imageMode == .text { self.items[index].error = failure }
        }
    }

    func clear() {
        reads.values.forEach { $0.cancel() }
        reads.removeAll()
        items.removeAll()
        notice = nil
        revision = UUID()
    }
}

extension Material {
    static func files(_ urls: [URL]) -> [Material] {
        urls.filter(\.isFileURL).map { Material(name: $0.lastPathComponent, source: .file($0)) }
    }

    @MainActor static func pasteboard(_ board: NSPasteboard) -> [Material] {
        if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
            !urls.isEmpty
        {
            return files(urls)
        }
        let types: [NSPasteboard.PasteboardType] = [.png, .init("public.jpeg"), .init("public.heic"),
                                                   .init("org.webmproject.webp"), .tiff]
        return (board.pasteboardItems ?? []).compactMap { item in
            guard let type = item.availableType(from: types), let data = item.data(forType: type) else { return nil }
            return Material(name: String(localized: "Image"), source: .image(data))
        }
    }
}

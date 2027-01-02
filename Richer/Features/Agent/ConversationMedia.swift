import SwiftUI
import CryptoKit
import ImageIO

/// Keep image bytes out of text sent to history search, speech and model prompts.
/// N pictures are interleaved with N+1 text fragments, including empty fragments.
struct VisualAnswer {
    static let marker = "\u{FFFC}"
    var text: String
    var images: [Data]
    var parts: [String]?

    static func preview(_ value: String) -> String {
        if let start = value.range(of: "data:image/") {
            return String(value[..<start.lowerBound]).replacingOccurrences(of: marker, with: "")
        }
        return value.replacingOccurrences(of: marker, with: "")
    }

    static func parse(_ value: String, events: [Data]) async -> VisualAnswer {
        guard !events.isEmpty || value.contains("data:image/") else {
            return .init(text: value, images: [], parts: nil)
        }
        var pictures = [Data]()
        var fragments = [""]
        var event = 0
        var rest = value[...]
        // Handle both bare data URLs and Markdown images, including mixed streams.
        let pattern = #"!\[[^\]\n]*\]\(data:image/[^;,\s]+;base64,[A-Za-z0-9+/=]+\)|data:image/[^;,\s]+;base64,[A-Za-z0-9+/=]+|\x{FFFC}"#
        while let range = rest.range(of: pattern, options: .regularExpression) {
            fragments[fragments.count - 1] += rest[..<range.lowerBound]
            let match = String(rest[range])
            rest = rest[range.upperBound...]
            var data: Data?
            if match == marker {
                if event < events.count { data = events[event] }
                event += 1
            } else if pictures.count < 4, let start = match.range(of: "data:image/") {
                let url = String(match[start.lowerBound...])
                data = OutputPicture.inline(url.hasSuffix(")") ? String(url.dropLast()) : url)
            }
            if let data, pictures.count < 4 {
                pictures.append(data)
                fragments.append("")
            } else {
                fragments[fragments.count - 1] += String(localized: "Image unavailable")
            }
        }
        fragments[fragments.count - 1] += rest
        let text = fragments.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return .init(text: text, images: pictures, parts: pictures.isEmpty ? nil : fragments)
    }
}

/// Decode a small display bitmap for the transcript. Open the full image only on demand.
struct RemoveAttachmentAction: View {
    let turnID: UUID
    let source: ChatSession.Attachment
    @Environment(InputViewModel.self) private var vm

    var body: some View {
        if vm.session.chat.pending?.id != turnID {
            Button {
                vm.session.removeAttachmentContext(turnID,source:source)
            } label: {
                Label("Remove from context",systemImage:"xmark.circle.fill")
            }
            .disabled(vm.session.running || vm.session.savingTemporary)
        }
    }
}

private enum HistoryMediaKey: EnvironmentKey { static let defaultValue:HistoryMedia? = nil }
extension EnvironmentValues {
    var historyMedia:HistoryMedia? {
        get { self[HistoryMediaKey.self] }
        set { self[HistoryMediaKey.self] = newValue }
    }
}

struct ImageCloseButton: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        Button { dismiss() } label: {
            Label("Close",systemImage:"xmark").labelStyle(.iconOnly)
                .frame(width:24,height:24).background(.background,in:Circle())
        }.buttonStyle(.plain).keyboardShortcut(.cancelAction).help("Close").padding(8)
    }
}

struct ConversationPicture: View {
    let data: Data
    var input = false
    var localPath: String?
    var removal: RemoveAttachmentAction?
    var key:String?
    @Environment(\.historyMedia) private var archive
    @State private var loaded:Data?
    @State private var retry = false
    private struct Request: Equatable { let retry:Bool; let key:String?; let data:Data; let owner:UUID? }
    @State private var expanded = false
    @State private var preview: CGImage?
    @State private var aspect: CGFloat?

    var body: some View {
        Button {
            if let localPath { OriginalAttachment.open(localPath) }
            else if data.isEmpty && loaded == nil { retry.toggle() }
            else { expanded = true }
        } label: {
            if let preview {
                Image(decorative: preview, scale: 2).resizable().scaledToFit()
                    .frame(maxWidth: input ? 220 : 480, maxHeight: input ? 120 : 250)
                    .clipShape(.rect(cornerRadius: 10))
            } else if let aspect {
                // Retain the layout, not an offscreen decoded bitmap.
                Color.clear.aspectRatio(aspect, contentMode: .fit)
                    .frame(maxWidth: input ? 220 : 480, maxHeight: input ? 120 : 250)
                    .overlay { Image(systemName: "photo") }
            } else {
                Image(systemName: "photo").frame(width: 90, height: 60)
            }
        }
        .buttonStyle(.plain).help(localPath ?? String(localized: "View image")).accessibilityLabel(localPath == nil ? "View image" : "Open attachment")
        .task(id: Request(retry:retry,key:key,data:data,owner:archive?.ownerID)) {
            loaded = nil
            preview = nil
            if data.isEmpty, let key {
                let bytes = await archive?.load(key)
                guard !Task.isCancelled, let bytes else { return }
                loaded = bytes
            }
            let result = await Self.thumbnail(loaded ?? data, size: input ? 440 : 960)
            guard !Task.isCancelled else { return }
            aspect = result.map { CGFloat($0.width) / CGFloat($0.height) }
            preview = result
        }
        .onDisappear { preview = nil; loaded = nil }
        .contextMenu {
            if data.isEmpty && loaded == nil {
                Button("Retry") { retry.toggle() }
            } else {
                Button("View image") { expanded = true }
                PictureActions(data: loaded ?? data)
            }
            removal
        }
        .sheet(isPresented: $expanded) {
            ImageInspector(data:loaded ?? data)
        }
    }

    struct ImageInspector: View {
        let data: Data
        @State private var image: NSImage?
        @State private var zoom = 1.0
        var body: some View {
            VStack {
                GeometryReader { bounds in
                    ScrollView([.horizontal,.vertical]) {
                        if let image {
                            Image(nsImage:image).resizable().scaledToFit()
                                .frame(width:bounds.size.width * zoom,height:bounds.size.height * zoom)
                                .onTapGesture(count:2) { zoom = zoom > 1 ? 1 : 2 }
                        }
                    }
                }
                HStack {
                    PictureActions(data: data)
                    Button { zoom = max(1,zoom - 0.5) } label: { Label("Zoom out",systemImage:"minus.magnifyingglass") }
                        .disabled(zoom <= 1)
                    Button { zoom = min(4,zoom + 0.5) } label: { Label("Zoom in",systemImage:"plus.magnifyingglass") }
                        .disabled(zoom >= 4)
                    Spacer()
                }
            }.padding().frame(width: 660, height: 460).richerSurface().labelStyle(.iconOnly)
             .overlay(alignment:.topTrailing) { ImageCloseButton() }
             .onAppear { image = NSImage(data:data) }
        }
    }

    nonisolated static func thumbnail(_ data: Data, size: Int) async -> CGImage? {
        await ThumbnailDecoder.shared.thumbnail(data,size:size)
    }
}

// Decode one bitmap at a time. Cancelled offscreen rows skip the ImageIO work.
private actor ThumbnailDecoder {
    static let shared = ThumbnailDecoder()
    func thumbnail(_ data:Data,size:Int) -> CGImage? {
        guard !Task.isCancelled,
              let source = CGImageSourceCreateWithData(data as CFData,[kCGImageSourceShouldCache:false] as CFDictionary) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: size
        ] as CFDictionary)
    }
}

private struct PictureActions: View {
    let data: Data
    var body: some View {
        Button("Copy image") { send(false) }
        Button("Save as PNG…") { send(true) }
    }
    private func send(_ save: Bool) {
        guard let rep = NSBitmapImageRep(data: data), let png = rep.representation(using: .png, properties: [:]) else { return }
        do { try AnswerImage.send(png, save: save) } catch { NSApp.presentError(error) }
    }
}

struct AnswerContent: View {
    let answer: String
    let images: [Data]
    let parts: [String]?
    var streaming = false
    var turnID:UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if images.isEmpty && parts == nil {
                if !answer.isEmpty { LinkedAnswer(text:answer,streaming:streaming) }
            } else if let parts, parts.count == images.count + 1 {
                ForEach(parts.indices, id: \.self) { index in
                    let text = parts[index].trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty { LinkedAnswer(text: text) }
                    if index < images.count { ConversationPicture(data:images[index],key:turnID.map { $0.uuidString + "/o/\(index)" }) }
                }
            } else {
                ForEach(images.indices, id: \.self) { index in ConversationPicture(data:images[index],key:turnID.map { $0.uuidString + "/o/\(index)" }) }
                if !answer.isEmpty { LinkedAnswer(text: answer, streaming: streaming) }
            }
        }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
    }
}

/// A model can emit a tracking URL. Show the origin before the user chooses to load it.
struct LinkedAnswer: View {
    let text: String
    var streaming = false
    @Environment(\.automaticAnswer) private var automatic
    struct Part {
        let text: String
        let url: URL?
    }

    static func split(_ text: String) -> [Part] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("https://"), !trimmed.contains(where: \.isWhitespace),
           let url = URL(string: trimmed), ["png","jpg","jpeg","webp"].contains(url.pathExtension.lowercased()) {
            return [Part(text: "", url: url)]
        }
        guard text.contains("!["), text.contains("https://"), !text.contains("```") else {
            return [Part(text: text, url: nil)]
        }
        var remaining = text[...]
        var result = [Part]()
        while result.count < 8, let range = remaining.range(of: #"!\[[^\]\n]*\]\(https://[^\s)]+\)"#, options: .regularExpression),
              let start = remaining[range].range(of: "https://"),
              let url = URL(string: String(remaining[start.lowerBound..<range.upperBound].dropLast())) {
            result.append(Part(text: String(remaining[..<range.lowerBound]), url: url))
            remaining = remaining[range.upperBound...]
        }
        if !remaining.isEmpty { result.append(Part(text: String(remaining), url: nil)) }
        return result
    }

    var body: some View {
        if automatic, let block = PlotBlock.first(text) {
            VStack(alignment: .leading, spacing: 8) {
                if !block.before.isEmpty { AnswerView(source: block.before) }
                if let data = block.payload {
                    if block.vector { VectorAnswer(source: data) }
                    else if let spec = InlineChart.decode(data) { NativePlot(spec: spec) }
                    else { Label("Chart unavailable. View source for details.", systemImage: "exclamationmark.triangle") }
                } else if streaming {
                    Label("Drawing chart…", systemImage: "chart.xyaxis.line").foregroundStyle(.secondary)
                } else {
                    Label("Chart unavailable. View source for details.", systemImage: "exclamationmark.triangle")
                }
                if !block.after.isEmpty { AnswerView(source: block.after, streaming: streaming) }
            }
        } else if streaming || !automatic || !text.utf8.contains(58) || !text.contains("https://") {
            AnswerView(source: text, streaming: streaming)
        } else {
            let parts = Self.split(text)
            ForEach(parts.indices, id: \.self) { i in
                if !parts[i].text.isEmpty { AnswerView(source: parts[i].text) }
                if let url = parts[i].url { RemotePicture(url: url).id(url) }
            }
        }
    }
}

private struct RemotePicture: View {
    let url: URL
    @State private var image: Data?
    @State private var loading = false
    @State private var failed = false
    var body: some View {
        if let image {
            ConversationPicture(data: image)
        } else {
            Button { loading = true } label: {
                Label(failed ? "Retry image" : "Load image", systemImage: "photo")
                Text(verbatim: url.host ?? "").lineLimit(1).foregroundStyle(.secondary)
                if loading { ProgressView().controlSize(.small) }
            }
            .disabled(loading).help(url.absoluteString)
            .task(id: loading) {
                guard loading else { return }
                defer { loading = false }
                do { image = try await ImageDownload.fetch(url) }
                catch { failed = true }
            }
        }
    }
}

private enum ImageDownload {
    static func fetch(_ url: URL) async throws -> Data {
        guard url.scheme == "https", url.host != nil, url.user == nil, url.password == nil else { throw URLError(.badURL) }
        let data = try await DirectConnection.read(URLRequest(url:url),limit:12_000_000,timeout:20) { response in
            guard response.statusCode == 200, response.mimeType?.hasPrefix("image/") == true else {
                throw URLError(.badServerResponse)
            }
        }
        guard let image = OutputPicture.raster(data) else { throw URLError(.cannotDecodeContentData) }
        return image
    }
}

struct VectorAnswer: View {
    let source: String
    @State private var failed = false
    @State private var picture: Data?
    var body: some View {
        Group {
            if let picture, let item = VectorPreview.extract(source) {
                VStack(alignment: .leading, spacing: 8) {
                    if !item.before.isEmpty { AnswerView(source: item.before) }
                    ConversationPicture(data: picture).background(.white, in: .rect(cornerRadius: 10))
                    if !item.after.isEmpty { AnswerView(source: item.after) }
                }
            } else if failed {
                Label("Chart unavailable. View source for details.", systemImage: "exclamationmark.triangle")
            } else {
                Label("Drawing chart…", systemImage: "chart.xyaxis.line").foregroundStyle(.secondary)
            }
        }.task(id: source) {
            failed = false
            picture = nil
            guard let item = VectorPreview.extract(source),
                  let image = await VectorPreview.render(item.svg, size: 2048),
                  !Task.isCancelled else { failed = !Task.isCancelled; return }
            picture = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        }
    }
}


extension ChatSession.Turn {
    var outputDirectory: URL? { tools?.last(where: { $0.outputFolder != nil })?.outputFolder }
}

/// Local provenance stays outside model text, transcripts and exported chats.
/// Only an explicit click performs file lookup. The index expires with system temp files.
enum OutputLink {
    static func index(_ turn: ChatSession.Turn) -> URL {
        var hash = SHA256()
        hash.update(data: Data(turn.id.uuidString.utf8))
        hash.update(data: Data(turn.answer.utf8))
        let key = hash.finalize().map { String(format:"%02x",$0) }.joined()
        return FileManager.default.temporaryDirectory.appendingPathComponent("RicherLink-" + key)
    }

    static func remember(_ turn: ChatSession.Turn) {
        guard let folder = turn.outputDirectory, turn.answer.contains("]("),
              let token = UUID(uuidString:String(folder.lastPathComponent.dropFirst(7))),
              root(token) == folder.standardizedFileURL.resolvingSymlinksInPath().path else { return }
        try? Data(token.uuidString.utf8).write(to:index(turn),options:.atomic)
    }

    private static func root(_ token: UUID) -> String {
        FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("Richer-" + token.uuidString).path
    }

    static func restored(_ turn: ChatSession.Turn) -> URL? {
        guard UserDefaults.standard.object(forKey:HistoryWriter.referencesKey) as? Bool != false,
              let raw = try? String(contentsOf:index(turn),encoding:.utf8),
              let token = UUID(uuidString:raw) else { return nil }
        return URL(fileURLWithPath:root(token),isDirectory:true)
    }

    enum Target: Equatable { case document(URL), finder(URL), unavailable }

    static func target(_ url: URL, folder: URL?) -> Target {
        guard url.scheme == nil || url.isFileURL, url.host?.isEmpty != false,
              !url.absoluteString.hasPrefix("//"),
              let path = url.path(percentEncoded:true).removingPercentEncoding,
              !path.isEmpty, !path.contains("\0"), !path.contains("\\"),
              !path.unicodeScalars.contains(where:{ $0.properties.isBidiControl || $0.properties.generalCategory == .control }),
              !path.split(separator:"/").contains("..") else { return .unavailable }
        // LocalShell uses realpath (/private/var), Foundation standardizes
        // the corresponding file URL to /var. Compare in the same namespace.
        let folder = folder?.standardizedFileURL
        let absolute = path.hasPrefix("/")
        guard absolute || !url.isFileURL else { return .unavailable }
        let resolved: URL
        if absolute {
            resolved = URL(fileURLWithPath:path,isDirectory:false).standardizedFileURL
        } else if let folder {
            resolved = folder.appendingPathComponent(path,isDirectory:false).standardizedFileURL
        } else { return .unavailable }
        guard let folder, resolved.path.hasPrefix(folder.path + "/") else {
            return absolute ? .finder(resolved) : .unavailable
        }
        guard resolved.resolvingSymlinksInPath().path == resolved.path,
              let attrs = try? FileManager.default.attributesOfItem(atPath:resolved.path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              attrs[.referenceCount] as? Int == 1 else { return .unavailable }
        // Restrict automatic handoff to ordinary documents. Launch Services
        // chooses the user's app. Unknown formats and runnable files stay in Finder.
        guard let mode = attrs[.posixPermissions] as? NSNumber, mode.intValue & 0o111 == 0,
              documentExtensions.contains(resolved.pathExtension.lowercased()) else { return .finder(resolved) }
        return .document(resolved)
    }

    private static let documentExtensions: Set<String> = [
        "html", "htm", "ics", "pdf", "txt", "md", "rtf", "csv", "tsv", "json",
        "docx", "xlsx", "pptx", "pages", "numbers", "key", "odt", "ods", "odp",
        "png", "jpg", "jpeg", "heic", "webp", "gif", "tif", "tiff", "svg",
        "m4a", "mp3", "wav", "aiff", "flac", "mp4", "m4v", "mov", "webm"
    ]

    @MainActor private static let shared = makeAction(folder:nil,turn:nil)

    @MainActor static func action(folder: URL?, turn: ChatSession.Turn? = nil) -> OpenURLAction {
        if folder == nil && turn?.tools?.isEmpty != false { return shared }
        return makeAction(folder:folder,turn:turn)
    }

    @MainActor private static func makeAction(folder: URL?, turn: ChatSession.Turn?) -> OpenURLAction {
        OpenURLAction { url in
            if ["http","https"].contains(url.scheme?.lowercased() ?? "") { return .systemAction }
            guard url.scheme == nil || url.isFileURL else { return .discarded }
            let directory = folder ?? turn.flatMap(restored)
            switch target(url,folder:directory) {
            case .document(let file):
                if !NSWorkspace.shared.open(file) {
                    NSWorkspace.shared.activateFileViewerSelecting([file])
                }
            case .finder(let file):
                NSWorkspace.shared.activateFileViewerSelecting([file])
            case .unavailable:
                let alert = NSAlert()
                alert.messageText = String(localized:"File unavailable")
                alert.informativeText = String(localized:"The file may have moved or expired, or this chat has no local output folder.")
                if let window = NSApp.keyWindow { alert.beginSheetModal(for:window) }
                else { alert.runModal() }
            }
            return .handled
        }
    }
}

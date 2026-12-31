import AppKit
import ImageIO

extension PluginKind {
    var inProcess: Bool { self == .capture || self == .captions || self == .dictionary || self == .richer }

    // Stable identities without inserting pseudo-connections in the user's MCP registry.
    static let builtins: [MCPServer] = [PluginKind.capture, .captions, .dictionary, .richer].enumerated().map { index, kind in
        var server = kind.preset()
        server.id = UUID(uuidString:"15D79260-02E5-4338-90AD-2AD9F6703D0\(index)")!
        return server
    }

    private static let captureTools = PluginKind.capture.makeNativeCatalog()
    private static let captionTools = PluginKind.captions.makeNativeCatalog()
    static let captionControls = captionTools.filter { $0.name != "get_transcript" }
    private static let dictionaryTools = PluginKind.dictionary.makeNativeCatalog()
    var nativeCatalog: [MCPTool] {
        switch self {
        case .capture: Self.captureTools
        case .captions: Self.captionTools
        case .dictionary: Self.dictionaryTools
        default: []
        }
    }

    private func makeNativeCatalog() -> [MCPTool] {
        func tool(_ name:String,_ hint:String,_ key:String? = nil,confirm:Bool = false,write:Bool = false,options:String = "") -> MCPTool {
            let field = key.map { "\"\($0)\":{\"type\":\"string\"}" } ?? ""
            let fields = [field,options].filter { !$0.isEmpty }.joined(separator:",")
            let required = key.map { ",\"required\":[\"\($0)\"]" } ?? ""
            return MCPTool(name:name,hint:hint,
                schema:"{\"type\":\"object\",\"properties\":{\(fields)}\(required),\"additionalProperties\":false}",
                readOnly:!write,requiresConfirmation:confirm,repeatableObservation:name == "get_status")
        }
        let output = #""output":{"type":"string","enum":["text","image"],"description":"Default OCR text. Use image for visual analysis."}"#
        lazy var languages = STTLocaleOption.allCases.map { "\"" + $0.code + "\"" }.joined(separator:",")
        lazy var settings = #""locale":{"type":"string","enum":[\#(languages)]},"translateTo":{"type":"string","enum":["off",\#(languages)]}"#
        switch self {
        case .capture:
            let area = output + #","crop":{"type":"array","description":"[left,top,width,height] in percent from top left","items":{"type":"integer","minimum":0,"maximum":100},"minItems":4,"maxItems":4}"#
            return [
                tool("capture_screen","Automatic primary screen. For a specified area supply crop, e.g. top right [50,0,50,50].",confirm:true,options:area),
                tool("capture_window","Automatic. Use app=frontmost for the current non-Richer window, or exact app name or bundle ID.","app",confirm:true,options:output),
                tool("capture_region","Manual selection only when requested or ambiguous. With crop, capture automatically.",confirm:true,options:area),
                tool("recognize_text","OCR an attached image by exact filename.", "filename")
            ]
        case .captions:
            return [
                tool("get_status","Check whether live captions are running. No text."),
                tool("start_captions","Start or resume visible microphone captions. Optional source locale and local translation.",confirm:true,write:true,options:settings),
                tool("configure_captions","Set language or local translation of the open bar.",write:true,options:settings),
                tool("pause_captions","Pause and keep recent text.",write:true),
                tool("stop_captions","End captions and clear the live buffer.",write:true),
                tool("get_transcript","Read recent original speech (800 characters by default).",confirm:true,
                     options:#""seconds":{"type":"integer","minimum":1,"maximum":300},"characters":{"type":"integer","minimum":1,"maximum":3600}"#),
                tool("set_language","Set recognition locale only.","locale",write:true)
            ]
        case .dictionary: return [tool("lookup_word","Look up one word using the configured dictionary.", "word")]
        default: return []
        }
    }
}

extension Coordinator {
    var nativeServers: [MCPServer] {
        PluginKind.builtins.compactMap { server -> MCPServer? in
            guard let kind = server.plugin, !disabledNativeTools.contains(kind.rawValue) else { return nil }
            if kind == .captions && (!resourceAccess.contains(.captions) || disabledNativeTools.contains(PluginKind.richer.rawValue)) {
                var scoped = server
                scoped.resourceAccess = []
                return scoped
            }
            if kind == .richer {
                var scoped = server
                scoped.resourceAccess = resourceAccess
                return scoped
            }
            return kind != .dictionary || skills.list.contains { $0.id == "dictionary" && $0.enabled } ? server : nil
        }
    }
}

// The adapter binds a concrete action before review. No image, audio or
// transcript is acquired during discovery or while waiting for consent.
@MainActor struct NativeAction {
    let name: String
    let arguments: String
    let target: String
    struct Output {
        let text:String
        var jpeg:Data? = nil
        var sources:ChatSession.Sources? = nil
    }
    let returnsImage:Bool
    var explicitlySelected = false
    var scheduleID: UUID? = nil
    let run: @MainActor () async throws -> Output

    static func prepare(_ host:Coordinator,_ server:MCPServer,_ name:String,_ args:MCPClient.Object,
                        _ materials:[Material]) throws -> Self {
        guard host.nativeServers.contains(server), server.localCatalog?.contains(where: { $0.name == name }) == true
        else { throw ToolFailure("Native plugin unavailable.") }
        let invalid = ToolFailure("Invalid plugin arguments.")
        let changed = ToolFailure(String(localized:"Input or permissions changed. Run again."))
        func field(_ key:String) throws -> String {
            guard args.count == 1, let text = args[key] as? String, !text.isEmpty, text.utf8.count <= 256,
                  !text.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { throw invalid }
            return text
        }
        let target:String
        var returnsImage = false
        let operation: @MainActor () async throws -> Output
        switch name {
        case "lookup_word":
            let word = try field("word")
            guard !word.contains(where: \.isWhitespace) else { throw invalid }
            func provider() -> ProviderConfig {
                let id = host.skills.list.first { $0.id == "dictionary" }?.providerID
                return host.providerStore.providers.first { $0.kind.isDictionaryKind && (id == nil || $0.id == id) } ?? .systemDictionary
            }
            let selected = provider()
            target = "macOS Dictionary"
            operation = {
                guard provider() == selected else { throw changed }
                let entry = try await DictionaryService(providerStore:host.providerStore).lookup(text:word,provider:selected)
                return Output(text:entry.sourceLabel + "\n" + entry.plainTextSummary)
            }
        case "recognize_text":
            let file = try field("filename")
            let images = materials.filter { $0.name == file && $0.jpeg != nil }
            guard images.count == 1, let bytes = images[0].jpeg else { throw ToolFailure("Attach one matching image.") }
            target = file
            operation = {
                guard let source = CGImageSourceCreateWithData(bytes as CFData,nil),
                      let image = CGImageSourceCreateImageAtIndex(source,0,nil) else { throw ToolFailure("Unreadable image.") }
                return Output(text:try await OCRService.recognize(image))
            }
        case "capture_region","capture_window","capture_screen":
            let allowed: Set<String> = name == "capture_window" ? ["app","output"] :
                ["crop","output"]
            guard allowed.isSuperset(of:args.keys) else { throw invalid }
            let format = args["output"] ?? "text"
            guard let format = format as? String, ["text","image"].contains(format) else { throw invalid }
            returnsImage = format == "image"
            let app = name == "capture_window" ? args["app"] as? String : nil
            if name == "capture_window" {
                guard let app, !app.isEmpty, app.utf8.count < 256, app.rangeOfCharacter(from:.controlCharacters) == nil else { throw invalid }
            }
            let bound = app == "frontmost" ? try ScreenshotCapture.WindowTarget.current() : nil
            let manual = name == "capture_region" && args["crop"] == nil
            let display = app == nil && !manual ? NSScreen.screens.first : nil
            let displayID = display?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            let frame = display?.frame ?? .zero
            let rect = try crop(args["crop"],in:frame)
            let scope = bound?.owner ?? app ?? (manual ? String(localized:"Selected region") :
                (args["crop"] == nil ? String(localized:"Entire primary display") : String(localized:"Part of the primary display")))
            target = scope + " · " + (format == "image" ? String(localized:"Share screenshot with model") : String(localized:"Share recognized text only"))
            operation = {
                guard ScreenCaptureGuard.isTrusted else { throw ToolFailure(String(localized:"Screen Recording permission required. Open System Settings → Privacy & Security → Screen Recording to enable Richer.")) }
                let image:CGImage?
                if let app { image = try await ScreenshotCapture.window(app,bound:bound,maxEdge:format == "image" ? 1600 : 4096) }
                else {
                    let area:CGRect
                    if manual {
                        guard let picked = await host.regionController.pickRegion() else { throw CancellationError() }
                        area = picked
                    } else {
                        guard let displayID, let current = NSScreen.screens.first,
                              current.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber == displayID,
                              current.frame == frame, !rect.isEmpty else { throw changed }
                        area = rect
                    }
                    try Task.checkCancellation()
                    guard host.nativeServers.contains(server) else { throw changed }
                    image = await ScreenshotCapture.capture(rect:area,excludingRicher:true,maxEdge:format == "image" ? 1600 : nil)
                }
                guard let image else { throw ToolFailure(String(localized:"Screenshot failed.")) }
                try Task.checkCancellation()
                if format == "image" {
                    return Output(text:"Screenshot captured.",jpeg:try await compressed(image))
                }
                return Output(text:try await OCRService.recognize(image))
            }
        default:
            let settings = name == "start_captions" || name == "configure_captions"
            let allowed:Set<String> = settings ? ["locale","translateTo"] : name == "set_language" ? ["locale"] :
                name == "get_transcript" ? ["seconds","characters"] : []
            guard allowed.isSuperset(of:args.keys), !args.isEmpty || (name != "configure_captions" && name != "set_language") else { throw invalid }
            lazy var languages = STTLocaleOption.allCases.map(\.code)
            func language(_ key:String) throws -> String? {
                guard let raw = args[key] else { return nil }
                guard let code = raw as? String, languages.contains(code) || (key == "translateTo" && code == "off") else { throw invalid }
                return code
            }
            let locale = try language("locale"), translation = try language("translateTo")
            if let translation, translation != "off" {
                guard #available(macOS 15, *) else { throw ToolFailure("Local translation requires macOS 15.") }
                guard translation != (locale ?? host.captionController.viewModel?.sttLocale) else {
                    throw ToolFailure("Choose different source and target languages.")
                }
            }
            let seconds = try args["seconds"].map { try integer($0,1...300) }
            let count = try args["characters"].map { try integer($0,1...3600) } ?? 800
            let bar = host.captionController
            let identity = bar.viewModel?.id
            let wasListening = bar.viewModel?.isRecording == true
            switch name {
            case "start_captions": target = String(localized:"Use the microphone until paused or closed")
            case "get_transcript": target = String(localized:"Share up to \(count) recent caption characters")
            default: target = String(localized:"Captions")
            }
            operation = {
                guard identity == bar.viewModel?.id, wasListening == (bar.viewModel?.isRecording == true) else { throw changed }
                if name == "get_status" { return Output(text:bar.status) }
                if name == "stop_captions" { bar.close(); return Output(text:bar.status) }
                if name == "start_captions" {
                    guard MicrophoneGuard.isTrusted && SpeechRecognitionGuard.isTrusted else {
                        throw ToolFailure(String(localized:"Allow microphone and speech recognition in Privacy first."))
                    }
                    host.inputController.viewModel?.stopDictation()
                    if bar.viewModel == nil { bar.show(coordinator:host,startImmediately:false) }
                }
                guard let model = bar.viewModel else { throw ToolFailure("Captions are closed.") }
                if name == "get_transcript" {
                    let text = model.transcript(seconds:seconds,limit:count)
                    return Output(text:text.isEmpty ? "No recent captions." : text)
                }
                if name == "pause_captions" {
                    if model.isRecording { model.toggleMic() }
                } else {
                    model.configure(source:locale,target:translation)
                    if name == "start_captions" {
                        if !model.isRecording { model.toggleMic() }
                        bar.reveal()
                        guard model.isRecording else { throw ToolFailure(model.errorMessage ?? "Microphone unavailable.") }
                        if !wasListening { bar.startedByAgent = true }
                    }
                }
                return Output(text:bar.status)
            }
        }
        return Self(name:name,arguments:try MCPClient.json(args),target:target,returnsImage:returnsImage,run:operation)
    }
}

extension CaptionWindowController {
    var status:String {
        guard let model = viewModel else { return "closed" }
        return (model.isRecording ? "listening" : "paused") + " · " + model.sttLocale + model.translationStatus
    }
}

extension MCPClient {
    @MainActor func discardPreparedAction() { preparedNative = nil }

    @MainActor func performNative(_ name:String,_ args:Object) async throws -> NativeAction.Output {
        let action = preparedNative
        preparedNative = nil
        try Task.checkCancellation()
        guard let action, action.name == name, action.arguments == (try Self.json(args)),
              let host, host.nativeServers.contains(server) else { throw ToolFailure("Review this action again.") }
        let result = try await action.run()
        try Task.checkCancellation()
        guard host.nativeServers.contains(server) else { throw CancellationError() }
        return .init(text:AgentContext.excerpt(result.text,bytes:12000),jpeg:result.jpeg,sources:result.sources)
    }
}

extension NativeAction {
    static func integer(_ raw:Any,_ range:ClosedRange<Int>) throws -> Int {
        guard let value = raw as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
              let number = value as? Int, range.contains(number) else { throw ToolFailure("Invalid range.") }
        return number
    }

    static func crop(_ raw:Any?,in frame:CGRect) throws -> CGRect {
        guard let raw else { return frame }
        guard let values = raw as? [Any], values.count == 4 else { throw ToolFailure("Invalid crop.") }
        let v = try values.map { try integer($0,0...100) }
        guard v[2] > 0, v[3] > 0, v[0]+v[2] <= 100, v[1]+v[3] <= 100 else { throw ToolFailure("Crop outside display.") }
        return CGRect(x:frame.minX + frame.width * CGFloat(v[0])/100,
                      y:frame.maxY - frame.height * CGFloat(v[1]+v[3])/100,
                      width:frame.width * CGFloat(v[2])/100,height:frame.height * CGFloat(v[3])/100)
    }

    nonisolated static func compressed(_ image:CGImage) async throws -> Data {
        try Task.checkCancellation()
        let scale = min(1, 1600 / CGFloat(max(image.width,image.height)))
        if scale == 1, let data = NSBitmapImageRep(cgImage:image).representation(using:.jpeg,properties:[.compressionFactor:0.8]),data.count <= 2_000_000 { return data }
        let w = max(1,Int(CGFloat(image.width)*scale)), h = max(1,Int(CGFloat(image.height)*scale))
        guard let ctx = CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:0,
                                  space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw ToolFailure("Screenshot unavailable.") }
        ctx.interpolationQuality = .medium
        ctx.draw(image,in:CGRect(x:0,y:0,width:w,height:h))
        guard let scaled = ctx.makeImage(),
              let data = NSBitmapImageRep(cgImage:scaled).representation(using:.jpeg,properties:[.compressionFactor:0.8]),
              data.count <= 2_000_000 else { throw ToolFailure("Select a smaller region.") }
        return data
    }
}

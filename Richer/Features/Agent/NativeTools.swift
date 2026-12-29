import AppKit
import ImageIO

extension PluginKind {
    var inProcess: Bool { self == .capture || self == .captions || self == .dictionary }

    // Stable identities without inserting pseudo-connections in the user's MCP registry.
    static let builtins: [MCPServer] = [PluginKind.capture, .captions, .dictionary].enumerated().map { index, kind in
        var server = kind.preset()
        server.id = UUID(uuidString:"15D79260-02E5-4338-90AD-2AD9F6703D0\(index)")!
        return server
    }

    var nativeCatalog: [MCPTool] {
        func tool(_ name:String,_ hint:String,_ key:String? = nil,confirm:Bool = false,write:Bool = false) -> MCPTool {
            let fields = key.map { "\"\($0)\":{\"type\":\"string\"}" } ?? ""
            let required = key.map { ",\"required\":[\"\($0)\"]" } ?? ""
            return MCPTool(name:name,hint:hint,
                schema:"{\"type\":\"object\",\"properties\":{\(fields)}\(required),\"additionalProperties\":false}",
                readOnly:!write,requiresConfirmation:confirm,repeatableObservation:name == "get_status")
        }
        switch self {
        case .capture:
            return [
                tool("capture_region","Ask the user to select an area. Return local OCR text only.",confirm:true),
                tool("capture_window","OCR one visible window of an app by exact name or bundle ID.", "app",confirm:true),
                tool("capture_screen","OCR the primary display including visible windows.",confirm:true),
                tool("recognize_text","OCR an attached image by exact filename.", "filename")
            ]
        case .captions:
            return [
                tool("get_status","Check whether live captions are running. No text."),
                tool("start_captions","Open or resume visible microphone captions until stopped.",confirm:true,write:true),
                tool("stop_captions","Pause listening and preserve the visible text.",write:true),
                tool("get_transcript","Read only the current caption buffer, up to 800 recent characters.",confirm:true),
                tool("set_language","Change speech recognition language of the open bar, e.g. en-US or zh-CN. This does not translate.", "locale",write:true)
            ]
        case .dictionary: return [tool("lookup_word","Look up one word using the configured dictionary.", "word")]
        default: return []
        }
    }
}

extension Coordinator {
    var nativeServers: [MCPServer] {
        PluginKind.builtins.filter { server in
            guard let kind = server.plugin, !disabledNativeTools.contains(kind.rawValue) else { return false }
            return kind != .dictionary || skills.list.contains { $0.id == "dictionary" && $0.enabled }
        }
    }
}

// The adapter binds a concrete action before review. No image, audio or
// transcript is acquired during discovery or while waiting for consent.
@MainActor struct NativeAction {
    let name: String
    let arguments: String
    let target: String
    let run: @MainActor () async throws -> String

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
        let operation: @MainActor () async throws -> String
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
                return entry.sourceLabel + "\n" + entry.plainTextSummary
            }
        case "recognize_text":
            let file = try field("filename")
            let images = materials.filter { $0.name == file && $0.jpeg != nil }
            guard images.count == 1, let bytes = images[0].jpeg else { throw ToolFailure("Attach one matching image.") }
            target = file
            operation = {
                guard let source = CGImageSourceCreateWithData(bytes as CFData,nil),
                      let image = CGImageSourceCreateImageAtIndex(source,0,nil) else { throw ToolFailure("Unreadable image.") }
                return try await OCRService.recognize(image)
            }
        case "capture_region","capture_window","capture_screen":
            let app = name == "capture_window" ? try field("app") : nil
            guard app != nil || args.isEmpty else { throw invalid }
            target = app ?? (name == "capture_region" ? String(localized:"Selected region · share recognized text") :
                String(localized:"Entire primary display · share recognized text"))
            operation = {
                guard ScreenCaptureGuard.isTrusted else { throw ToolFailure(String(localized:"Screen Recording permission required. Open System Settings → Privacy & Security → Screen Recording to enable Richer.")) }
                let image:CGImage?
                if let app { image = try await ScreenshotCapture.window(app) }
                else {
                    let rect:CGRect
                    if name == "capture_region" {
                        guard let area = await host.regionController.pickRegion() else { throw CancellationError() }
                        rect = area
                    } else {
                        guard let display = NSScreen.screens.first else { throw changed }
                        rect = display.frame
                    }
                    try Task.checkCancellation()
                    guard host.nativeServers.contains(server) else { throw changed }
                    image = await ScreenshotCapture.capture(rect:rect)
                }
                guard let image else { throw ToolFailure(String(localized:"Screenshot failed.")) }
                return try await OCRService.recognize(image)
            }
        default:
            let locale = name == "set_language" ? try field("locale") : nil
            guard locale.map({ value in STTLocaleOption.allCases.contains { $0.code == value } }) ?? args.isEmpty else { throw invalid }
            let bar = host.captionController
            let identity = bar.viewModel?.id
            switch name {
            case "start_captions": target = String(localized:"Use the microphone until paused or closed")
            case "get_transcript": target = String(localized:"Share the latest 800 characters of live captions")
            default: target = String(localized:"Captions")
            }
            operation = {
                guard identity == bar.viewModel?.id else { throw changed }
                if name == "get_status" { return bar.status }
                if name == "start_captions" {
                    guard bar.viewModel?.isRecording != true else { return bar.status }
                    guard MicrophoneGuard.isTrusted && SpeechRecognitionGuard.isTrusted else {
                        throw ToolFailure(String(localized:"Allow microphone and speech recognition in Privacy first."))
                    }
                    host.inputController.viewModel?.stopDictation()
                    if let model = bar.viewModel { model.toggleMic() }
                    else { bar.show(coordinator:host) }
                    guard bar.viewModel?.isRecording == true else { throw ToolFailure(bar.viewModel?.errorMessage ?? "Microphone unavailable.") }
                    bar.startedByAgent = true
                    return bar.status
                }
                guard let model = bar.viewModel else { throw ToolFailure("Captions are closed.") }
                if name == "get_transcript" { return model.displayText.isEmpty ? "No captions yet." : String(model.displayText.suffix(800)) }
                if name == "stop_captions" {
                    if model.isRecording { model.toggleMic() }
                } else if let locale {
                    let resume = model.isRecording
                    if resume { model.toggleMic() }
                    model.sttLocale = locale
                    if resume { model.toggleMic() }
                } else { throw invalid }
                return bar.status
            }
        }
        return Self(name:name,arguments:try MCPClient.json(args),target:target,run:operation)
    }
}

extension CaptionWindowController {
    var status:String {
        guard let model = viewModel else { return "closed" }
        return (model.isRecording ? "listening" : "paused") + " · " + model.sttLocale
    }
}

extension MCPClient {
    @MainActor func discardPreparedAction() { preparedNative = nil }

    @MainActor func performNative(_ name:String,_ args:Object) async throws -> String {
        let action = preparedNative
        preparedNative = nil
        try Task.checkCancellation()
        guard let action, action.name == name, action.arguments == (try Self.json(args)),
              let host, host.nativeServers.contains(server) else { throw ToolFailure("Review this action again.") }
        let result = try await action.run()
        try Task.checkCancellation()
        guard host.nativeServers.contains(server) else { throw CancellationError() }
        return AgentContext.excerpt(result,bytes:12000)
    }
}

import SwiftUI
import Translation

struct CaptionView: View {
    @Bindable var viewModel: CaptionViewModel
    var onCopy: () -> Void
    var onSendToInput: () -> Void
    var onClose: () -> Void
    weak var controller:CaptionWindowController? = nil

    var caption = CaptionStyle()
    @State private var hovering = false
    @FocusState private var focused: Bool
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            captionText
            HStack(spacing: 10) {
                micControl
                Text(viewModel.isRecording ? "Listening…" : "Paused")
                    .foregroundStyle(viewModel.isRecording ? Color.red : caption.foreground.opacity(0.72))
                    .font(.callout.weight(.medium))
                if controller?.embedded == true || hovering || focused || voiceOver || !viewModel.isRecording {
                    if viewModel.errorMessage == SpeechRecognitionError.microphoneDenied.errorDescription {
                        PermissionButton(kind: .microphone)
                    } else if viewModel.errorMessage == SpeechRecognitionError.speechRecognitionDenied.errorDescription
                    {
                        PermissionButton(kind: .speech)
                    }
                    Text(Locale.current.localizedString(forIdentifier: viewModel.sttLocale) ?? viewModel.sttLocale)
                        .lineLimit(1).foregroundStyle(caption.foreground.opacity(0.72))
                    languageDeviceMenu
                    translationMenu
                    Spacer()
                    iconButton(systemName: "doc.on.doc", help: "Copy", action: onCopy)
                        .disabled(viewModel.displayText.isEmpty)
                    CaptionSharing(model:viewModel)
                    if controller?.embedded != true {
                        iconButton(systemName:"arrow.up.right.square", help:"Continue in chat", action:onSendToInput)
                            .disabled(viewModel.displayText.isEmpty)
                    }
                    if let controller {
                        if controller.embedded {
                            iconButton(systemName:"arrow.up.left.and.arrow.down.right",help:"Float captions") { controller.detach() }
                        } else {
                            iconButton(systemName:"arrow.down.right.and.arrow.up.left",help:"Dock in chat") { controller.dock() }
                        }
                    }
                    iconButton(systemName: "xmark", help: "End captions", action: onClose)
                } else {
                    Spacer()
                }
            }.focused($focused)
        }
        .padding(.horizontal, controller?.embedded == true ? 14 : 20)
        .padding(.top, controller?.embedded == true ? 18 : 14)
        .padding(.bottom, controller?.embedded == true ? 8 : 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(caption.foreground)
        .background(caption.surface).clipShape(.rect(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Color.primary.opacity(0.12)))
        .overlay(alignment:.top) {
            if let controller {
                Capsule().fill(caption.foreground.opacity(0.32)).frame(width:38,height:4)
                    .frame(width:100,height:20)
                    .overlay(CaptionGrip(controller:controller))
                    .help(controller.embedded ? Text("Drag to float captions") : Text("Move captions"))
            }
        }
        .onHover { hovering = $0 }
        .background {
            if #available(macOS 15, *), let job = viewModel.worker {
                TranslationWorker(model:viewModel, job:job).id(job.id)
            }
        }
    }

    // MARK: - Mic toggle

    private var micControl: some View {
        Button {
            viewModel.toggleMic()
        } label: {
            Image(systemName: viewModel.isRecording ? "mic.fill" : "mic")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(viewModel.isRecording ? AnyShapeStyle(.red) : AnyShapeStyle(caption.foreground.opacity(0.72)))
                .frame(width: 22, height: 22)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(viewModel.isRecording ? "Stop dictating" : "Dictate")
    }

    // MARK: - Language + microphone chooser (reuses STTLocaleOption from InputView)

    private var languageDeviceMenu: some View {
        WindowMenu {
            Section("Language") {
                ForEach(STTLocaleOption.allCases) { option in
                    Button {
                        viewModel.configure(source:option.code)
                    } label: {
                        if viewModel.sttLocale == option.code {
                            Label(option.label, systemImage: "checkmark")
                        } else {
                            Text(option.label)
                        }
                    }
                }
            }
            Section("Microphone") {
                Button {
                    viewModel.sttDeviceUID = nil
                } label: {
                    if viewModel.sttDeviceUID == nil {
                        Label("System default", systemImage: "checkmark")
                    } else {
                        Text("System default")
                    }
                }
                ForEach(AudioDeviceList.availableMicrophones()) { device in
                    Button {
                        viewModel.sttDeviceUID = device.uniqueID
                    } label: {
                        if viewModel.sttDeviceUID == device.uniqueID {
                            Label(device.name, systemImage: "checkmark")
                        } else {
                            Text(device.name)
                        }
                    }
                }
            }
        } label: {
            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(caption.foreground.opacity(0.72))
                .frame(width: 12, height: 22)
                .contentShape(.rect)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(viewModel.isRecording)
        .help("Dictation language & microphone")
    }

    private var translationMenu: some View {
        WindowMenu {
            Button { viewModel.configure(target:"off") } label: {
                if viewModel.translationTarget == nil { Label("Original only",systemImage:"checkmark") }
                else { Text("Original only") }
            }
            if #available(macOS 15, *) {
                Section("Translate on this Mac") {
                    ForEach(STTLocaleOption.allCases.filter { $0.code != viewModel.sttLocale }) { option in
                        Button { viewModel.configure(target:option.code) } label: {
                            if viewModel.translationTarget == option.code { Label(option.label,systemImage:"checkmark") }
                            else { Text(option.label) }
                        }
                    }
                }
                if viewModel.translationTarget != nil {
                    Divider()
                    Toggle("Translation only",isOn:$viewModel.translationOnly)
                }
            } else {
                Text("Translation requires macOS 15 or later.")
            }
        } label: {
            HStack(spacing:4) {
                Image(systemName:"character.bubble")
                if let target = viewModel.translationTarget {
                    Text(verbatim:STTLocaleOption.allCases.first { $0.code == target }?.label ?? target)
                }
            }.lineLimit(1)
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Translation")
    }

    // MARK: - Caption text

    private var captionFontSize: CGFloat { caption.fontSize }
    /// Keep the panel stable as text wraps and font preferences change.
    private var captionMinHeight: CGFloat { controller?.embedded == true ? 66 : 81 }

    @ViewBuilder
    private var captionText: some View {
        if let err = viewModel.errorMessage {
            Text(err)
                .font(.system(size: captionFontSize - 4))
                .foregroundStyle(.orange)
                .lineLimit(3)
                .truncationMode(.tail)
                .help(err)
                .frame(maxWidth: .infinity, minHeight: captionMinHeight, alignment: .bottomLeading)
        } else if let target = viewModel.translationTarget {
            VStack(alignment:.leading,spacing:3) {
                if !viewModel.translationOnly || viewModel.translationText.isEmpty || viewModel.translationError != nil {
                    Text(verbatim:String(viewModel.displayText.suffix(120)))
                        .textSelection(.enabled)
                        .font(.system(size:captionFontSize - 3)).lineLimit(2).truncationMode(.head)
                        .foregroundStyle(caption.foreground.opacity(0.82))
                }
                if let error = viewModel.translationError {
                    Text(verbatim:error).font(.caption).foregroundStyle(.orange).lineLimit(2).help(error)
                } else if viewModel.translationText.isEmpty {
                    Text(verbatim:"→ " + target).font(.caption).foregroundStyle(caption.foreground.opacity(0.7))
                } else {
                    Text(verbatim:String(viewModel.translationText.suffix(180)))
                        .font(.system(size:captionFontSize,weight:.medium)).lineLimit(viewModel.translationOnly ? 3 : 2)
                        .truncationMode(.head).textSelection(.enabled)
                }
            }.frame(maxWidth:.infinity,minHeight:captionMinHeight,maxHeight:captionMinHeight,alignment:.bottomLeading)
        } else if viewModel.displayText.isEmpty {
            Text(viewModel.isRecording ? "Listening…" : "Click the mic to start.")
                .font(.system(size: captionFontSize - 3))
                .foregroundStyle(caption.foreground.opacity(0.72))
                .frame(maxWidth: .infinity, minHeight: captionMinHeight, alignment: .bottomLeading)
        } else {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    // VStack with a leading Spacer + bottom alignment keeps short
                    // captions pinned at the bottom of the viewport (subtitle style);
                    // longer captions overflow upward and ScrollView reveals the tail.
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        Text(viewModel.displayText)
                            .font(.system(size: captionFontSize, weight: .medium))
                            .foregroundStyle(caption.foreground)
                            .multilineTextAlignment(.leading)
                            .textSelection(.enabled)
                            .lineSpacing(3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id("captionTail")
                    }
                    .frame(minHeight: captionMinHeight, alignment: .bottom)
                }
                .frame(maxWidth: .infinity, maxHeight: captionMinHeight)
                .onAppear {
                    proxy.scrollTo("captionTail", anchor: .bottom)
                }
                .onChange(of: viewModel.displayText) {
                    proxy.scrollTo("captionTail", anchor: .bottom)
                }
            }
        }
    }

    // MARK: - Helpers

    private func iconButton(systemName: String, help: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(caption.foreground.opacity(0.72))
                .frame(width: 22, height: 22)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(help).accessibilityLabel(help)
    }
}

@available(macOS 15, *)
private struct TranslationWorker: View {
    let model:CaptionViewModel
    let job:CaptionTranslation
    var body: some View {
        Color.clear.allowsHitTesting(false)
            .translationTask(source:Locale.Language(identifier:job.source),target:Locale.Language(identifier:job.target)) { session in
                do {
                    try await job.consume { segment in
                        try await session.translate(segment).targetText
                    } publish: { text in
                        model.accept(text,from:job)
                    }
                    try Task.checkCancellation()
                    model.complete(job)
                } catch is CancellationError {
                    return
                } catch {
                    if !Task.isCancelled {
                        model.complete(job,error:String(localized:"Translation unavailable. Check language packs or choose another language."))
                    }
                }
            }
    }
}

struct CaptionSharing: View {
    @Bindable var model: CaptionViewModel
    var body: some View {
        Toggle("Send with message", isOn:$model.sendWithMessage)
            .toggleStyle(.switch).controlSize(.mini).font(.caption)
            .fixedSize().help("Include recent original captions with each message")
    }
}

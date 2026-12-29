import SwiftUI

struct CaptionView: View {
    @Bindable var viewModel: CaptionViewModel
    var onCopy: () -> Void
    var onSendToInput: () -> Void
    var onClose: () -> Void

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
                if hovering || focused || voiceOver || !viewModel.isRecording {
                    if viewModel.errorMessage == SpeechRecognitionError.microphoneDenied.errorDescription {
                        PermissionButton(kind: .microphone)
                    } else if viewModel.errorMessage == SpeechRecognitionError.speechRecognitionDenied.errorDescription
                    {
                        PermissionButton(kind: .speech)
                    }
                    Text(Locale.current.localizedString(forIdentifier: viewModel.sttLocale) ?? viewModel.sttLocale)
                        .lineLimit(1).foregroundStyle(caption.foreground.opacity(0.72))
                    languageDeviceMenu
                    Spacer()
                    iconButton(systemName: "doc.on.doc", help: "Copy", action: onCopy)
                        .disabled(viewModel.displayText.isEmpty)
                    iconButton(systemName: "arrow.up.right.square", help: "Send to input window", action: onSendToInput)
                        .disabled(viewModel.displayText.isEmpty)
                    iconButton(systemName: "xmark", help: "Close", action: onClose)
                } else {
                    Spacer()
                }
            }.focused($focused)
        }
        .padding(.horizontal, 20).padding(.vertical, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(caption.foreground)
        .background(caption.surface).clipShape(.rect(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Color.primary.opacity(0.12)))
        .onHover { hovering = $0 }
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
                        viewModel.sttLocale = option.code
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

    // MARK: - Caption text

    private var captionFontSize: CGFloat { caption.fontSize }
    /// Keep the panel stable as text wraps and font preferences change.
    private var captionMinHeight: CGFloat { 81 }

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
        .help(help)
    }
}

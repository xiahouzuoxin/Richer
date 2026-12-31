import AppKit
import SwiftData
import SwiftUI

struct PopupView: View {
    @AppStorage(InterfaceSize.key) private var interface = InterfaceSize.standard
    @AppStorage(ChatText.sizeKey) private var customSize: Int?
    private var answerSize: Int { interface.chatSize(customSize) }
    @AppStorage("richer.markdown") private var automatic = true
    @Bindable var viewModel: PopupViewModel
    @Environment(\.modelContext) private var modelContext
    var onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            actionBar
            if viewModel.intent == .refine {
                RefineOptionsView(
                    options: Binding(
                        get: { viewModel.refineOptions },
                        set: { viewModel.selectOptions($0, modelContext: modelContext) }
                    ), compact: true
                )
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
            }
            if viewModel.intent == .reply {
                ReplyContextView(context: $viewModel.replyContext) {
                    viewModel.run(modelContext: modelContext)
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
            }
            Divider()
            content
        }
        .ignoresSafeArea(.container, edges: .top)
        .richerSurface()
        .clipShape(.rect(cornerRadius: 17))
        .frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            viewModel.runIfNeeded(modelContext: modelContext)
        }
        .onDisappear {
            viewModel.cancel()
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            WindowMenu {
                ForEach([WriteIntent.translate, .refine, .reply, .dictionary], id: \.self) { intent in
                    Button {
                        viewModel.switchTo(intent, modelContext: modelContext)
                    } label: {
                        Label(title(intent), systemImage: symbol(intent))
                    }
                }
            } label: {
                Label(title(viewModel.intent), systemImage: symbol(viewModel.intent)).interfaceFont(.headline)
            }.menuStyle(.borderlessButton).fixedSize()
            if viewModel.isStreaming { ProgressView().controlSize(.small) }
            Spacer()
            Button {
                viewModel.expand()
            } label: {
                Label("Expand task", systemImage: "arrow.up.right")
            }
            Button(action: onClose) { Image(systemName: "xmark") }.help("Close")
        }.buttonStyle(.plain).padding(.horizontal, 17).padding(.vertical, 13)
    }

    private func title(_ intent: WriteIntent) -> LocalizedStringKey {
        switch intent {
        case .refine: "Refine"
        case .translate: "Translate"
        case .reply: "Reply"
        case .dictionary: "Dictionary"
        }
    }

    private func symbol(_ intent: WriteIntent) -> String {
        switch intent {
        case .refine: "wand.and.stars"
        case .translate: "globe"
        case .reply: "arrowshape.turn.up.left"
        case .dictionary: "book"
        }
    }

    private var actionBar: some View {
        HStack(spacing: 8) {
            if viewModel.intent == .translate { translateLanguagePickers }
            Spacer(minLength: 0)
            if viewModel.intent != .dictionary {
                ConnectionMenu(
                    store: viewModel.providerStore,
                    selected: viewModel.selected ?? viewModel.providerStore.activeProvider,
                    session: viewModel.session
                ) {
                    viewModel.selected = $0
                }.disabled(viewModel.isStreaming)
                Button {
                    if viewModel.isStreaming {
                        viewModel.session.stop()
                    } else {
                        viewModel.run(modelContext: modelContext)
                    }
                } label: {
                    Image(systemName: viewModel.isStreaming ? "stop.circle" : "arrow.clockwise")
                }.buttonStyle(.plain).help(viewModel.isStreaming ? "Stop" : "Run with selected model")
            }
        }.padding(.horizontal, 16).padding(.bottom, 6)
    }

    private var translateLanguagePickers: some View {
        HStack(spacing: 6) {
            Picker(
                "",
                selection: Binding(
                    get: { viewModel.sourceOverride ?? "auto" },
                    set: { viewModel.selectSource($0 == "auto" ? nil : $0, modelContext: modelContext) }
                )
            ) {
                Text("Auto-detect").tag("auto")
                ForEach(LanguageOptions.codes, id: \.self) { code in
                    Text(LanguageDetector.displayName(for: code)).tag(code)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .frame(minWidth: 74, maxWidth: .infinity)

            Image(systemName: "arrow.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)

            Picker(
                "",
                selection: Binding(
                    get: { viewModel.targetOverride ?? "auto" },
                    set: { viewModel.selectTarget($0 == "auto" ? nil : $0, modelContext: modelContext) }
                )
            ) {
                Text("Auto").tag("auto")
                ForEach(LanguageOptions.codes, id: \.self) { code in
                    Text(LanguageDetector.displayName(for: code)).tag(code)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .frame(minWidth: 74, maxWidth: .infinity)
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 8) {
            originalSection
            resultSection
        }
        .padding(16)
    }

    @ViewBuilder
    private var originalSection: some View {
        if !viewModel.originalText.isEmpty, viewModel.intent != .dictionary {
            DisclosureGroup(
                viewModel.intent == .reply ? LocalizedStringKey("Incoming message") : LocalizedStringKey("Original")
            ) {
                ScrollView {
                    Text(viewModel.originalText).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 60)
            }.foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var resultSection: some View {
        if let error = viewModel.errorMessage {
            errorSection(error)
        } else if case .dictionary(let entry) = viewModel.result {
            dictionarySection(entry: entry)
        } else {
            textResultSection
        }
    }

    private func dictionarySection(entry: DictionaryEntry) -> DictionaryEntryView {
        DictionaryEntryView(entry: entry, onAddToWordbook: wordbookHandler)
    }

    private var wordbookHandler: (@MainActor () async throws -> Void)? {
        guard viewModel.providerCanWriteWordbook else { return nil }
        return { [vm = viewModel] in try await vm.addToWordbook() }
    }

    @ViewBuilder
    private func errorSection(_ error: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(error, systemImage: "exclamationmark.triangle.fill")
                .interfaceFont(.caption)
                .foregroundStyle(.orange)
            if error
                == String(
                    localized:
                        "Screen Recording permission required. Open System Settings → Privacy & Security → Screen Recording to enable Richer."
                )
            {
                PermissionButton(kind: .screen)
            } else if error.localizedCaseInsensitiveContains("accessibility") {
                Button("Open Privacy Settings") {
                    AccessibilityGuard.openSystemPrivacySettings()
                }
                .controlSize(.small)
            }
        }
    }

    @ViewBuilder
    private var textResultSection: some View {
        Text(resultLabel)
            .interfaceFont(.caption)
            .foregroundStyle(.secondary)
        ScrollView {
            AnswerContent(answer: viewModel.result.streamingText, images: viewModel.session.pictures,
                              parts: viewModel.session.textParts, streaming: viewModel.isStreaming)
                .environment(\.chatTextSize,answerSize)
                .environment(\.automaticAnswer,automatic)
                .font(.system(size: CGFloat(answerSize))).lineSpacing(4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
        .frame(minHeight: 60, maxHeight: 200)

        HStack(spacing: 8) {
            Spacer()
            let isPlaying = SpeechSynthesizer.shared.isPlaying(viewModel.result.asText)
            Button {
                SpeechSynthesizer.shared.toggle(viewModel.result.asText)
            } label: {
                Label(
                    isPlaying ? "Stop reading" : "Read aloud",
                    systemImage: isPlaying ? "speaker.fill" : "speaker.wave.2"
                )
                .labelStyle(.iconOnly)
            }
            .disabled(viewModel.result.isEmpty)
            .help(isPlaying ? "Stop reading" : "Read aloud")
            Button("Copy & Close") {
                NSPasteboard.general.clearContents()
                if NSPasteboard.general.setString(viewModel.result.asText,forType:.string) { onClose() }
            }.disabled(viewModel.result.isEmpty || viewModel.isStreaming)
            Button("Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(viewModel.result.asText, forType: .string)
            }
            .buttonStyle(.borderedProminent).disabled(viewModel.result.isEmpty)
        }
    }

    private var resultLabel: LocalizedStringKey {
        switch viewModel.intent {
        case .refine: "Refined"
        case .translate: "Translation"
        case .reply: "Reply"
        case .dictionary: "Definition"
        }
    }
}

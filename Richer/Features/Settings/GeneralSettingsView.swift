import AppKit
import SwiftUI

struct GeneralSettingsView: View {
    @AppStorage("richer.showDockIcon") private var showDockIcon: Bool = false

    @AppStorage("richer.allowNetworkSpeech") private var networkSpeech = false
    @AppStorage(HistoryWriter.floatingTemporaryKey) private var floatingTemporary = true
    @AppStorage("richer.blank") private var blank = false
    @AppStorage("richer.markdown") private var automatic = true
    @AppStorage("richer.clipboardOnWake") private var clipboard = false
    @AppStorage("richer.sendImage") private var sendImage = true

    @AppStorage("richer.previousDocumentLimit") private var previousLimit = DocumentPages.standard
    @AppStorage(DocumentPages.key) private var pageLimit = DocumentPages.standard

    var body: some View {
        Form {
            Section("Input & output") {
                Picker("Answer display", selection: $automatic) {
                    Text("Automatic").tag(true)
                    Text("Source").tag(false)
                }
                Toggle("Start floating windows in temporary chat", isOn: $floatingTemporary)
                Toggle("Open without selection", isOn: $blank)
                Toggle("Fill empty tasks from clipboard", isOn: $clipboard)
                Text("Only when opening Ask without a selection. Nothing is sent until you run the task.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Include images with recognized text", isOn: $sendImage)
                Text("Applies to new attachments. Turn off for OCR only, or change each image in its preview.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                HStack {
                    Text("Default page limit")
                    Spacer()
                    if pageLimit > 0 {
                        TextField("Pages",value:$pageLimit,format:.number.grouping(.never))
                            .labelsHidden().multilineTextAlignment(.trailing).frame(width:70)
                            .onChange(of:pageLimit) { _,value in
                                if value < 0 { pageLimit = DocumentPages.standard }
                            }
                        Stepper("Pages",value:$pageLimit,in:1...Int.max).labelsHidden()
                    }
                    Toggle("Unlimited",isOn:Binding(get:{ pageLimit == 0 },
                        set:{ unlimited in
                            if unlimited { previousLimit = max(1,pageLimit); pageLimit = 0 }
                            else { pageLimit = max(1,previousLimit) }
                        }))
                        .toggleStyle(.checkbox)
                }
            } header: {
                Text("Document reading")
            } footer: {
                Text("Applies to new attachments. Each PDF page, slide or worksheet counts as one page. Text without page breaks uses 4,000 characters per page. You can always choose a range or read the entire document.")
            }
            HistoryPreferences()
            Section("General") {
                Toggle("Show Dock icon", isOn: $showDockIcon)
                    .onChange(of: showDockIcon) { _, newValue in
                        if !NSApp.windows.contains(where: { $0 is ChatWindow }) { NSApp.setActivationPolicy(newValue ? .regular : .accessory) }
                    }
                Text("When off, Richer lives only in the menu bar.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                LanguageSection()
            }

            Section("Speech Recognition") {
                Toggle(
                    "Allow Apple to process audio online when on-device recognition is unavailable",
                    isOn: $networkSpeech)
            }
        }
        .formStyle(.grouped).toggleStyle(SettingsSwitch()).tint(.blue)
    }
}

private struct LanguageSection: View {
    @State private var selection: String = LanguageSection.currentSelection()

    static func currentSelection() -> String {
        guard let langs = UserDefaults.standard.array(forKey: "AppleLanguages") as? [String],
            let first = langs.first
        else {
            return "system"
        }
        if first.hasPrefix("zh") { return "zh-Hans" }
        if first.hasPrefix("en") { return "en" }
        return "system"
    }

    var body: some View {
        Picker("Language", selection: $selection) {
            Text("Follow System").tag("system")
            Text(verbatim: "English").tag("en")
            Text(verbatim: "简体中文").tag("zh-Hans")
        }
        .onChange(of: selection) { _, newValue in
            apply(newValue)
        }
    }

    private func apply(_ value: String) {
        if value == "system" {
            UserDefaults.standard.removeObject(forKey: "AppleLanguages")
        } else {
            UserDefaults.standard.set([value], forKey: "AppleLanguages")
        }

        let alert = NSAlert()
        alert.messageText = String(localized: "Restart Required")
        alert.informativeText = String(localized: "Language change takes effect after restarting Richer.")
        alert.addButton(withTitle: String(localized: "Restart Now"))
        alert.addButton(withTitle: String(localized: "Later"))

        if alert.runModal() == .alertFirstButtonReturn {
            relaunch()
        }
    }

    private func relaunch() {
        // LaunchServices waits for this instance to release its lock before reopening.
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = [
            "-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.1; done; exec /usr/bin/open \"$2\"", "richer",
            String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundlePath,
        ]
        do {
            try helper.run()
            NSApp.terminate(nil)
        } catch { NSApp.presentError(error) }
    }
}

import AppKit
import SwiftUI
import UserNotifications

struct GeneralSettingsView: View {
    @AppStorage("richer.showDockIcon") private var showDockIcon: Bool = false

    @AppStorage("richer.allowNetworkSpeech") private var networkSpeech = false
    @AppStorage("richer.blank") private var blank = false
    @AppStorage("richer.markdown") private var automatic = true
    @AppStorage("richer.clipboardOnWake") private var clipboard = false
    @AppStorage("richer.sendImage") private var sendImage = true

    @AppStorage("richer.previousDocumentLimit") private var previousLimit = DocumentPages.standard
    @AppStorage(DocumentPages.key) private var pageLimit = DocumentPages.standard

    private func hint(_ text: LocalizedStringKey) -> some View {
        Text(text).interfaceFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    var body: some View {
        Form {
            Section {
                Toggle("Automatically include selection", isOn: Binding(get: { !blank }, set: { blank = !$0 }))
                hint("The Ask shortcut adds selected text or Finder files. Plugin shortcuts always use your selection.")
                Toggle("Use clipboard when no selection is added", isOn: $clipboard)
                hint("Ask fills the input from the clipboard. Nothing is sent until you press Run.")
                Toggle("Send images along with recognized text", isOn: $sendImage)
                hint("Turn off to send only the text extracted from new images. You can change this in each image preview.")
                Picker("Show answers as", selection: $automatic) {
                    Text("Formatted text").tag(true)
                    Text("Original text").tag(false)
                }
                HStack {
                    Text("Pages to read per document")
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
                Text("Input & output")
            } footer: {
                Text("Applies to new attachments. Each PDF page, slide or worksheet counts as one page. Text without page breaks uses 4,000 characters per page. You can always choose a range or read the entire document.")
            }
            HistoryPreferences()
            StoragePreferences()
            Section("General") {
                NotificationPreferences()
                Toggle("Keep Richer in the Dock", isOn: $showDockIcon)
                    .onChange(of: showDockIcon) { _, newValue in
                        if !NSApp.windows.contains(where: { $0 is ChatWindow }) { NSApp.setActivationPolicy(newValue ? .regular : .accessory) }
                    }
                hint("When off, the Dock icon appears only while the standard window is open.")
                LanguageSection()
                Toggle(
                    "Allow Apple to process audio online when on-device recognition is unavailable",
                    isOn: $networkSpeech)
            }
        }
        .formStyle(.grouped).toggleStyle(SettingsSwitch())
    }
}

private struct NotificationPreferences: View {
    @Environment(Coordinator.self) private var coordinator
    @Environment(\.controlActiveState) private var active
    @AppStorage(TaskNotices.key) private var enabled = false
    @State private var blocked = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Toggle("Task notifications", isOn: $enabled)
            Text("Notify me when a task finishes or needs approval while I’m away from the chat.")
                .interfaceFont(.caption).foregroundStyle(.secondary)
            if blocked && enabled {
                Button("Allow notifications in System Settings…") {
                    if let url = URL(string:"x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        }
        .onChange(of: enabled) { _, on in
            coordinator.notices.settingsChanged()
            if on {
                Task { @MainActor in
                    let allowed = try? await UNUserNotificationCenter.current().requestAuthorization(options:[.alert])
                    blocked = allowed != true
                }
            }
        }
        .task(id: active) {
            guard active != .inactive, enabled else { return }
            let status = await UNUserNotificationCenter.current().notificationSettings()
            if !Task.isCancelled { blocked = status.authorizationStatus == .denied }
        }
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
        Picker("App language", selection: $selection) {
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

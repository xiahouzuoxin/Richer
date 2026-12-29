import KeyboardShortcuts
import SwiftUI

struct HotkeysSettingsView: View {
    @Environment(Coordinator.self) private var coordinator
    var body: some View {
        Form {
            Section("Selection") {
                ShortcutRecorder(name: .selectionTranslate, label: "Translate selection", library: coordinator.skills)
                ShortcutRecorder(name: .selectionRefine, label: "Refine selection", library: coordinator.skills)
                ShortcutRecorder(name: .selectionReply, label: "Reply to selection", library: coordinator.skills)
                ShortcutRecorder(name: .selectionDictionary, label: "Look up selection", library: coordinator.skills)
            }
            let custom = coordinator.skills.list.filter {
                !["translate", "refine", "reply", "dictionary"].contains($0.id) && $0.enabled
            }
            if !custom.isEmpty {
                Section("Prompt plugins") {
                    ForEach(custom) { skill in
                        ShortcutRecorder(
                            name: skill.shortcut, label: LocalizedStringKey(skill.displayName),
                            library: coordinator.skills)
                    }
                }
            }
            Section("Screen") {
                ShortcutRecorder(name: .screenshotOCR, label: "Capture & lookup region", library: coordinator.skills)
            }
            Section("Captions") {
                ShortcutRecorder(name: .captionBar, label: "Toggle captions bar", library: coordinator.skills)
            }
            Section("Windows") {
                ShortcutRecorder(name: .floatingWindow, label: "Open Floating Window", library: coordinator.skills)
                ShortcutRecorder(name: .standardWindow, label: "Open Standard Window", library: coordinator.skills)
                ShortcutRecorder(name: .searchChats, label: "Search chats", library: coordinator.skills)
                Text("Search chats works only in the standard window.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

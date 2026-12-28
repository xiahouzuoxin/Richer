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
                Section("Skills") {
                    ForEach(custom) { skill in
                        ShortcutRecorder(
                            name: skill.shortcut, label: LocalizedStringKey(skill.displayName),
                            library: coordinator.skills)
                    }
                }
            }
            let items = coordinator.comparisonStore.available(coordinator.skills.list)
            if !items.isEmpty {
                Section("Compare") {
                    ForEach(items) { item in
                        let choice = item.choice(coordinator.skills.list)
                        ShortcutRecorder(name: choice.shortcut, label: LocalizedStringKey(choice.name),
                                         library: coordinator.skills, items: coordinator.comparisonStore)
                    }
                }
            }
            Section("Screen") {
                ShortcutRecorder(name: .screenshotOCR, label: "Capture & lookup region", library: coordinator.skills)
            }
            Section("Captions") {
                ShortcutRecorder(name: .captionBar, label: "Toggle captions bar", library: coordinator.skills)
            }
            Section("Input window") {
                ShortcutRecorder(name: .inputWindow, label: "Open input window", library: coordinator.skills)
            }
        }
        .formStyle(.grouped)
    }
}

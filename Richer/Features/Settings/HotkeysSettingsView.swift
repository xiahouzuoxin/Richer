import KeyboardShortcuts
import SwiftUI

struct HotkeysSettingsView: View {
    @Environment(Coordinator.self) private var coordinator

    @State private var confirmReset = false
    @State private var revision = 0

    var body: some View {
        // One scroll container with stable AppKit field editors across the viewport.
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                group("Global shortcuts") {
                    recorder(.floatingWindow, "Open Floating Window")
                    recorder(.standardWindow, "Open Standard Window")
                    recorder(.screenshotOCR, "Capture & lookup region")
                    recorder(.captionBar, "Toggle captions bar")
                }
                group("Selection") {
                    ForEach(coordinator.skills.list) { skill in
                        recorder(skill.shortcut, LocalizedStringKey(skill.displayName))
                            .disabled(!skill.enabled)
                    }
                }
                group("Chat shortcuts") {
                    shortcut("Search actions or chats", "⌘K")
                    shortcut("Find in chat", "⌘F")
                    shortcut("Increase chat text size", "⌘+")
                    shortcut("Decrease chat text size", "⌘−")
                    shortcut("Match interface size", "⌘0")
                    shortcut("Send message", "↩")
                    shortcut("Insert a new line", "⇧↩")
                    shortcut("Choose a plugin", "/  ·  $")
                    shortcut("Reference a file in an attached folder", "@")
                    shortcut("Navigate suggestions", "↑  ↓")
                    shortcut("Accept suggestion", "Tab")
                    shortcut("Dismiss suggestions or hide the floating window", "Esc")
                }
                group("Standard window") {
                    shortcut("New task", "⌘N")
                    shortcut("Toggle sidebar", "⇧⌘S")
                    shortcut("Toggle full screen", "⌃⌘F")
                    shortcut("Minimize", "⌘M")
                    shortcut("Close window", "⌘W")
                }
                group("Settings") {
                    shortcut("Save plugin or provider", "⌘S")
                }
                Button("Restore shortcut defaults…") { confirmReset = true }
                    .confirmationDialog("Restore all Richer shortcuts? Custom plugin shortcuts will be cleared.",isPresented:$confirmReset) {
                        Button("Restore defaults",role:.destructive) {
                            let keys: [KeyboardShortcuts.Name] = [.floatingWindow,.standardWindow,.screenshotOCR,.captionBar]
                            KeyboardShortcuts.reset(keys + coordinator.skills.list.map(\.shortcut))
                            revision += 1
                        }
                    }
            }.id(revision).padding(20).frame(maxWidth:.infinity,alignment:.leading)
        }
        .labeledContentStyle(ShortcutRow())
    }

    private struct ShortcutRow: LabeledContentStyle {
        func makeBody(configuration:Configuration) -> some View {
            HStack(spacing:12) {
                configuration.label.fixedSize(horizontal:false,vertical:true)
                Spacer(minLength:0)
                configuration.content.fixedSize()
            }
        }
    }

    private func group<Content:View>(_ title:LocalizedStringKey,
                                     @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment:.leading,spacing:8) {
            Text(title).interfaceFont(.headline).padding(.leading,4)
            VStack(spacing:8, content:content)
                .padding(12).background(.quaternary.opacity(0.5),in:.rect(cornerRadius:10))
        }
    }

    private func recorder(_ name:KeyboardShortcuts.Name, _ label:LocalizedStringKey) -> some View {
        ShortcutRecorder(name:name,label:label,library:coordinator.skills)
            .frame(minHeight:26)
    }

    private func shortcut(_ label:LocalizedStringKey, _ keys:String) -> some View {
        LabeledContent(label) { Text(verbatim:keys).monospaced().foregroundStyle(.secondary) }
            .frame(minHeight:22)
    }
}

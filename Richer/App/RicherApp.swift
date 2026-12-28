import KeyboardShortcuts
import SwiftData
import SwiftUI

@main
struct RicherApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings {
            SettingsScene()
                .environment(appDelegate.coordinator)
                .modelContainer(appDelegate.modelContainer)
                .frame(minWidth: 640, minHeight: 460)
        }
    }
}

struct MenuBarContent: View {
    @Environment(Coordinator.self) private var coordinator
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            menuRow(
                title: "Open Input Window",
                shortcut: KeyboardShortcuts.getShortcut(for: .inputWindow),
                action: { coordinator.openAsk() }
            )

            menuRow(title: "Search chats", shortcut: KeyboardShortcuts.getShortcut(for: .searchChats),
                    action: { coordinator.openHistoryWindow() })
            Divider()
            ForEach(coordinator.skills.list.filter { $0.enabled }) { skill in
                menuRow(
                    title: LocalizedStringKey(skill.displayName),
                    shortcut: KeyboardShortcuts.getShortcut(for: skill.shortcut),
                    action: { coordinator.invoke(skill) })
            }
            menuRow(
                title: "Capture & Look Up", shortcut: KeyboardShortcuts.getShortcut(for: .screenshotOCR),
                action: { coordinator.handleScreenshotOCR() })
            menuRow(
                title: "Captions Bar",
                shortcut: KeyboardShortcuts.getShortcut(for: .captionBar),
                action: { coordinator.openCaptionBar() }
            )

            Divider()

            Button("Settings…") { SettingsNavigator.shared.show(nil, using: openSettings) }
                .keyboardShortcut(",")
            Button("Quit Richer") { NSApp.terminate(nil) }
                .keyboardShortcut("q")
        }
        .padding(12)
        .frame(width: 268).richerSurface()
    }

    @ViewBuilder
    private func menuRow(title: LocalizedStringKey, shortcut: KeyboardShortcuts.Shortcut?, action: (() -> Void)?)
        -> some View
    {
        if let action {
            Button(action: action) {
                HStack {
                    Text(title).lineLimit(1)
                    Spacer()
                    if let shortcut {
                        Text(verbatim: "\(shortcut)")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }.padding(.vertical, 3).contentShape(.rect)
            }.buttonStyle(.plain)
        } else {
            HStack {
                Text(title)
                    .foregroundStyle(.secondary)
                Spacer()
                if let shortcut {
                    Text(verbatim: "\(shortcut)")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                } else {
                    Text("not set")
                        .foregroundStyle(.tertiary)
                        .font(.caption)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
        }
    }
}

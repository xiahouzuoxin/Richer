import KeyboardShortcuts
import SwiftData
import SwiftUI

@main
struct RicherApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        // Keep the launch-time allocator preference local to Richer. In
        // particular, external agents and plugin processes own their heaps.
        if let setting = getenv("MallocSpaceEfficient"), String(cString:setting) == "1" {
            unsetenv("MallocSpaceEfficient")
        }
    }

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
    var closeMenu: () -> Void = {}
    @Environment(Coordinator.self) private var coordinator
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let vm = coordinator.liveSessions.first(where: \.awaitingApproval) {
                menuRow(title:"Review pending request", shortcut:nil) {
                    coordinator.openStandardWindow()
                    if coordinator.inputController.viewModel !== vm { coordinator.select(vm) }
                }
                Divider()
            }
            menuRow(title: "Open Floating Window", shortcut: KeyboardShortcuts.getShortcut(for: .floatingWindow),
                    action: { coordinator.openFloatingWindow() })
            menuRow(title: "Open Standard Window", shortcut: KeyboardShortcuts.getShortcut(for: .standardWindow),
                    action: { coordinator.openStandardWindow() })
            menuRow(title: "Resume last task", shortcut:nil, action:{ coordinator.resumeLastTask() })
            menuRow(title: "Search chats", shortcut: nil,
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

            Button("Settings…") { closeMenu(); SettingsNavigator.shared.show(nil, using: openSettings) }
                .keyboardShortcut(",")
            Button("Quit Richer") { NSApp.terminate(nil) }
                .keyboardShortcut("q")
        }
        .buttonStyle(ActionRowStyle()).padding(6)
        .frame(width: 268)
    }

    private func menuRow(title: LocalizedStringKey, shortcut: KeyboardShortcuts.Shortcut?,
                         action: @escaping () -> Void) -> some View {
        Button {
            closeMenu()
            action()
        } label: {
            HStack {
                Text(title).lineLimit(1)
                Spacer()
                if let shortcut {
                    Text(verbatim: "\(shortcut)").foregroundStyle(.secondary).monospacedDigit()
                }
            }.contentShape(.rect)
        }
    }
}

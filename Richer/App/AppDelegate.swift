import AppKit
import SwiftData
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let lease: InstanceLease
    override init() {
        let directory = URL.applicationSupportDirectory.appendingPathComponent("com.zuoxin.Richer")
        do {
            guard let lease = try InstanceLease(directory: directory) else {
                NSLog("[Richer] Another instance already owns the menu bar")
                exit(EXIT_SUCCESS)
            }
            self.lease = lease
            if lease.firstLaunch { PluginKind.seedDefaults(in:.standard) }
        } catch {
            NSLog("[Richer] Cannot acquire the instance lock: %@", error.localizedDescription)
            exit(EXIT_FAILURE)
        }
        super.init()
    }

    lazy var coordinator = Coordinator()
    lazy var modelContainer: ModelContainer = {
        let schema = HistoryStorage.schema
        do {
            return try HistoryStorage.launch { error in
                let alert = NSAlert(error: error)
                alert.messageText = String(localized: "Could not copy history. Richer is still using the original folder.")
                alert.runModal()
            }
        } catch {
            NSLog("[Richer] History unavailable. Using temporary sessions.")
            HistoryWriter.offline = true
            do {
                return try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)])
            } catch {
                NSAlert(error:error).runModal()
                exit(EXIT_FAILURE)
            }
        }
    }()
    private var privacyWindow: NSWindow?
    private var statusItem: StatusItemController?
    private let servicesHandler = ServicesHandler()

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppAppearance.apply(UserDefaults.standard.string(forKey: "richer.theme") ?? "system")
        NSApp.setActivationPolicy(UserDefaults.standard.bool(forKey: "richer.showDockIcon") ? .regular : .accessory)
        NSApp.servicesProvider = servicesHandler
        servicesHandler.coordinator = coordinator
        NSUpdateDynamicServices()

        coordinator.modelContainer = modelContainer
        LocalShell.migrate(in:.standard)
        coordinator.start()
        statusItem = StatusItemController(coordinator: coordinator, container: modelContainer)
        if CommandLine.arguments.contains("--new-task") { coordinator.openInputWindow() }
        if CommandLine.arguments.contains("--review-permissions") {
            let window = NSWindow(contentViewController: NSHostingController(rootView: PrivacySettingsView().richerSurface()))
            window.title = "Richer · " + String(localized: "Privacy")
            window.setContentSize(NSSize(width: 650, height: 650))
            window.isReleasedWhenClosed = false
            window.center()
            privacyWindow = window
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        coordinator.openStandardWindow()
        return false
    }

    // Closing the standard window must leave the menu bar and global shortcuts alive.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        coordinator.stop()
    }
}

final class ServicesHandler: NSObject {
    weak var coordinator: Coordinator?

    @objc func refineService(
        _ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        guard let text = pboard.string(forType: .string), !text.isEmpty else {
            error.pointee = "No text selected" as NSString
            return
        }
        Task { @MainActor in
            self.coordinator?.openPopup(with: text, intent: .refine)
        }
    }

    @objc func translateService(
        _ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        guard let text = pboard.string(forType: .string), !text.isEmpty else {
            error.pointee = "No text selected" as NSString
            return
        }
        Task { @MainActor in
            self.coordinator?.openPopup(with: text, intent: .translate)
        }
    }
}

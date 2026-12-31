import SwiftUI

/// A one-shot selection for the standard macOS Settings scene, including when it is already open.
@MainActor @Observable final class SettingsNavigator {
    static let shared = SettingsNavigator()
    struct Request: Identifiable {
        let id = UUID()
        let pane: SettingsScene.Pane
        var schedule: String?
        var agent: AgentEngine?
        var skill: Skill?
        var provider: ProviderDraft?
        var addServer = false
        var saved: ((ProviderConfig) -> Void)?
    }

    private(set) var pending: Request?
    @ObservationIgnored weak var window: NSWindow?
    @ObservationIgnored private weak var input: InputPanel?

    func show(_ request: Request?, using open: OpenSettingsAction) {
        pending = request
        if let panel = NSApp.windows.compactMap({ $0 as? InputPanel }).first(where:\.isVisible) {
            input = panel
            panel.level = .normal
        }
        NSApp.activate(ignoringOtherApps:true)
        if let window, window.isVisible || window.isMiniaturized {
            bringForward(window)
        } else {
            open()
            if let window { bringForward(window) }
        }
    }

    func attach(_ settings: NSWindow) {
        guard settings.styleMask.contains(.titled) else { return }
        window = settings
        settings.collectionBehavior = settings.collectionBehavior
            .subtracting([.fullScreenPrimary, .canJoinAllSpaces, .fullScreenNone])
            .union([.fullScreenAuxiliary, .moveToActiveSpace])
        bringForward(settings)
    }

    private func bringForward(_ settings: NSWindow) {
        // A closing menu/popover can restore the previous key window.
        // Order the settings scene after that handoff, at normal document level.
        DispatchQueue.main.async { [weak settings] in
            guard let settings, settings === self.window, settings.isVisible || settings.isMiniaturized else { return }
            if settings.isMiniaturized { settings.deminiaturize(nil) }
            NSApp.activate(ignoringOtherApps: true)
            settings.restoreVisibleFrame()
            settings.makeKeyAndOrderFront(nil)
        }
    }

    func consume() -> Request? {
        defer { pending = nil }
        return pending
    }

    func restoreInput() {
        input?.level = InputPanel.presentationLevel
        input = nil
    }
}

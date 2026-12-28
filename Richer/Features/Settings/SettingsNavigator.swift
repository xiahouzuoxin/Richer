import SwiftUI

/// A one-shot selection for the standard macOS Settings scene, including when it is already open.
@MainActor @Observable final class SettingsNavigator {
    static let shared = SettingsNavigator()
    struct Request: Identifiable {
        let id = UUID()
        let pane: SettingsScene.Pane
        var skill: Skill?
        var compare = false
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
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else { open() }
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

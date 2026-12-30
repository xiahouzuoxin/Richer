import AppKit
import KeyboardShortcuts

extension KeyboardShortcuts.Name {
    static let selectionRefine = Self("selectionRefine", default: .init(.r, modifiers: [.option, .shift]))
    static let selectionTranslate = Self("selectionTranslate", default: .init(.t, modifiers: [.option, .shift]))
    static let selectionReply = Self("selectionReply")
    static let selectionDictionary = Self("selectionDictionary", default: .init(.d, modifiers: [.option, .shift]))
    static let screenshotOCR = Self("screenshotOCR", default: .init(.s, modifiers: [.option, .shift]))
    static let captionBar = Self("captionBar", default: .init(.c, modifiers: [.option, .shift]))
    static let standardWindow = Self("standardWindow")
    // Preserve existing user bindings.
    static let floatingWindow = Self("inputWindow", default: .init(.a, modifiers: [.option]))
}

@MainActor
final class HotkeyManager {
    // KeyboardShortcuts persisted the old default as an ordinary binding.
    static func migrateReplyShortcut() {
        let key = "richer.replyShortcutMigrated"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        if KeyboardShortcuts.getShortcut(for: .selectionReply) == .init(.p, modifiers: [.option, .shift]) {
            KeyboardShortcuts.setShortcut(nil, for: .selectionReply)
        }
        UserDefaults.standard.set(true, forKey: key)
    }

    func register(skills: [Skill], invoke: @escaping @MainActor (Skill) -> Void,
                  screenshot: @escaping @MainActor () -> Void,
                  captions: @escaping @MainActor () -> Void,
                  floating: @escaping @MainActor () -> Void,
                  standard: @escaping @MainActor () -> Void) {
        unregister()
        for skill in skills where skill.enabled {
            KeyboardShortcuts.onKeyDown(for: skill.shortcut) { invoke(skill) }
        }
        KeyboardShortcuts.onKeyDown(for: .screenshotOCR) { screenshot() }
        KeyboardShortcuts.onKeyDown(for: .captionBar) { captions() }
        KeyboardShortcuts.onKeyDown(for: .floatingWindow) { floating() }
        KeyboardShortcuts.onKeyDown(for: .standardWindow) { standard() }
    }

    func unregister() {
        KeyboardShortcuts.removeAllHandlers()
    }
}

import AppKit
import KeyboardShortcuts

extension KeyboardShortcuts.Name {
    static let selectionRefine = Self("selectionRefine", default: .init(.r, modifiers: [.option, .shift]))
    static let selectionTranslate = Self("selectionTranslate", default: .init(.t, modifiers: [.option, .shift]))
    static let selectionReply = Self("selectionReply", default: .init(.p, modifiers: [.option, .shift]))
    static let selectionDictionary = Self("selectionDictionary", default: .init(.d, modifiers: [.option, .shift]))
    static let screenshotOCR = Self("screenshotOCR", default: .init(.s, modifiers: [.option, .shift]))
    static let captionBar = Self("captionBar", default: .init(.c, modifiers: [.option, .shift]))
    static let searchChats: Self = {
        // The recorder registers defaults with Carbon even without an onKeyDown handler.
        let name = Self("searchChats", default: .init(.p, modifiers: [.command]))
        KeyboardShortcuts.disable(name)
        return name
    }()
    static let standardWindow = Self("standardWindow")
    // Preserve existing user bindings.
    static let floatingWindow = Self("inputWindow", default: .init(.a, modifiers: [.option]))
}

@MainActor
final class HotkeyManager {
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

    // Avoid decoding the shortcut from defaults on every editor key event.
    private static var chatSearch = KeyboardShortcuts.getShortcut(for: .searchChats)

    static func refreshChatSearch() {
        KeyboardShortcuts.disable(.searchChats)
        chatSearch = KeyboardShortcuts.getShortcut(for: .searchChats)
    }

    static func matchesChatSearch(_ event: NSEvent) -> Bool {
        guard let shortcut = KeyboardShortcuts.Shortcut(event:event) else { return false }
        return shortcut == chatSearch
    }

    static var searchRegisteredGlobally: Bool { KeyboardShortcuts.isEnabled(for: .searchChats) }

    func unregister() {
        KeyboardShortcuts.removeAllHandlers()
    }
}

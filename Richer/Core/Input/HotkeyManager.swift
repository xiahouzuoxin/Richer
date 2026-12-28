import AppKit
import KeyboardShortcuts

extension KeyboardShortcuts.Name {
    static let selectionRefine = Self("selectionRefine", default: .init(.r, modifiers: [.option, .shift]))
    static let selectionTranslate = Self("selectionTranslate", default: .init(.t, modifiers: [.option, .shift]))
    static let selectionReply = Self("selectionReply", default: .init(.p, modifiers: [.option, .shift]))
    static let selectionDictionary = Self("selectionDictionary", default: .init(.d, modifiers: [.option, .shift]))
    static let screenshotOCR = Self("screenshotOCR", default: .init(.s, modifiers: [.option, .shift]))
    static let captionBar = Self("captionBar", default: .init(.c, modifiers: [.option, .shift]))
    static let searchChats = Self("searchChats", default: .init(.p, modifiers: [.command]))
    static let inputWindow = Self("inputWindow", default: .init(.a, modifiers: [.option]))
}

@MainActor
final class HotkeyManager {
    func register(skills: [Skill], invoke: @escaping @MainActor (Skill) -> Void,
                  screenshot: @escaping @MainActor () -> Void,
                  captions: @escaping @MainActor () -> Void,
                  input: @escaping @MainActor () -> Void, search: @escaping @MainActor () -> Void) {
        unregister()
        for skill in skills where skill.enabled {
            KeyboardShortcuts.onKeyDown(for: skill.shortcut) { invoke(skill) }
        }
        KeyboardShortcuts.onKeyDown(for: .screenshotOCR) { screenshot() }
        KeyboardShortcuts.onKeyDown(for: .captionBar) { captions() }
        KeyboardShortcuts.onKeyDown(for: .searchChats) { search() }
        KeyboardShortcuts.onKeyDown(for: .inputWindow) { input() }
    }

    func unregister() {
        KeyboardShortcuts.removeAllHandlers()
    }
}

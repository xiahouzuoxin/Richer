import AppKit
import os

@MainActor protocol ChatEditorWindow: AnyObject {}

// Both chat windows use the same preference as Appearance. No global event monitor.
enum ChatZoom {
    static func handle(_ event: NSEvent, in window: NSWindow, defaults: UserDefaults = .standard) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard flags == .command || flags == [.command, .shift],
              window.attachedSheet == nil, (window.firstResponder as? NSTextView)?.hasMarkedText() != true else { return false }
        let delta: Int
        switch event.charactersIgnoringModifiers {
        case "+", "=": delta = 1
        case "-" where flags == .command: delta = -1
        case "0" where flags == .command:
            defaults.removeObject(forKey: ChatText.sizeKey)
            return true
        default: return false
        }
        let interface = defaults.string(forKey: InterfaceSize.key).flatMap(InterfaceSize.init(rawValue:)) ?? .standard
        let next = interface.chatSize(defaults.integer(forKey: ChatText.sizeKey)) + delta
        if ChatText.range.contains(next) { defaults.set(next, forKey: ChatText.sizeKey) }
        return true
    }
}

final class InputPanel: NSPanel {
    // A nonactivating panel can take keyboard focus over another app, including
    // its full-screen Space. Keep it below the IME's candidate-window levels.
    static let presentationLevel: NSWindow.Level = .floating

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        AppAppearance.applySolidBackground(to: self)
        self.titleVisibility = .hidden
        for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            standardWindowButton(type)?.isHidden = true
        }
        self.animationBehavior = .none
        self.titlebarAppearsTransparent = true
        self.isMovableByWindowBackground = true
        self.isFloatingPanel = true
        self.level = Self.presentationLevel
        self.collectionBehavior = [
            .canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .transient, .ignoresCycle,
        ]
        self.hidesOnDeactivate = false
        self.isReleasedWhenClosed = false
    }

    weak var commandAnchor: CommandAnchor?
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if ChatZoom.handle(event, in: self) || commandAnchor?.handle(event) == true { return true }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "v",
           attachedSheet == nil, let editor = initialFirstResponder as? RicherInputTextView {
            if let field = firstResponder as? NSTextView, field !== editor && field.isEditable {
                return super.performKeyEquivalent(with: event)
            }
            focusEditor()
            editor.paste(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    func presentForTextInput() {
        if level != Self.presentationLevel { level = Self.presentationLevel }
        if isMiniaturized { deminiaturize(nil) }
        // Remain in the caller's full-screen Space. Activating a regular app here
        // can put its IME in a different app/Space from this nonactivating panel.
        orderFrontRegardless()
        makeKey()
        focusEditor()
    }

    func focusEditor() {
        guard attachedSheet == nil, let editor = initialFirstResponder as? RicherInputTextView,
            editor.window === self, firstResponder !== editor
        else { return }
        if makeFirstResponder(editor) {
            OSSignposter(subsystem: "com.zuoxin.Richer", category: "Interaction").emitEvent("Editor focused")
        }
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

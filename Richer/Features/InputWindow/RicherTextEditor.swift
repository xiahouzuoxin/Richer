import AppKit
import SwiftUI
import os

/// Multi-line text editor that:
/// - Becomes first responder on appear (auto-focus).
/// - Treats plain Enter as "submit" (calls `onSubmit`).
/// - Treats Shift+Enter as a newline insertion.
struct RicherTextEditor: NSViewRepresentable {
    @Binding var text: String
    var fontSize: CGFloat
    var onSubmit: () -> Void
    var onPaste: ((NSPasteboard) -> Bool)? = nil
    var onEscape: (() -> Void)? = nil
    var onDown: (() -> Void)? = nil
    var onCompletion: (() -> Bool)? = nil
    var onCaret: ((NSTextView) -> Void)? = nil
    var wantsNavigation = false
    var onUp: (() -> Bool)? = nil

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = RicherInputTextView.scrollableTextView()
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true

        guard let textView = scrollView.documentView as? NSTextView else {
            return scrollView
        }
        (textView as? RicherInputTextView)?.accept = onPaste
        textView.delegate = context.coordinator
        textView.font = NSFont.systemFont(ofSize: fontSize)
        textView.isRichText = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.backgroundColor = .clear
        textView.textContainerInset = NSSize(width: 0, height: 5)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.string = text

        context.coordinator.textView = textView

        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        guard let textView = nsView.documentView as? NSTextView else { return }
        // Replacing the backing string discards the IME's marked range and
        // dismisses its candidate window while the user is still composing.
        if textView.string != text && !textView.hasMarkedText() {
            textView.string = text
        }
        if !textView.hasMarkedText(), textView.font?.pointSize != fontSize {
            textView.font = .systemFont(ofSize: fontSize)
        }
        context.coordinator.parent = self
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: RicherTextEditor
        weak var textView: NSTextView?

        init(_ parent: RicherTextEditor) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            parent.text = textView.string
            if !textView.hasMarkedText() { parent.onCaret?(textView) }
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard parent.onCaret != nil, let view = notification.object as? NSTextView else { return }
            DispatchQueue.main.async { [weak self, weak view] in
                guard let self, let view, !view.hasMarkedText(), self.parent.text == view.string else { return }
                self.parent.onCaret?(view)
            }
        }

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if !textView.hasMarkedText() {
                if commandSelector == #selector(NSResponder.cancelOperation(_:)), let action = parent.onEscape {
                    action()
                    return true
                }
                if commandSelector == #selector(NSResponder.insertTab(_:)), parent.onCompletion?() == true { return true }
                if commandSelector == #selector(NSResponder.moveUp(_:)), parent.onUp?() == true { return true }
                if commandSelector == #selector(NSResponder.moveDown(_:)),
                    parent.wantsNavigation || textView.selectedRange().location == textView.string.utf16.count,
                    let action = parent.onDown
                {
                    action()
                    return true
                }
            }
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                // Return confirms an IME candidate before it can submit a card.
                if textView.hasMarkedText() { return false }
                let shiftPressed = NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false
                if shiftPressed {
                    textView.insertNewlineIgnoringFieldEditor(nil)
                } else {
                    parent.onSubmit()
                }
                return true
            }
            return false
        }
    }
}

/// Report the real overlay level to the text input system so it can place its
/// candidate UI above Richer, including when another app owns the active Space.
final class RicherInputTextView: NSTextView {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // SwiftUI may create the editor before its hosting view has a window.
        // Register focus on attachment, not on an arbitrary main-queue tick.
        guard let panel = window as? InputPanel else { return }
        panel.initialFirstResponder = self
        if panel.isKeyWindow { panel.focusEditor() }
    }

    var accept: ((NSPasteboard) -> Bool)?
    override func paste(_ sender: Any?) {
        if accept?(.general) != true { super.paste(sender) }
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if accept?(sender.draggingPasteboard) == true { return true }
        return super.performDragOperation(sender)
    }
    override var needsPanelToBecomeKey: Bool { true }

    override func windowLevel() -> Int {
        window?.level.rawValue ?? NSWindow.Level.normal.rawValue
    }
}

/// Placeholder overlay for `RicherTextEditor`, since NSTextView has no built-in placeholder.
struct PlaceholderOverlay: View {
    let text: String
    let isVisible: Bool
    let fontSize: CGFloat

    var body: some View {
        if isVisible {
            Text(text)
                .font(.system(size: fontSize)).lineLimit(1)
                .foregroundStyle(.secondary)
                .padding(5)
                .allowsHitTesting(false)
        }
    }
}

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
    var placeholder = ""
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
        (textView as? RicherInputTextView)?.placeholder = placeholder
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
        (textView as? RicherInputTextView)?.placeholder = placeholder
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
            if parent.text.isEmpty != textView.string.isEmpty { textView.needsDisplay = true }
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
                // Return confirms an IME candidate before it can submit a task.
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
    var placeholder = "" {
        didSet { if placeholder != oldValue { needsDisplay = true } }
    }
    var showsPlaceholder: Bool {
        !placeholder.isEmpty && textStorage?.length == 0 && !hasMarkedText()
    }

    // NSTextView owns marked text before it reaches the SwiftUI binding.
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard showsPlaceholder else { return }
        let inset = textContainerOrigin
        let padding = textContainer?.lineFragmentPadding ?? 0
        (placeholder as NSString).draw(at: NSPoint(x: inset.x + padding, y: inset.y),
            withAttributes: [.font: font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize),
                             .foregroundColor: NSColor.secondaryLabelColor])
    }

    override func unmarkText() {
        super.unmarkText()
        if showsPlaceholder { needsDisplay = true }
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        let before = showsPlaceholder
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        if before != showsPlaceholder { needsDisplay = true }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // SwiftUI may create the editor before its hosting view has a window.
        // Register focus on attachment, not on an arbitrary main-queue tick.
        if let window, window is ChatEditorWindow {
            window.initialFirstResponder = self
            return
        }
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

    override func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        var rect = super.firstRect(forCharacterRange: range, actualRange: actualRange)
        guard window is ChatEditorWindow, let screen = window?.screen,
              !NSScreen.screens.contains(where: { $0.frame.contains(rect.origin) }) else { return rect }
        // An editor in a partially offscreen window can still have key focus.
        let visible = screen.visibleFrame.insetBy(dx: 4, dy: 4)
        rect.origin.x = max(visible.minX, min(rect.minX, visible.maxX - 1))
        rect.origin.y = max(visible.minY, min(rect.minY, visible.maxY - rect.height))
        return rect
    }

    override func windowLevel() -> Int {
        if let panel = window as? InputPanel { return panel.level.rawValue }
        return super.windowLevel()
    }
}

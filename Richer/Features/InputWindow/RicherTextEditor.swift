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
    var mentionColor:NSColor? = nil
    var mentionTokens = Set<String>()
    var placeholder = ""
    var focusRequest:UInt64 = 0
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
        if !text.isEmpty { textView.string = text }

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
        if focusRequest != context.coordinator.parent.focusRequest,
           let window = textView.window, window.isKeyWindow, !textView.hasMarkedText() {
            window.makeFirstResponder(textView)
            textView.setSelectedRange(NSRange(location:textView.string.utf16.count,length:0))
        }
        context.coordinator.parent = self
        context.coordinator.highlight(textView)
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: RicherTextEditor
        private var colored = false

        func highlight(_ view:NSTextView) {
            guard let color = parent.mentionColor, !view.hasMarkedText() else { return }
            let text = view.string
            let hits = InlineMention.parse(text).filter { $0.agent != nil || parent.mentionTokens.contains($0.text) }
            guard colored || !hits.isEmpty, let layout = view.layoutManager else { return }
            if !text.isEmpty {
                layout.removeTemporaryAttribute(.foregroundColor,forCharacterRange:NSRange(location:0,length:text.utf16.count))
                for hit in hits { layout.addTemporaryAttribute(.foregroundColor,value:color,forCharacterRange:hit.range) }
            }
            colored = !hits.isEmpty
        }

        init(_ parent: RicherTextEditor) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            if parent.text.isEmpty != textView.string.isEmpty { textView.needsDisplay = true }
            parent.text = textView.string
            if !textView.hasMarkedText() { parent.onCaret?(textView) }
        }

        private var scheduled = false
        func textViewDidChangeSelection(_ notification: Notification) {
            guard parent.onCaret != nil, let view = notification.object as? NSTextView,
                  view.window?.firstResponder === view, !view.hasMarkedText() else { return }
            guard !scheduled else { return }
            scheduled = true
            DispatchQueue.main.async { [weak self, weak view] in
                guard let self else { return }
                self.scheduled = false
                guard let view, view.window?.firstResponder === view, !view.hasMarkedText(), self.parent.text == view.string else { return }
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

    // With a Dock icon, macOS may create its input-method panel on Richer's
    // desktop even though our nonactivating editor is on another app's Space.
    // Only adopt an off-Space, unowned candidate adjacent to the marked text.
    private weak var candidate: NSPanel?
    private var placement: Task<Void, Never>?
    private var candidateLevel: NSWindow.Level?

    private func placeCandidates() {
        guard window is InputPanel, NSApp.activationPolicy() == .regular,
              hasMarkedText(), candidate == nil, placement == nil else { return }
        placement = Task { @MainActor [weak self] in
            defer { if !Task.isCancelled { self?.placement = nil } }
            // Input methods deliver their window asynchronously. No idle observer.
            for delay in [0, 40, 120, 240] {
                if delay > 0 {
                    do { try await Task.sleep(for:.milliseconds(delay)) } catch { return }
                }
                guard !Task.isCancelled, let self, self.hasMarkedText(), let owner = self.window as? InputPanel,
                      owner.isKeyWindow, owner.firstResponder === self, owner.isOnActiveSpace else { return }
                let caret = self.firstRect(forCharacterRange:self.selectedRange(), actualRange:nil)
                let nearby = caret.insetBy(dx: -64, dy: -64)
                for case let panel as NSPanel in NSApp.windows where panel !== owner &&
                    panel.isVisible && panel.parent == nil && !panel.isOnActiveSpace &&
                    panel.level.rawValue > owner.level.rawValue && panel.level.rawValue < NSWindow.Level.statusBar.rawValue &&
                    panel.frame.intersects(nearby) && !panel.styleMask.contains(.titled) {
                    let level = panel.level
                    self.candidateLevel = level
                    owner.addChildWindow(panel, ordered:.above)
                    panel.level = level
                    self.candidate = panel
                    return
                }
            }
        }
    }

    private func releaseCandidates() {
        placement?.cancel()
        placement = nil
        if let candidate, let owner = candidate.parent as? InputPanel {
            owner.removeChildWindow(candidate)
            if let candidateLevel { candidate.level = candidateLevel }
        }
        candidate = nil
        candidateLevel = nil
    }

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { releaseCandidates() }
        return accepted
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        super.insertText(string, replacementRange: replacementRange)
        if !hasMarkedText() { releaseCandidates() }
    }

    override func unmarkText() {
        super.unmarkText()
        releaseCandidates()
        if showsPlaceholder { needsDisplay = true }
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        let before = showsPlaceholder
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        if hasMarkedText() {
            placeCandidates()
        } else { releaseCandidates() }
        if before != showsPlaceholder { needsDisplay = true }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if !(window is InputPanel) { releaseCandidates() }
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
        guard window is ChatEditorWindow || window is InputPanel, let screen = window?.screen,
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

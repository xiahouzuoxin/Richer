import ApplicationServices
import AppKit
import Carbon.HIToolbox

enum AXFallback {
    // Only an explicit zero is evidence of no selection. Query the count
    // instead of transferring every selected item across the AX connection.
    static func selectedChildCount(pid: pid_t) -> Int? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.04)
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &raw) == .success,
              let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        let focused = raw as! AXUIElement
        AXUIElementSetMessagingTimeout(focused, 0.04)
        var count = 0
        guard AXUIElementGetAttributeValueCount(focused, kAXSelectedChildrenAttribute as CFString, &count) == .success else { return nil }
        return count
    }

    static func readSelectedText(pid: pid_t) -> String? {
        let systemWide = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(systemWide, 0.05)
        var focused: AnyObject?
        guard AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focusedRef = focused
        else { return nil }
        let element = focusedRef as! AXUIElement

        AXUIElementSetMessagingTimeout(element, 0.05)
        var selected: AnyObject?
        if AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &selected) == .success,
           let text = selected as? String, !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty { return text }
        // Some web editors expose only AXSelectedTextRange.
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &raw) == .success,
              let raw, CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(raw as! AXValue, .cfRange, &range), range.length > 0,
              AXUIElementCopyParameterizedAttributeValue(element, kAXStringForRangeParameterizedAttribute as CFString,
                                                         raw, &selected) == .success else { return nil }
        return selected as? String
    }
}

// A short-lived capability bound to an exact editable selection. Never simulate
// Paste into the frontmost app, which may have changed while the model ran.
@MainActor final class SelectionTarget {
    private let source: NSRunningApplication
    private let element: AXUIElement
    private let range: CFRange
    private let original: String
    private let captured = ContinuousClock.now
    private var used = false

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element,name as CFString,&value) == .success else { return nil }
        return value
    }

    private static func current(_ source: NSRunningApplication, text: String) -> (AXUIElement,CFRange)? {
        guard !IsSecureEventInputEnabled(), !source.isTerminated, !text.isEmpty, text.utf8.count <= 120_000 else { return nil }
        let app = AXUIElementCreateApplication(source.processIdentifier)
        AXUIElementSetMessagingTimeout(app,0.04)
        guard let raw = attribute(app,kAXFocusedUIElementAttribute),
              CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        let field = raw as! AXUIElement
        AXUIElementSetMessagingTimeout(field,0.04)
        var writable = DarwinBoolean(false)
        var range = CFRange()
        guard attribute(field,kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole,
              AXUIElementIsAttributeSettable(field,kAXSelectedTextAttribute as CFString,&writable) == .success,
              writable.boolValue, let data = attribute(field,kAXSelectedTextRangeAttribute),
              CFGetTypeID(data) == AXValueGetTypeID(),
              AXValueGetValue(data as! AXValue,.cfRange,&range), range.location >= 0,
              range.length == text.utf16.count,
              let selected = attribute(field,kAXSelectedTextAttribute) as? String,
              selected.utf8.elementsEqual(text.utf8) else { return nil }
        return (field,range)
    }

    init?(_ app: NSRunningApplication, text: String) {
        guard let (field,range) = Self.current(app,text:text) else { return nil }
        source = app
        element = field
        self.range = range
        original = text
    }

    func replace(_ text:String, original question:String) -> Bool {
        guard !used, captured.duration(to:.now) < .seconds(600), question == original,
              !text.isEmpty, let (field,now) = Self.current(source,text:original),
              CFEqual(field,element), now.location == range.location, now.length == range.length else { return false }
        used = true
        return AXUIElementSetAttributeValue(field,kAXSelectedTextAttribute as CFString,text as CFString) == .success
    }
}

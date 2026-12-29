import ApplicationServices
import AppKit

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

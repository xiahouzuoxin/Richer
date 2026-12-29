import ApplicationServices
import AppKit

enum AXFallback {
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

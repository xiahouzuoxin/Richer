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
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &selected) == .success,
              let text = selected as? String
        else { return nil }
        return text
    }
}

import AppKit
import Carbon.HIToolbox

enum SelectionCaptureError: LocalizedError {
    case noSelection
    case accessibilityDenied

    var errorDescription: String? {
        switch self {
        case .noSelection: "No text selection found in the focused app."
        case .accessibilityDenied: "Accessibility permission is required to capture selection."
        }
    }
}

@MainActor
final class SelectionCapture {
    private let pollIntervalMs = 10
    private let timeoutMs = 500

    private var capturing = false

    func capture(from source: NSRunningApplication?, allowCopy: Bool) async throws -> [Material] {
        guard !capturing, !IsSecureEventInputEnabled(), AccessibilityGuard.isTrusted else {
            throw SelectionCaptureError.accessibilityDenied
        }
        capturing = true
        defer { capturing = false }
        guard let app = source, app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { throw SelectionCaptureError.noSelection }
        let pid = app.processIdentifier
        if app.bundleIdentifier != "com.apple.finder" {
            let value = await Task.detached(priority: .userInitiated) { AXFallback.readSelectedText(pid: pid) }.value
            if let value, !value.isEmpty, !IsSecureEventInputEnabled() {
                return [Material(name: app.localizedName ?? "Selection", source: .selection(value))]
            }
            guard allowCopy else { throw SelectionCaptureError.noSelection }
        }
        guard app == NSWorkspace.shared.frontmostApplication, !IsSecureEventInputEnabled() else {
            throw SelectionCaptureError.noSelection
        }
        let board = NSPasteboard.general
        let initial = board.changeCount
        let saved = snapshot(board)
        guard board.changeCount == initial else { throw SelectionCaptureError.noSelection }
        postCommandC()
        for _ in 0..<(timeoutMs / pollIntervalMs) {
            try await Task.sleep(for: .milliseconds(Int(pollIntervalMs)))
            let changed = board.changeCount
            guard changed != initial else { continue }
            guard app == NSWorkspace.shared.frontmostApplication else { break }
            var values = Material.pasteboard(board)
            if values.isEmpty, let text = board.string(forType: .string), !text.isEmpty {
                values = [Material(name: app.localizedName ?? "Selection", source: .selection(text))]
            }
            guard board.changeCount == changed else { break }
            restore(board, items: saved)
            if !values.isEmpty { return values }
            break
        }
        throw SelectionCaptureError.noSelection
    }

    private func snapshot(_ pasteboard: NSPasteboard) -> [NSPasteboardItem] {
        guard let items = pasteboard.pasteboardItems else { return [] }
        return items.map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) {
                    copy.setData(data, forType: type)
                }
            }
            return copy
        }
    }

    private func restore(_ pasteboard: NSPasteboard, items: [NSPasteboardItem]) {
        pasteboard.clearContents()
        if !items.isEmpty {
            pasteboard.writeObjects(items)
        }
    }

    private func postCommandC() {
        let source = CGEventSource(stateID: .combinedSessionState)
        let cmdDown = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Command), keyDown: true)
        let cDown = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: true)
        cDown?.flags = .maskCommand
        let cUp = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: false)
        cUp?.flags = .maskCommand
        let cmdUp = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Command), keyDown: false)

        let location = CGEventTapLocation.cghidEventTap
        cmdDown?.post(tap: location)
        cDown?.post(tap: location)
        cUp?.post(tap: location)
        cmdUp?.post(tap: location)
    }
}

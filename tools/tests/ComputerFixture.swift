import AppKit

// Standalone synthetic app. Never open an existing document or use the clipboard.
@main struct ComputerFixture {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 340, height: 190),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Richer AX fixture"
        let field = NSTextField(string: "before-123")
        let hidden = NSSecureTextField(string: "fixture-secret")
        let check = NSButton(checkboxWithTitle: "Fixture switch", target: nil, action: nil)
        let stack = NSStackView(views: [field, hidden, check])
        stack.orientation = .vertical
        stack.frame = NSRect(x: 12, y: 12, width: 316, height: 160)
        window.contentView?.addSubview(stack)
        window.center()
        window.makeKeyAndOrderFront(nil)
        app.activate(ignoringOtherApps: true)
        Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
            if field.stringValue == "after-456" && check.state == .on {
                window.title = "Verified both actions"
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 45) { app.terminate(nil) }
        app.run()
    }
}

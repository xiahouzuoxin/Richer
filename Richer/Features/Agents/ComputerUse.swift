import AppKit
import ApplicationServices
import Carbon
import SwiftUI

struct ComputerTarget: Identifiable, Equatable, Sendable {
    let id: pid_t
    let name: String
    let bundle: String
    let launched: Date?

    init?(_ app: NSRunningApplication) {
        guard let bundle = app.bundleIdentifier, let name = app.localizedName, app.activationPolicy == .regular,
              !app.isTerminated, app.processIdentifier != getpid() else { return nil }
        self.id = app.processIdentifier
        self.bundle = bundle
        self.name = name
        launched = app.launchDate
    }
    var valid: Bool {
        guard let current = NSRunningApplication(processIdentifier: id) else { return false }
        return current.bundleIdentifier == bundle && current.launchDate == launched && !current.isTerminated
    }
}

struct ComputerPicker: View {
    @Binding var target: ComputerTarget?
    @Environment(\.dismiss) private var dismiss
    @State private var apps: [ComputerTarget] = []
    @State private var trusted = AccessibilityGuard.isTrusted
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Computer Use", systemImage: "macwindow").font(.title2.bold())
            Text("Select one app for this task. Richer previews its accessible window content before sharing it with your model. Approve each change separately.")
                .fixedSize(horizontal: false, vertical: true).foregroundStyle(.secondary)
            if !trusted {
                HStack {
                    PermissionButton(kind: .accessibility)
                    Button("Re-check") { trusted = AccessibilityGuard.isTrusted }
                }
            }
            List(apps) { app in
                Button {
                    target = app
                    dismiss()
                } label: {
                    HStack {
                        if let icon = NSRunningApplication(processIdentifier: app.id)?.icon {
                            Image(nsImage: icon).resizable().frame(width: 24, height: 24)
                        }
                        Text(verbatim: app.name)
                        Spacer()
                        if target == app { Image(systemName: "checkmark").foregroundStyle(.blue) }
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(!trusted)
            }.frame(height: 235).scrollContentBackground(.hidden)
            HStack {
                Button("Disconnect") { target = nil; dismiss() }.disabled(target == nil)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }.padding(20).frame(width: 430).richerSurface()
        .onAppear { apps = NSWorkspace.shared.runningApplications.compactMap(ComputerTarget.init).sorted { $0.name < $1.name } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            trusted = AccessibilityGuard.isTrusted
        }
    }
}

// No global mouse or keyboard events. IDs are valid only in the most recent window snapshot.
actor ComputerSession {
    struct Action: Codable, Equatable {
        let kind: String
        let element: Int
        var text: String?
    }
    private struct Node {
        let element: AXUIElement
        let label: String
        let actions: [String]
    }
    private let target: ComputerTarget
    private var window: AXUIElement?
    private var nodes: [Node] = []

    init(_ target: ComputerTarget) { self.target = target }
    private func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &result) == .success else { return nil }
        return result
    }
    private func string(_ element: AXUIElement, _ key: String) -> String {
        guard let value = attribute(element, key) as? String else { return "" }
        return String(value.prefix(480))
    }
    private func validate() throws {
        try Task.checkCancellation()
        guard target.valid, AXIsProcessTrusted(), !IsSecureEventInputEnabled() else {
            throw TaskIssue(String(localized: "Check Accessibility, exit secure input and select the app again."))
        }
    }
    private func focused() throws -> AXUIElement {
        try validate()
        let app = AXUIElementCreateApplication(target.id)
        AXUIElementSetMessagingTimeout(app, 0.15)
        guard let value = attribute(app, kAXFocusedWindowAttribute) ?? attribute(app, kAXMainWindowAttribute),
              CFGetTypeID(value) == AXUIElementGetTypeID() else {
            throw TaskIssue(String(localized: "Open a window in the selected app and try again."))
        }
        return value as! AXUIElement
    }
    private func belongs(_ item: AXUIElement) -> Bool {
        var pid: pid_t = 0
        return AXUIElementGetPid(item, &pid) == .success && pid == target.id
    }
    private func describe(_ item: AXUIElement) -> Node? {
        guard belongs(item) else { return nil }
        AXUIElementSetMessagingTimeout(item, 0.12)
        let role = string(item, kAXRoleAttribute)
        let subrole = string(item, kAXSubroleAttribute)
        guard !role.isEmpty, subrole != kAXSecureTextFieldSubrole, subrole != kAXCloseButtonSubrole,
              subrole != kAXMinimizeButtonSubrole, subrole != kAXZoomButtonSubrole else { return nil }
        var parts = [role]
        for key in [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute] {
            let part = string(item, key)
            if !part.isEmpty && !parts.contains(part) { parts.append(part) }
        }
        var actions: [String] = []
        var names: CFArray?
        if AXUIElementCopyActionNames(item, &names) == .success, let supported = names as? [String] {
            for (action, key) in Self.actions where supported.contains(key) { actions.append(action) }
        }
        if [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role) {
            var settable = DarwinBoolean(false)
            if AXUIElementIsAttributeSettable(item, kAXValueAttribute as CFString, &settable) == .success && settable.boolValue {
                actions.append("replace")
            }
        }
        return Node(element: item, label: parts.joined(separator: " · "), actions: actions)
    }
    private static let actions = ["press": kAXPressAction, "increment": kAXIncrementAction, "decrement": kAXDecrementAction,
                                  "scrollDown": "AXScrollDownByPage", "scrollUp": "AXScrollUpByPage"]

    func snapshot() throws -> String {
        let root = try focused()
        if let window, !CFEqual(root, window) { throw TaskIssue(String(localized: "Window changed. Run again.")) }
        window = root
        nodes = []
        var queue = [root], index = 0, bytes = 0
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while index < queue.count && nodes.count < 100 && bytes < 16_000 && ContinuousClock.now < deadline {
            try Task.checkCancellation()
            let item = queue[index]
            index += 1
            guard let node = describe(item) else { continue }
            if node.label.contains(" · ") || !node.actions.isEmpty {
                nodes.append(node)
                bytes += node.label.utf8.count
            }
            if queue.count < 240 {
                var children: CFArray?
                if AXUIElementCopyAttributeValues(item, kAXChildrenAttribute as CFString, 0, min(64, 240 - queue.count), &children) == .success,
                   let items = children as? [AXUIElement] { queue += items }
            }
        }
        try validate()
        guard !nodes.isEmpty else { throw TaskIssue(String(localized: "No accessible content in this window.")) }
        return nodes.enumerated().map { "\($0.offset) [\($0.element.actions.joined(separator: ","))] \($0.element.label)" }.joined(separator: "\n")
    }

    func preview(_ action: Action) throws -> String {
        guard nodes.indices.contains(action.element), nodes[action.element].actions.contains(action.kind) else {
            throw TaskIssue(String(localized: "Invalid control or action."))
        }
        let node = nodes[action.element]
        if action.kind == "replace" {
            guard let text = action.text, !text.isEmpty, text.utf8.count <= 4096 else { throw TaskIssue("Invalid text.") }
            return String(localized: "Replace entire field") + "\n" + node.label + "\n→ " + text
        }
        return action.kind + " · " + node.label
    }

    func perform(_ action: Action) throws {
        _ = try preview(action)
        let node = nodes[action.element]
        let root = try focused()
        guard let window, CFEqual(root, window),
              let owner = attribute(node.element, kAXWindowAttribute), CFEqual(owner, window),
              let live = describe(node.element), live.label == node.label, live.actions.contains(action.kind) else {
            throw TaskIssue(String(localized: "Window changed. Run again."))
        }
        try validate()
        let result: AXError
        if action.kind == "replace", let text = action.text {
            result = AXUIElementSetAttributeValue(node.element, kAXValueAttribute as CFString, text as CFString)
        } else if let key = Self.actions[action.kind] {
            result = AXUIElementPerformAction(node.element, key as CFString)
        } else { throw TaskIssue("Invalid action.") }
        nodes = []
        guard result == .success else { throw TaskIssue("Accessibility: \(result.rawValue)") }
    }
}

import AppKit
import UserNotifications

// Only opaque identifiers cross into Notification Center. A click navigates;
// it can never execute a tool, grant consent or submit a draft.
@MainActor
final class TaskNotices: NSObject, UNUserNotificationCenterDelegate {
    static let key = "richer.taskNotifications"
    enum Kind: String {
        case completion, approval
        var title: String {
            switch self {
            case .completion: String(localized: "Task completed")
            case .approval: String(localized: "Richer needs approval")
            }
        }
    }

    struct Ticket: Equatable {
        let chat: UUID
        let kind: Kind
        let event: UUID
        var identifier: String { "task.\(kind.rawValue).\(chat.uuidString).\(event.uuidString)" }
        init(_ chat: UUID, _ kind: Kind, _ event: UUID) {
            self.chat = chat
            self.kind = kind
            self.event = event
        }
        init?(_ identifier: String) {
            let parts = identifier.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count == 4, parts[0] == "task", let kind = Kind(rawValue:String(parts[1])),
                  let chat = UUID(uuidString:String(parts[2])), let event = UUID(uuidString:String(parts[3])) else { return nil }
            self.init(chat, kind, event)
        }
    }

    private weak var owner: Coordinator?
    private var active: [UUID:Ticket] = [:]
    private var center: UNUserNotificationCenter?
    init(owner: Coordinator) {
        self.owner = owner
        let defaults = owner.nativeDefaults
        let previous = ["richer.notifications.approval", "richer.notifications.completion"]
        if defaults.object(forKey: Self.key) == nil, previous.contains(where: defaults.bool(forKey:)) {
            defaults.set(true, forKey: Self.key)
        }
        for name in previous where defaults.object(forKey: name) != nil { defaults.removeObject(forKey: name) }
    }

    func connect() {
        guard center == nil, enabled else { return }
        center = UNUserNotificationCenter.current()
        center?.delegate = self
    }

    private var enabled: Bool {
        owner?.nativeDefaults.bool(forKey:Self.key) == true
    }

    func settingsChanged() {
        if enabled { connect() } else { stop() }
    }

    func clear(_ chat: UUID, kind: Kind? = nil) {
        guard let ticket = active[chat], kind == nil || ticket.kind == kind else { return }
        active[chat] = nil
        remove(ticket.identifier)
    }

    func stop() {
        center?.delegate = nil
        let ids = active.values.map(\.identifier)
        if !ids.isEmpty {
            center?.removePendingNotificationRequests(withIdentifiers:ids)
            center?.removeDeliveredNotifications(withIdentifiers:ids)
        }
        active.removeAll()
        self.center = nil
    }

    private func remove(_ identifier: String) {
        center?.removePendingNotificationRequests(withIdentifiers:[identifier])
        center?.removeDeliveredNotifications(withIdentifiers:[identifier])
    }

    func shouldPresent(_ ticket: Ticket) -> Bool {
        active[ticket.chat] == ticket && enabled && owner?.isViewing(ticket.chat) == false
    }

    @discardableResult
    func post(_ ticket: Ticket) -> Bool {
        guard enabled, owner?.isViewing(ticket.chat) == false,
              active[ticket.chat] != ticket else { return false }
        clear(ticket.chat)
        // Bound retained identifiers even if notifications are never clicked.
        if active.count >= 64, let old = active.values.first(where: { $0.kind == .completion }) {
            clear(old.chat)
        }
        active[ticket.chat] = ticket
        guard let center else { return true } // Headless coordinator.
        let content = UNMutableNotificationContent()
        content.title = ticket.kind.title
        content.body = String(localized:"Open the chat to review.")
        let request = UNNotificationRequest(identifier:ticket.identifier, content:content, trigger:nil)
        center.add(request) { [weak self] error in
            Task { @MainActor in
                guard let self else { return }
                if self.active[ticket.chat] != ticket { self.remove(ticket.identifier) }
                else if error != nil || !self.shouldPresent(ticket) { self.clear(ticket.chat) }
            }
        }
        return true
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
        willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        guard let ticket = Ticket(notification.request.identifier), await shouldPresent(ticket) else { return [] }
        return [.banner, .list]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              let ticket = Ticket(response.notification.request.identifier) else { return }
        await open(ticket)
    }

    private func open(_ ticket: Ticket) {
        if active[ticket.chat] == ticket { clear(ticket.chat) }
        owner?.returnToChat(ticket.chat)
        if ticket.kind == .approval, let vm = owner?.inputController.viewModel,
           vm.session.chat.id == ticket.chat, vm.session.grant?.id == ticket.event {
            vm.session.reviewRequest = ticket.event
        }
    }
}

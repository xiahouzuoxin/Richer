import Foundation

/// One queue per messaging account. Only unattended local requests need a timer.
@MainActor
final class ApprovalNotifications {
    enum Origin { case local, remoteOrScheduled }
    private var pending: [UUID:Task<Void,Never>] = [:]

    func notify(_ chat:UUID, origin:Origin, send:@escaping @MainActor () -> Void) {
        cancel(chat)
        guard origin == .local else { send(); return }
        pending[chat] = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(30)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            pending[chat] = nil
            send()
        }
    }

    func cancel(_ chat:UUID) {
        pending.removeValue(forKey:chat)?.cancel()
    }

    func stop() {
        for task in pending.values { task.cancel() }
        pending.removeAll()
    }
}

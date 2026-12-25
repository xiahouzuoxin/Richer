import Foundation
import Security

@MainActor
final class KeychainStore {
    static let shared = KeychainStore()
    private let service = "com.zuoxin.Richer.apiKeys"

    private init() {}

    // A session account must never fall through to Security, even on a cache miss.
    private var temporary: [String: String] = [:]

    nonisolated static func sessionAccount(_ id: String) -> String { "session." + id }

    private func isTemporary(_ account: String) -> Bool {
        account.hasPrefix("session.") || account.hasPrefix("chatgpt.session.")
    }

    func clearSession(_ id: String) {
        let account = Self.sessionAccount(id)
        temporary.removeValue(forKey: account)
        temporary.removeValue(forKey: "chatgpt." + account)
    }

    @discardableResult
    func save(_ value: String, account: String) -> Bool {
        if isTemporary(account) {
            temporary[account] = value
            return true
        }
        guard let data = value.data(using: .utf8) else { return false }
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        // Update atomically so a failed write cannot destroy a rotating OAuth token.
        var status = SecItemUpdate(baseQuery as CFDictionary,
            [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var addQuery = baseQuery
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(addQuery as CFDictionary, nil)
        }
        if status != errSecSuccess {
            NSLog("[Richer] Keychain save failed for account=\(account) status=\(status)")
        }
        return status == errSecSuccess
    }

    func read(account: String, allowPrompt: Bool = false) -> String? {
        if isTemporary(account) { return temporary[account] }
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecReturnData as String: true
        ]
        if !allowPrompt {
            query[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        }
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data, let str = String(data: data, encoding: .utf8) else {
            return nil
        }
        return str
    }
}

import Foundation
import Security

@main struct KeychainTests {
    @MainActor static func main() {
        let store = KeychainStore.shared
        let id = UUID().uuidString
        let session = KeychainStore.sessionAccount(id)
        func query(_ account: String) -> CFDictionary {
            [kSecClass as String: kSecClassGenericPassword,
             kSecAttrService as String: "com.zuoxin.Richer.apiKeys",
             kSecAttrAccount as String: account] as CFDictionary
        }
        // Use a unique test record. Never touch an existing user's credentials.
        precondition(SecItemCopyMatching(query(id), nil) == errSecItemNotFound)
        precondition(store.save("original", account: id))
        defer { SecItemDelete(query(id)) }
        precondition(store.read(account: id) == "original")
        precondition(store.read(account: session) == nil)
        precondition(store.save("temporary", account: session))
        precondition(store.save("test-token", account: "chatgpt." + session))
        precondition(store.read(account: session) == "temporary")
        precondition(store.read(account: "chatgpt." + session) == "test-token")
        precondition(SecItemCopyMatching(query(session), nil) == errSecItemNotFound)
        precondition(SecItemCopyMatching(query("chatgpt." + session), nil) == errSecItemNotFound)
        store.clearSession(id)
        precondition(store.read(account: session) == nil)
        precondition(store.read(account: "chatgpt." + session) == nil)
        precondition(store.read(account: id) == "original")
        print("Passed session isolation and Keychain preservation")
    }
}

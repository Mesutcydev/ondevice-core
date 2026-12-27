import Foundation
import Security

// MARK: - KeychainStore
// Minimal wrapper around the Security framework for API-key storage. Keys
// are stored with `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` so they
// never leave the device in backups and remain inaccessible while locked.
//
// Used ONLY by the Web Tool's API-key providers (Brave / Tavily / Exa) and
// the Local API bearer key. Never persists chat history, prompts, or user content.

public enum KeychainStore {

    /// Account name namespace — keep it scoped to the web-tool so other parts
    /// of the app can use their own keychain space if they want one.
    public static let service = "com.token.TokenAI.webtool"

    public static func set(_ value: String, account: String) {
        guard let data = value.data(using: .utf8) else { return }
        let q: [String: Any] = [
            kSecClass as String:       kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        // Try update first; fall back to add. Also tighten accessibility on update.
        let upd: [String: Any] = [
            kSecValueData as String:      data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let status = SecItemUpdate(q as CFDictionary, upd as CFDictionary)
        if status == errSecItemNotFound {
            var add = q
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            let addStatus = SecItemAdd(add as CFDictionary, nil)
            if addStatus != errSecSuccess {
                Diagnostics.shared.warning("Keychain add failed for service item (OSStatus \(addStatus))", category: "keychain")
            }
        } else if status != errSecSuccess {
            Diagnostics.shared.warning("Keychain update failed for service item (OSStatus \(status))", category: "keychain")
        }
    }

    public static func get(account: String) -> String? {
        let q: [String: Any] = [
            kSecClass as String:       kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String:  true,
            kSecMatchLimit as String:  kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = withUnsafeMutablePointer(to: &item) { ptr -> OSStatus in
            SecItemCopyMatching(q as CFDictionary, ptr)
        }
        guard status == errSecSuccess,
              let data = item as? Data,
              let str = String(data: data, encoding: .utf8) else { return nil }
        return str
    }

    public static func delete(account: String) {
        let q: [String: Any] = [
            kSecClass as String:       kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let status = SecItemDelete(q as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            Diagnostics.shared.warning("Keychain delete failed (OSStatus \(status))", category: "keychain")
        }
    }

    /// Removes every item stored under this Keychain service namespace.
    static func deleteAll() {
        let q: [String: Any] = [
            kSecClass as String:       kSecClassGenericPassword,
            kSecAttrService as String: service
        ]
        let status = SecItemDelete(q as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            Diagnostics.shared.warning("Keychain deleteAll failed (OSStatus \(status))", category: "keychain")
        }
    }

    public static func has(account: String) -> Bool {
        get(account: account) != nil
    }
}

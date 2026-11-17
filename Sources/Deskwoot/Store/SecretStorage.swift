import Foundation
import Security

/// Where the bearer lives. The Keychain in the app; a fake in tests. Called
/// only on the visitor store's queue.
protocol SecretStorage: AnyObject, Sendable {
    func read(account: String) -> String?
    func write(_ value: String, account: String)
    func delete(account: String)
    /// Like `read`, but tells "nothing stored" from "cannot be read now"
    /// (a locked device): a list that cannot be read is never overwritten.
    func readChecked(account: String) -> SecretRead
    /// Every account stored under the service (the widget tokens with
    /// stored data).
    func accounts() -> [String]
}

enum SecretRead: Equatable {
    case found(String)
    case missing
    case unreadable
}

extension SecretStorage {
    func readChecked(account: String) -> SecretRead {
        read(account: account).map(SecretRead.found) ?? .missing
    }

    func accounts() -> [String] { [] }
}

/// A Keychain generic password per account (the widget token), readable
/// after the first unlock and never migrated to another device: a restored
/// backup on a new phone starts as a new visitor. The Keychain is safe to
/// call from any thread.
final class KeychainSecretStorage: SecretStorage {
    private let service: String

    init(service: String = "com.deskwoot.sdk") {
        self.service = service
    }

    func read(account: String) -> String? {
        if case .found(let value) = readChecked(account: account) { return value }
        return nil
    }

    func readChecked(account: String) -> SecretRead {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return .missing }
        guard status == errSecSuccess, let data = item as? Data, let value = String(data: data, encoding: .utf8) else {
            Log.debug("keychain read failed: \(status)")
            return .unreadable
        }
        return .found(value)
    }

    func write(_ value: String, account: String) {
        let data = Data(value.utf8)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemUpdate(baseQuery(account: account) as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var add = baseQuery(account: account)
            add.merge(attributes) { _, new in new }
            let added = SecItemAdd(add as CFDictionary, nil)
            if added != errSecSuccess { Log.debug("keychain add failed: \(added)") }
        } else if status != errSecSuccess {
            Log.debug("keychain update failed: \(status)")
        }
    }

    func accounts() -> [String] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        #if os(macOS)
        query[kSecUseDataProtectionKeychain as String] = true
        #endif
        var items: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &items) == errSecSuccess, let list = items as? [[String: Any]] else { return [] }
        return list.compactMap { $0[kSecAttrAccount as String] as? String }
    }

    func delete(account: String) {
        let status = SecItemDelete(baseQuery(account: account) as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            Log.debug("keychain delete failed: \(status)")
        }
    }

    private func baseQuery(account: String) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        #if os(macOS)
        // The iOS style keychain on a Mac (tests and Mac Catalyst hosts).
        query[kSecUseDataProtectionKeychain as String] = true
        #endif
        return query
    }
}

// Where the support email and tickets are kept: one Keychain generic
// password (this Mac only, not synced to iCloud). If macOS refuses access or
// the data can't be read, the app starts empty.

import Foundation
import MonitorCore
import Security

enum SupportKeychain {
    private static var item: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.mecres.ResourceMonitor.support",
         kSecAttrAccount as String: "support"]
    }

    static func read() -> Data? {
        var q = item
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess else { return nil }
        return out as? Data
    }

    @discardableResult
    static func write(_ data: Data) -> Bool {
        let change: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(item as CFDictionary, change as CFDictionary)
        if status != errSecItemNotFound { return status == errSecSuccess }
        var add = item
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    static func delete() {
        SecItemDelete(item as CFDictionary)
    }
}

/// The store in memory, so the Keychain is read once per run.
@MainActor
enum SupportData {
    private static var cached: SupportStore?
    /// Called after every change, for the badge and an open ticket list.
    static var changed: (@MainActor () -> Void)?

    static func load() -> SupportStore {
        if let s = cached { return s }
        let s = SupportKeychain.read().map { SupportStore.fromJSON($0) } ?? SupportStore()
        cached = s
        return s
    }

    static func save(_ s: SupportStore) {
        cached = s
        SupportKeychain.write(Data(s.toJSON().utf8))
        changed?()
    }

    static func clear() {
        cached = SupportStore()
        SupportKeychain.delete()
        changed?()
    }
}

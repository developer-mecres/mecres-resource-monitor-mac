// Where the support email and tickets are kept: one Keychain generic
// password (this Mac only, not synced to iCloud). If macOS refuses access or
// the data can't be read, the app starts empty.
//
// macOS may ask the user first, so every call runs inside `Away`: waiting for
// that answer isn't a hang.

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
        let status = Away.during { SecItemCopyMatching(q as CFDictionary, &out) }
        guard status == errSecSuccess else {
            if status != errSecItemNotFound { Report.failed("The support tickets couldn't be read", code: Int(status)) }
            return nil
        }
        return out as? Data
    }

    @discardableResult
    static func write(_ data: Data) -> Bool {
        let change: [String: Any] = [kSecValueData as String: data]
        var status = Away.during { SecItemUpdate(item as CFDictionary, change as CFDictionary) }
        if status != errSecItemNotFound { return written(status) }
        var add = item
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        status = Away.during { SecItemAdd(add as CFDictionary, nil) }
        return written(status)
    }

    private static func written(_ status: OSStatus) -> Bool {
        if status != errSecSuccess { Report.failed("The support tickets couldn't be saved", code: Int(status)) }
        return status == errSecSuccess
    }

    static func delete() {
        _ = Away.during { SecItemDelete(item as CFDictionary) }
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

    /// Keeps the ticket the relay made for a request.
    static func add(_ c: SupportCreated, _ request: SupportRequest) {
        var s = load()
        s.email = request.email
        s.add(c, message: request.message)
        save(s)
    }

    static func clear() {
        Outbox.shared.clearSupport()
        cached = SupportStore()
        SupportKeychain.delete()
        changed?()
    }
}

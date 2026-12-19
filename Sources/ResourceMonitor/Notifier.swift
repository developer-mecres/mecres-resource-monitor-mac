// Alert notifications through the Notification Center. Clicking one opens
// Activity on that alert. Focus modes are respected by macOS itself.

import Foundation
import UserNotifications

@MainActor
final class Notifier: NSObject {
    private var center: UNUserNotificationCenter?
    private let onClick: @MainActor (UInt64?) -> Void
    private(set) var allowed = false
    private var asked = false

    /// True once macOS has answered and the user said no (or turned it off).
    var isOffInSystemSettings: Bool { center != nil && asked && !allowed }

    init(onClick: @escaping @MainActor (UInt64?) -> Void) {
        self.onClick = onClick
        super.init()
        // The notification center needs a real app bundle; `swift run`
        // without one would crash, so notifications are simply off then.
        guard Bundle.main.bundleIdentifier != nil, Bundle.main.bundleURL.pathExtension == "app" else { return }
        let c = UNUserNotificationCenter.current()
        center = c
        c.delegate = self
        c.requestAuthorization(options: [.alert, .sound]) { ok, _ in
            Task { @MainActor [weak self] in
                self?.allowed = ok
                self?.asked = true
            }
        }
    }

    func refreshPermission() {
        center?.getNotificationSettings { s in
            let ok = s.authorizationStatus == .authorized || s.authorizationStatus == .provisional
            Task { @MainActor [weak self] in
                self?.allowed = ok
                self?.asked = true
            }
        }
    }

    func post(title: String, body: String, entryID: UInt64?) {
        guard let center else { return }
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        if let id = entryID { c.userInfo = ["entry": NSNumber(value: id)] }
        let req = UNNotificationRequest(identifier: "entry-\(entryID ?? 0)-\(UUID().uuidString)", content: c, trigger: nil)
        center.add(req)
    }

    fileprivate func clicked(_ id: UInt64?) { onClick(id) }
}

extension Notifier: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let id = (response.notification.request.content.userInfo["entry"] as? NSNumber)?.uint64Value
        completionHandler()
        Task { @MainActor in self.clicked(id) }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }
}

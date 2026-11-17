import Foundation
import UserNotifications

/// A Deskwoot notification the system still shows in Notification Center.
struct DeliveredPush: Sendable, Equatable {
    let id: String
    let push: PushPayload
}

/// The app's delivered notifications, as far as Deskwoot touches them: the
/// system's notification center in an app, a fake in tests.
protocol NotificationShade: Sendable {
    /// The delivered notifications that carry a Deskwoot payload.
    func deliveredPushes(_ completion: @escaping @Sendable ([DeliveredPush]) -> Void)
    func remove(ids: [String])
}

struct SystemNotificationShade: NotificationShade {
    func deliveredPushes(_ completion: @escaping @Sendable ([DeliveredPush]) -> Void) {
        UNUserNotificationCenter.current().getDeliveredNotifications { notifications in
            completion(notifications.compactMap { notification in
                PushPayload(userInfo: notification.request.content.userInfo).map { DeliveredPush(id: notification.request.identifier, push: $0) }
            })
        }
    }

    func remove(ids: [String]) {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids)
    }
}

/// Delivered notifications follow the visitor and the reading: at
/// every end of a visitor every delivered Deskwoot notification of the
/// widget token goes, and a conversation's go while it is on screen. The
/// app's own notifications are never touched.
@MainActor
enum DeliveredNotifications {
    /// Nil outside an app bundle (a test runner without a host app has no
    /// notification center).
    static var shade: NotificationShade? = Bundle.main.bundleURL.pathExtension == "app" ? SystemNotificationShade() : nil

    /// Removes the delivered notifications of `widgetToken`, or only those
    /// of `conversationId`.
    static func remove(widgetToken: String, conversationId: String? = nil) {
        guard let shade else { return }
        shade.deliveredPushes { pushes in
            let ids = pushes
                .filter { $0.push.widgetToken == widgetToken && (conversationId == nil || $0.push.conversationId == conversationId) }
                .map(\.id)
            if !ids.isEmpty { shade.remove(ids: ids) }
        }
    }
}

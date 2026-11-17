import Deskwoot
import UserNotifications

/// The app's notification service extension: it may change a push before it
/// shows. No `setup` runs in an extension; `isDeskwootNotification` tells
/// Deskwoot's replies from the app's own pushes by their payload, from the
/// extension's own thread.
final class NotificationService: UNNotificationServiceExtension {
    override func didReceive(_ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        guard Deskwoot.isDeskwootNotification(request.content.userInfo),
              let content = request.content.mutableCopy() as? UNMutableNotificationContent
        else {
            // The app's own push: shown as it came.
            contentHandler(request.content)
            return
        }
        // A Deskwoot reply: an app could add an image or change the sound
        // here. It shows as it came.
        contentHandler(content)
    }
}

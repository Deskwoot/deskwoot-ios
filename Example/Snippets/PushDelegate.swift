// The README's push snippets, compiled by check-snippets.sh in the Swift 5
// and the Swift 6 language mode against the built package.
import Deskwoot
import SwiftUI
import UIKit
import UserNotifications

final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        Deskwoot.setup(widgetToken: "YOUR_WIDGET_TOKEN")
        UNUserNotificationCenter.current().delegate = self
        application.registerForRemoteNotifications()
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Deskwoot.setPushToken(deviceToken)
    }
}

extension AppDelegate: UNUserNotificationCenterDelegate {
    // In front: no banner while the visitor reads that conversation, else a banner with sound.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        MainActor.assumeIsolated {
            if let options = Deskwoot.presentationOptions(for: notification) {
                completionHandler(options)
                return
            }
            completionHandler([.banner, .list, .sound]) // your own notifications
        }
    }

    // A tap: Deskwoot's opens the messenger on that conversation.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        MainActor.assumeIsolated {
            if !Deskwoot.handleNotificationResponse(response) {
                // your own notification
            }
            completionHandler()
        }
    }
}

struct YourApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate // the AppDelegate above

    var body: some Scene {
        WindowGroup { Text("Your app") }
    }
}

/// A notification service extension's check: callable from any thread,
/// without setup.
func isDeskwootsInAnExtension(_ request: UNNotificationRequest) -> Bool {
    Deskwoot.isDeskwootNotification(request.content.userInfo)
}

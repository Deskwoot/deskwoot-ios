@_spi(Internal) import Deskwoot
import UIKit
import UserNotifications

/// The example's widget token and server. Without any setting it talks to
/// deskwoot.com (the SDK's own default) with `YOUR_WIDGET_TOKEN`, which the
/// server refuses: put in the widget token of your own Live Chat inbox (in
/// Deskwoot under Settings, Inboxes, your inbox, "Chat in your iOS and
/// Android app"), here or at launch with `-DWToken <token>`.
/// `-DWServer <url>` chooses another server, for example a Deskwoot server
/// on your own computer (`-DWServer http://localhost:3000`); plain HTTP goes
/// only to localhost and private addresses. Both are kept for the next
/// launches, also one a notification starts.
enum ExampleSettings {
    static let widgetToken = "YOUR_WIDGET_TOKEN"

    /// The token passed at launch, else the one passed at an earlier
    /// launch, else the one above.
    static var token: String {
        let defaults = UserDefaults.standard
        let passed = defaults.string(forKey: "DWToken")?.trimmingCharacters(in: .whitespaces) ?? ""
        if !passed.isEmpty {
            defaults.set(passed, forKey: "DWSavedToken")
            return passed
        }
        return defaults.string(forKey: "DWSavedToken") ?? widgetToken
    }

    /// The server passed at launch, else the one passed at an earlier
    /// launch; nil: the SDK's own default.
    static var server: URL? {
        let defaults = UserDefaults.standard
        let passed = defaults.string(forKey: "DWServer")?.trimmingCharacters(in: .whitespaces) ?? ""
        if !passed.isEmpty {
            guard let url = allowed(passed) else {
                print("[Example] -DWServer \(passed) ignored: https, or plain http to localhost or a private address only")
                return nil
            }
            defaults.set(url.absoluteString, forKey: "DWSavedServer")
            return url
        }
        return defaults.string(forKey: "DWSavedServer").flatMap(allowed)
    }

    /// Any https server; plain http only to localhost and private addresses
    /// (the App Transport Security exception in Info.plist covers only those).
    static func allowed(_ value: String) -> URL? {
        guard let url = URL(string: value), let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased() else { return nil }
        if scheme == "https" { return url }
        guard scheme == "http" else { return nil }
        let isPrivate = host == "localhost" || host.hasPrefix("127.") || host.hasPrefix("10.") || host.hasPrefix("192.168.")
        return isPrivate ? url : nil
    }
}

@main
final class AppDelegate: UIResponder, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        Deskwoot.logLevel = .debug
        // Another server only when one was asked for: else deskwoot.com.
        if let server = ExampleSettings.server { Deskwoot.baseURL = server }
        let defaults = UserDefaults.standard
        // Launch arguments for screenshots and Maestro, e.g. `-DWLanguage de -DWTheme dark`.
        if let language = defaults.string(forKey: "DWLanguage"), !language.isEmpty { Deskwoot.language = language }
        switch defaults.string(forKey: "DWTheme") {
        case "light": Deskwoot.theme = .light
        case "dark": Deskwoot.theme = .dark
        case "inbox": Deskwoot.theme = .inbox
        default: Deskwoot.theme = .system
        }
        Deskwoot.setup(widgetToken: ExampleSettings.token)
        // Like a real app: the signed in user is named on every start
        // (`-DWUser <id>` signs one in for this and the next launches).
        if let user = defaults.string(forKey: "DWUser"), !user.isEmpty {
            LocalIdentity.signIn(user)
        } else if let user = LocalIdentity.signedIn {
            Deskwoot.identify(LocalIdentity.user(user))
        }
        // `-DWLateUser <id> -DWIdentifyAfter <seconds>`: a user signs in
        // while the chat already runs (the step before the chat goes away).
        if let late = defaults.string(forKey: "DWLateUser"), !late.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + max(1, defaults.double(forKey: "DWIdentifyAfter"))) {
                LocalIdentity.signIn(late)
            }
        }
        if defaults.bool(forKey: "DWLauncher") { Deskwoot.setLauncherVisible(true) }
        if defaults.double(forKey: "DWLauncherPadding") > 0 { Deskwoot.setLauncherBottomPadding(defaults.double(forKey: "DWLauncherPadding")) }

        // Push: the app registers with Apple and passes the token on; the
        // SDK never asks for the permission (the app does, when it wants to).
        UNUserNotificationCenter.current().delegate = self
        application.registerForRemoteNotifications()
        // For runs without Apple (a bundle id without push, no APNs key in
        // the inbox): `-DWPushToken <hex>` hands a made up token over, enough
        // to check the registration against a server; Apple never delivers
        // to it.
        if let hex = defaults.string(forKey: "DWPushToken"), hex.count % 2 == 0 {
            var bytes: [UInt8] = []
            var index = hex.startIndex
            while index < hex.endIndex {
                let next = hex.index(index, offsetBy: 2)
                if let byte = UInt8(hex[index..<next], radix: 16) { bytes.append(byte) }
                index = next
            }
            Deskwoot.setPushToken(Data(bytes))
        }
        if defaults.bool(forKey: "DWPush") {
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
        }
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        // A made up token passed at launch stays: that run is one without Apple.
        if UserDefaults.standard.string(forKey: "DWPushToken") != nil { return }
        Deskwoot.setPushToken(deviceToken)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        print("[Example] no push token: \(error.localizedDescription)")
    }

    /// A notification while the app is in front: Deskwoot's own say how
    /// (no banner while that conversation is on screen); the app's own as it
    /// likes. The system calls this on the main thread; written this way it
    /// compiles in the Swift 5 and the Swift 6 language mode.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        MainActor.assumeIsolated {
            if let options = Deskwoot.presentationOptions(for: notification) {
                completionHandler(options)
                return
            }
            completionHandler([.banner, .list, .sound])
        }
    }

    /// A tap on a notification: Deskwoot opens its conversation.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        MainActor.assumeIsolated {
            if !Deskwoot.handleNotificationResponse(response) {
                // The app's own notification.
            }
            completionHandler()
        }
    }

    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        UISceneConfiguration(name: "Default", sessionRole: connectingSceneSession.role)
    }
}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        let demo = DemoViewController(style: .insetGrouped)
        window.rootViewController = DemoNavigationController(rootViewController: demo)
        window.makeKeyAndVisible()
        self.window = window
        // `-DWOpen start|conversation|new|help` opens the messenger at launch.
        if let entry = UserDefaults.standard.string(forKey: "DWOpen") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { demo.open(entry) }
        }
    }
}

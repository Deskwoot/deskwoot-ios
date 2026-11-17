import Deskwoot
import UIKit

// SizeProbe/Base plus the SDK, set up and shown: the difference of the two
// builds is what the SDK adds to an app.
final class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        window = UIWindow(frame: UIScreen.main.bounds)
        window?.rootViewController = UIViewController()
        window?.makeKeyAndVisible()
        Deskwoot.setup(widgetToken: "size-probe")
        Deskwoot.setLauncherVisible(true)
        if CommandLine.arguments.contains("-open") { Deskwoot.present() }
        return true
    }
}

UIApplicationMain(CommandLine.argc, CommandLine.unsafeArgv, nil, NSStringFromClass(AppDelegate.self))

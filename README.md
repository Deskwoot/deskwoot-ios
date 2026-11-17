# Deskwoot for iOS

Deskwoot's chat for iOS apps: a native messenger (UIKit, no web view for the chat) that talks to your Deskwoot inbox. Your users write to your team and to your AI agent from inside your app, read help center articles, get a card in your app when a reply arrives while the messenger is closed, and a push notification when the app is closed.

![The messenger on iPhone: the Plain start page and a conversation about order 1042 in light, the Welcome start page, a fresh Direct chat, and the same conversation in dark](docs/messenger.webp)

The messenger looks like your website's Deskwoot chat: the inbox's look (Plain, Welcome or Direct), the same colors, texts and rules, in your app's light or dark appearance.

## Requirements

- iOS 15 or later (iPhone and iPad).
- Xcode 15 or later (Swift 5.9). The package builds in Swift 5 mode.
- No other dependencies: only Apple's frameworks (Foundation, UIKit, WebKit for a help article's body, SafariServices, PhotosUI, QuickLook, UserNotifications, CryptoKit, ImageIO, Security).
- A Deskwoot inbox of the type "Live Chat" and its widget token (in Deskwoot under Settings, Inboxes, your inbox, "Chat in your iOS and Android app").

## Install

In Xcode: File, Add Package Dependencies, enter `https://github.com/Deskwoot/deskwoot-ios`, add the `Deskwoot` library to your app target.

Or in `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/Deskwoot/deskwoot-ios", from: "1.0.0"),
],
targets: [
    .target(name: "YourApp", dependencies: [.product(name: "Deskwoot", package: "deskwoot-ios")]),
]
```

The package is shipped as source, so it builds with your Xcode.

## Setup in 3 steps

1. Set it up once, for example in `application(_:didFinishLaunchingWithOptions:)`. It costs next to nothing at launch: every disk and network step runs in the background.

   ```swift
   import Deskwoot

   Deskwoot.setup(widgetToken: "YOUR_WIDGET_TOKEN")
   ```

2. When a user is signed in to your app, tell Deskwoot who it is, at every start of the app as soon as it knows its user, as a website passes the user on every page load, and call `logout()` at a start where your app finds its user's session gone (optional, see "Identify your users"):

   ```swift
   Deskwoot.identify(DeskwootUser(identifier: user.id, identifierHash: hashFromYourServer, email: user.email, name: user.name))
   ```

3. Open the messenger, for example from a "Help" button:

   ```swift
   Deskwoot.present()
   ```

Visitors who are not identified chat anonymously; their conversation stays on the device.

If you let visitors send photos taken with the camera, add `NSCameraUsageDescription` to your app's `Info.plist`. Without it the attachment menu offers only the photo library and files (neither needs a permission). A picture a visitor sends goes upright and without its location: one with location data or over 2560 px is sent as a JPEG without metadata, any other as it is.

An inbox in cookieless mode keeps nothing of the visitor on the device: no visitor, no cached conversation, no pictures; a file opened in Quick Look is a temporary copy, deleted when its screen closes and at the next start.

## Every public call

All calls belong on the main thread. A call from another thread is logged and runs on the main thread a moment later. `isDeskwootNotification`, `unreadCount` and `logLevel` work from any thread.

```swift
// Start the chat for your inbox. Again with the same token does nothing.
Deskwoot.setup(widgetToken: "YOUR_WIDGET_TOKEN")

// Who the visitor is (a user of your app, signed by your server).
Deskwoot.identify(DeskwootUser(identifier: "user_4711", identifierHash: hash))

// The user signed out of your app: the next chat starts as a new, anonymous visitor.
// It wipes the visitor of every widget token this app has used, also before setup.
Deskwoot.logout()

// The start page.
Deskwoot.present()

// The visitor's newest running conversation, or a new one.
Deskwoot.presentConversation()

// A new conversation with this text in the composer, ready to edit and send. Nothing is sent for the visitor.
Deskwoot.presentNewConversation(text: "I have a question about order 1042")

// The help center (the start page when the inbox has none).
Deskwoot.presentHelpCenter()

// Each present call also takes the screen to show it on.
Deskwoot.present(from: someViewController)

// Close the messenger if it is shown.
Deskwoot.dismiss()

// Replies the visitor has not seen yet, across their conversations.
let count = Deskwoot.unreadCount
NotificationCenter.default.addObserver(forName: Deskwoot.unreadCountDidChange, object: nil, queue: .main) { note in
    let count = note.userInfo?["count"] as? Int ?? 0
    // Update your badge.
}

// The chat's language in place of the one your app runs in (nil). The inbox's fixed language always wins.
Deskwoot.language = "de"

// Light or dark: .system (follows the screen the chat opens over), .light, .dark, or .inbox (the inbox's own setting).
Deskwoot.theme = .system

// The card at the bottom of your app when a reply arrives while the messenger is closed (on by default).
Deskwoot.inAppNotificationsEnabled = false

// The round chat button with the unread badge over your app's content (hidden by default).
Deskwoot.setLauncherVisible(true)

// Lift the launcher, for example above your tab bar (points over its place, 0 by default).
// It steps aside by itself while your app presents a sheet or an alert.
Deskwoot.setLauncherBottomPadding(56)

// Push notifications: see "Push notifications" below.
Deskwoot.setPushToken(deviceToken)
Deskwoot.isDeskwootNotification(userInfo)      // also in a notification service extension
Deskwoot.presentationOptions(for: notification)
Deskwoot.handleNotificationResponse(response)

// What the SDK prints in the Xcode console, prefixed [Deskwoot]: .none (default), .errors, .debug.
Deskwoot.logLevel = .errors

// The SDK's version.
print(Deskwoot.sdkVersion)
```

The package builds for app extensions. There, only `isDeskwootNotification` is of use; `setup` and the calls that show something (`present...`, `setLauncherVisible`, `setLauncherBottomPadding`, `inAppNotificationsEnabled`, `presentationOptions`, `handleNotificationResponse`) are not available in app extensions.

## Identify your users

When your app knows who the user is, identify them so their conversations follow them to every device and your team sees who they are. Deskwoot only trusts a user whose identifier your server signed:

- `identifier`: your user's id.
- `identifierHash`: the HMAC SHA-256 of `identifier` with your inbox's identity secret, as lower case hex.

Compute the hash on your server, never in the app (the secret must not ship in an app). How to compute it, with examples for several languages: https://deskwoot.com/docs/widget#identity

Call `identify` at every start of your app as soon as it knows its user, also when a notification started the app. Until you call `identify` or `logout()`, a user stored on the device stays dormant: untouched, while the chat runs as a new anonymous visitor (a tap on a notification for that user waits up to 10 s for your `identify`). The same user again is ready at once; another user replaces the previous one, whose data is deleted before your next call runs (a `presentNewConversation(text:)` right after `identify` keeps its text for the new user). Call `logout()` when the user signs out, also at a start where your app finds the user's session gone, and only for such a reason: it also deletes the chat of a visitor who never signed in. Before `setup` it wipes at once, for every widget token your app has used.

## Push notifications

Replies reach a visitor whose app is closed as push notifications. Deskwoot never talks to Apple and never asks for the notification permission: your app registers with Apple, asks for the permission when it wants to, and wires the 3 places below itself (no swizzling). In Deskwoot, store your APNs auth key under Settings, Inboxes, your inbox, "Chat in your iOS and Android app".

1. Add the Push Notifications capability to your app target.
2. Hand the device token over on every start (Deskwoot keeps it in memory only):

   ```swift
   // UIKit: your UIApplicationDelegate
   func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
       Deskwoot.setup(widgetToken: "YOUR_WIDGET_TOKEN")
       UNUserNotificationCenter.current().delegate = self
       application.registerForRemoteNotifications()
       return true
   }

   func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
       Deskwoot.setPushToken(deviceToken)
   }
   ```

   If your app later calls `unregisterForRemoteNotifications()`, pass `Deskwoot.setPushToken(Data())`: this phone then no longer gets the visitor's replies.

3. Let Deskwoot answer for its own notifications in your `UNUserNotificationCenterDelegate`, and handle the others as before. The system calls these methods on the main thread; written this way they compile in the Swift 5 and the Swift 6 language mode:

   ```swift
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
   ```

   A SwiftUI app does the same through an app delegate:

   ```swift
   @main
   struct YourApp: App {
       @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate // the AppDelegate above

       var body: some Scene {
           WindowGroup { ContentView() }
       }
   }
   ```

`Deskwoot.isDeskwootNotification(userInfo)` tells Deskwoot's notifications from yours anywhere else, from any thread: your analytics, or a notification service extension. In your app, a notification for another Deskwoot inbox than the one given to `setup` is not Deskwoot's. In an extension no `setup` runs: a notification is Deskwoot's when its payload carries the `deskwoot` object with a `conversationId` and a `widgetToken` (compare that `widgetToken` with yours if your app has more than one inbox). Ask for the permission whenever it suits your app, for example after the first message:

```swift
UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
```

The phone is registered for the visitor once the token and the visitor are known, and again after a sign in or a switch of user. When the device forgets a visitor (`logout()`, another user, a refused identity, an inbox that switched to cookieless mode) and a registration was sent for them, it is removed: the SDK keeps a pending removal in the Keychain until Deskwoot confirmed it, at most 30 days, so it also goes out when the token arrives later, when the device was offline, or at the next start. An app that never hands over a token keeps nothing of a visitor who logged out. Development builds and every build in a simulator register for Apple's sandbox, App Store and TestFlight builds for production.

Every Deskwoot push names the visitor it is for (`deskwoot.visitor`, a key derived from the visitor's credential, never the credential). A push for a visitor this device forgot (a logout while offline, before the token arrived) shows nothing while your app is in front, and a tap on it opens the start page, never their conversation; what iOS shows by itself while your app is closed cannot be stopped. At every end of a visitor the SDK removes this inbox's delivered notifications from Notification Center (a logout also those of your app's other Deskwoot inboxes whose stored visitor it ends), and a conversation read on screen takes its own with it; your app's notifications are never touched.

A tap on a notification (the default action; dismissing it or a custom action opens nothing) opens the messenger on that conversation as soon as the visitor is loaded: the messenger shows its loading state until your app's `identify` of this start was answered and the visitor's conversations arrived. A tap for the user stored on the device waits up to 10 s for your `identify`; after that the messenger shows what it showed before the tap (its start page when the tap opened it), and when `identify` names another user, its start page. A push for a visitor this device forgot (an earlier user's, a visitor of a cookieless inbox whose app was closed) opens the start page. Call `identify` (or `logout`) on every start, also when a notification started the app.

## Looks

The messenger takes the look your inbox has in Deskwoot (Settings, Inboxes, your inbox, Widget): Plain (a start page with tabs), Welcome (a colored band with cards and a tab bar at the bottom) or Direct (the chat opens at once; the conversations, the help and its articles lie as sheets over it). The inbox's settings name them `klartext`, `empfang` and `direkt` (`widgetDesign`); so do the accessibility identifiers below. A change of the look or the language reaches the app when the inbox's settings load: at start, at every `present...`, at every return of the app to the foreground, on a notification while the app is in front, and on a change of `Deskwoot.language`. An open messenger is then built anew in the new look on the screens the visitor is on (the same conversation and draft, the same list, help or article).

## Theme and language

- Colors come from your inbox's brand color, computed the same way as on your website, in a light and a dark variant. By default the messenger follows the appearance of the screen it opens over, so the chat matches your app. `Deskwoot.theme = .inbox` uses the inbox's own setting instead.
- Text uses the system font and follows Dynamic Type up to the largest accessibility sizes.
- Icons next to text grow with it.
- The inbox's fixed language always wins. Without one the messenger follows your app: the language your app runs in (the best of the phone's languages that your app ships, `Bundle.main.preferredLocalizations`). `Deskwoot.language` replaces only that app language, for the life of the process, never the inbox's fixed one. A language the messenger does not have falls back to English. Deskwoot's Android SDK follows Android's meaning of an app's language instead (the phone's language, or the app's own when the user set one): each SDK follows its platform. Languages: English, German (with the inbox's form of address, du or Sie), Spanish, French, Brazilian Portuguese, Arabic (right to left), Hindi, Italian, Japanese and Simplified Chinese (the visitor languages of your website's chat). Every text and every VoiceOver label is in that language.

## Accessibility identifiers for UI tests

Every screen and control has a stable `accessibilityIdentifier`:

| Where | Identifiers |
|---|---|
| Everywhere | `deskwoot.messenger`, `deskwoot.close`, `deskwoot.back`, `deskwoot.header.title`, `deskwoot.poweredBy` |
| Direct | `deskwoot.direkt.help`, `deskwoot.direkt.conversations`, `deskwoot.direkt.greeting`, `deskwoot.direkt.openConversation`, `deskwoot.direkt.tray`, `deskwoot.sheet`, `deskwoot.sheet.close` |
| Loading failed | `deskwoot.retry` |
| Start page | `deskwoot.start`, `deskwoot.tabBar`, `deskwoot.tab.conversation`, `deskwoot.tab.help`, `deskwoot.start.writeToUs`, `deskwoot.start.seeAll`, `deskwoot.conversationRow` |
| Your conversations | `deskwoot.conversations`, `deskwoot.conversationRow`, `deskwoot.list.newConversation` |
| Before the chat | `deskwoot.gate`, `deskwoot.gate.email`, `deskwoot.gate.field.<name>`, `deskwoot.gate.input.<name>`, `deskwoot.gate.submit`, `deskwoot.gate.cancel` |
| Thread | `deskwoot.thread`, `deskwoot.thread.list`, `deskwoot.message.visitor`, `deskwoot.message.incoming`, `deskwoot.message.retry`, `deskwoot.message.discard`, `deskwoot.dayLine`, `deskwoot.activity`, `deskwoot.divider`, `deskwoot.typing`, `deskwoot.buttons`, `deskwoot.choice`, `deskwoot.startButton`, `deskwoot.fynn.resolved`, `deskwoot.fynn.team`, `deskwoot.linkCard`, `deskwoot.trackingCard`, `deskwoot.helpArticleCard`, `deskwoot.attachment.image`, `deskwoot.attachment.file`, `deskwoot.newMessages`, `deskwoot.offline`, `deskwoot.queue`, `deskwoot.closed` |
| Composer | `deskwoot.composer.field`, `deskwoot.composer.send`, `deskwoot.composer.attach`, `deskwoot.composer.emoji`, `deskwoot.composer.cancelReply`, `deskwoot.composer.article`, `deskwoot.composer.removeArticle`, `deskwoot.composer.status`, `deskwoot.composer.error`, `deskwoot.emojiPicker`, `deskwoot.attach.photos`, `deskwoot.attach.camera`, `deskwoot.attach.files` |
| After the chat | `deskwoot.endConversation`, `deskwoot.startNewConversation`, `deskwoot.csat`, `deskwoot.csat.rating.1` to `deskwoot.csat.rating.5`, `deskwoot.csat.feedback`, `deskwoot.csat.submit`, `deskwoot.transcript`, `deskwoot.transcript.send`, `deskwoot.transcript.email`, `deskwoot.transcript.emailSend` |
| Image viewer | `deskwoot.imageViewer`, `deskwoot.imageViewer.close`, `deskwoot.imageViewer.share` |
| Help center | `deskwoot.help`, `deskwoot.help.search`, `deskwoot.help.clearSearch`, `deskwoot.help.collection`, `deskwoot.help.article`, `deskwoot.ask`, `deskwoot.collection`, `deskwoot.article`, `deskwoot.article.body`, `deskwoot.article.external`, `deskwoot.article.voteYes`, `deskwoot.article.voteNo`, `deskwoot.article.openInHelpCenter` |
| Over your app | `deskwoot.launcher`, `deskwoot.inAppCard`, `deskwoot.inAppCard.open`, `deskwoot.inAppCard.hide` |

## Size

Measured with two otherwise empty apps that differ only by the SDK (`Example/SizeProbe`), Release build for iPhone (arm64) with Xcode 27.2, version 1.0.0:

- Code: 2.67 MB (stripped binary of 2,744,720 bytes against 73,248 bytes without the SDK), with the 3 looks and push.
- Texts in 10 languages: 0.17 MB (174,582 bytes), plus the privacy manifest.
- Compressed (the app zipped at level 9, as an approximation of the App Store's download): about 1.24 MB (1,250,990 against 11,334 bytes).

## Not in this version

- No sounds inside the app (a push notification plays the system sound).

## Example app

`Example/` is a small app that calls every public method behind a button, with a notification service extension that uses `isDeskwootNotification`. It is not part of the package. Generate its project with [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`cd Example && xcodegen`), then run the `DeskwootExample` scheme.

Without any setting the app talks to `https://deskwoot.com` with `YOUR_WIDGET_TOKEN`, which the server refuses. Put in the widget token of your own Live Chat inbox (Settings, Inboxes, your inbox, "Chat in your iOS and Android app"): in `ExampleSettings.widgetToken` (`Example/DeskwootExample/App.swift`), or as a launch argument in the scheme (Run, Arguments) or on the command line:

```sh
xcrun simctl launch booted com.deskwoot.example -DWToken YOUR_WIDGET_TOKEN
# Only for a Deskwoot server on your own computer:
xcrun simctl launch booted com.deskwoot.example -DWToken YOUR_WIDGET_TOKEN -DWServer http://localhost:3000
```

The app keeps the token and the server of a launch for the next launches, also one a notification starts; `-DWServer https://deskwoot.com` goes back. It allows plain HTTP only to localhost and private addresses. Its `identify` buttons sign test users with an identity secret that belongs to a local test inbox only; a real app never holds an identity secret, its backend computes the hash. Against your inbox on deskwoot.com these users are refused, which is correct: the chat goes on as an anonymous visitor.

To try push with the example, set its bundle id (`PRODUCT_BUNDLE_IDENTIFIER` of the app and of its `NotificationService` extension in `Example/project.yml`) to an App ID of your own Apple team with Push Notifications switched on, and save that team's APNs key in your inbox with that bundle id (Settings, Inboxes, your inbox, "Chat in your iOS and Android app"). The example carries the push entitlement, so Apple hands it a device token; a simulator on an Apple silicon Mac gets one of Apple's sandbox. Without Apple, `-DWPushToken <hex>` hands over a made up token in place of Apple's, enough to see the registration reach the server.

`Example/maestro/` has Maestro flows for the main paths, the 3 looks, push, Arabic and landscape. Each flow takes the widget token as `DW_TOKEN`, the server as `DW_SERVER` (`http://localhost:3077` when not given, a test server on your own computer) and a test address as `DW_EMAIL` where the server checks one; its first lines say what the inbox needs before the run.

```sh
maestro test -e DW_TOKEN=YOUR_WIDGET_TOKEN -e DW_SERVER=http://localhost:3077 -e DW_EMAIL=YOUR_TEST_ADDRESS Example/maestro/01_first_message.yaml
```

## Development

```sh
swift test                                   # the core and the messenger's logic on the Mac
xcodebuild test -scheme Deskwoot -destination 'platform=iOS Simulator,name=<a simulator>'   # also the screens
Example/check-snippets.sh                    # the README's push code in Swift 5 and 6, and the build for app extensions
```

See `ARCHITECTURE.md` for how the SDK is built.

## License

See `LICENSE`.

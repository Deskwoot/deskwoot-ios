import Foundation
import UserNotifications
#if canImport(UIKit)
import UIKit
#endif

/// Deskwoot's native chat for your app's visitors.
///
/// ```swift
/// Deskwoot.setup(widgetToken: "your-widget-token")
/// Deskwoot.identify(DeskwootUser(identifier: user.id, identifierHash: hashFromYourServer))
/// Deskwoot.present()
/// ```
///
/// Nothing runs until `setup` is called. All calls belong on the main thread.
/// The messenger is for apps; the calls that show it are not available in
/// app extensions.
@MainActor
public enum Deskwoot {
    /// The SDK's version.
    public nonisolated static let sdkVersion: String = DeskwootVersion.current

    /// Posted on the main thread when `unreadCount` changes; `userInfo["count"]`
    /// holds the new count as an `Int`.
    public nonisolated static let unreadCountDidChange = Notification.Name("DeskwootUnreadCountDidChange")

    /// The server the SDK talks to. For tests and Deskwoot's own example
    /// apps; takes effect with the next `setup`.
    @_spi(Internal) public static var baseURL: URL = URL(string: "https://deskwoot.com")!

    /// How much the SDK tells you in the Xcode console, prefixed
    /// `[Deskwoot]`. Off by default. Secrets (the visitor's bearer,
    /// signatures, tokens) are never printed.
    public enum LogLevel: Sendable {
        /// Nothing.
        case none
        /// One clear line for each thing you must fix: an unknown widget
        /// token, a refused identity verification and why.
        case errors
        /// Everything that helps when something does not work.
        case debug
    }

    /// The developer log switch; usable from any thread.
    public nonisolated static var logLevel: LogLevel {
        get {
            switch Log.level {
            case .none: return .none
            case .errors: return .errors
            case .debug: return .debug
            }
        }
        set {
            switch newValue {
            case .none: Log.level = .none
            case .errors: Log.level = .errors
            case .debug: Log.level = .debug
            }
        }
    }

    /// Builds the session for a widget token (tests replace it).
    static var makeSession: @MainActor (_ widgetToken: String, _ baseURL: URL) -> ChatSession = { token, base in
        ChatSession.live(widgetToken: token, baseURL: base)
    }

    /// Whether the app is in front right now: the first value of the
    /// session's foreground state, so a `setup` during a background launch
    /// (a push, a background fetch) neither polls nor opens the stream.
    /// Lifecycle notifications take over from there. Nil: the app's real
    /// state (tests set their own).
    static var appIsInFront: (@MainActor () -> Bool)?

    #if canImport(UIKit)
    @available(iOSApplicationExtension, unavailable)
    #endif
    static func appStateIsInFront() -> Bool {
        #if canImport(UIKit)
        return UIApplication.shared.applicationState != .background
        #else
        return true
        #endif
    }

    static private(set) var session: ChatSession?
    private static var observation: SessionObservation?
    /// Moves on with every logout: a notification tap still waiting for a
    /// screen to open on is dropped.
    private static var tapGeneration = 0
    #if canImport(UIKit)
    /// The messenger on screen, if any.
    private static weak var messenger: MessengerViewController?
    #endif
    private static var pendingUser: DeskwootUser?
    /// `logout()`: the stored visitor of every widget token this app has
    /// used goes at once, except `except` (the running session wipes its
    /// own), also in a process that never calls `setup`. Without a session
    /// the drafts, pictures and file copies go too. `wiped` hears on the
    /// main thread which widget tokens had a visitor stored.
    static var wipeStoredVisitors: @MainActor (_ except: String?, _ wiped: @escaping @MainActor @Sendable ([String]) -> Void) -> Void = { except, wiped in
        KeychainVisitorStore.wipeEveryToken(except: except) { tokens in
            Task { @MainActor in wiped(tokens) }
        }
        #if canImport(UIKit)
        if except == nil {
            DraftStore.clearAll()
            ThreadMemory.clearAll()
            MediaLoader.purgeAll()
        }
        #endif
    }
    private static var languageOverride: String?
    private static var postedUnread = 0
    private static var lifecycleObservers: [NSObjectProtocol] = []
    /// The app's APNs token as hex, kept for the life of the process.
    private static var pushToken: String?

    /// Starts the chat for your inbox's widget token: loads the inbox's
    /// settings, restores the visitor's conversation and keeps the unread
    /// count up to date. It costs nothing on the calling thread: every disk
    /// and network step runs in the background. Calling it again with the
    /// same token does nothing; another token ends the previous chat.
    #if canImport(UIKit)
    @available(iOSApplicationExtension, unavailable)
    #endif
    public static func setup(widgetToken: String) {
        guard MainThread.check("setup") else {
            DispatchQueue.main.async { setup(widgetToken: widgetToken) }
            return
        }
        let token = widgetToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            Log.error("setup ignored: the widget token is empty.")
            return
        }
        if let session, session.widgetToken == token, session.baseURL == baseURL { return }
        tearDown()
        let session = makeSession(token, baseURL)
        session.engine.languageOverride = languageOverride
        session.engine.foreground = appIsInFront?() ?? appStateIsInFront()
        self.session = session
        SetupToken.shared.value = token
        // A visitor's end reaches the UI at once, before the app's next call.
        session.onVisitorEnded = { end in visitorEnded(end) }
        // A conversation read on screen keeps no notification.
        session.onConversationOnScreen = { id in DeliveredNotifications.remove(widgetToken: token, conversationId: id) }
        #if canImport(UIKit)
        // Quick Look's named copies are only for their screen.
        MediaLoader.removeFileCopies()
        let media = MediaLoader.shared(for: baseURL)
        #endif
        observation = session.observe { state in
            unreadChanged(state.unreadCount)
            #if canImport(UIKit)
            // A cookieless inbox keeps no picture on disk, and none goes
            // there before the inbox's settings say whether it is one.
            media.diskEnabled = state.config.map { !$0.cookielessEnabled } ?? false
            Overlay.shared.sessionChanged(state)
            #endif
        }
        installLifecycleObservers()
        session.setPushToken(pushToken)
        // An identify called before setup runs now (a logout before setup
        // has wiped already, and dropped an identify before it).
        let user = pendingUser
        pendingUser = nil
        Task { await session.start() }
        if let user {
            _ = session.identifyLater(user)
        }
    }

    /// Tells Deskwoot who the visitor is: a user of your app, signed by your
    /// server (Identity Verification). The chat then shows that user's
    /// conversations on every device. Call it on every app start as soon as
    /// your app knows its user: until `identify` or `logout()` comes, a user
    /// stored on this device stays untouched and the chat runs as a new
    /// anonymous visitor. The same user again is ready at once and verified
    /// in the background; another user replaces the previous one, whose
    /// data is deleted first.
    public static func identify(_ user: DeskwootUser) {
        guard MainThread.check("identify") else {
            DispatchQueue.main.async { identify(user) }
            return
        }
        // A malformed user changes nothing: a valid identify before it stays.
        guard user.isWellFormed else {
            Log.error(ConversationEngine.malformedUser)
            return
        }
        guard let session else {
            pendingUser = user
            return
        }
        // The ticket is taken now: a logout() right after this call wins.
        _ = session.identifyLater(user)
    }

    /// Forgets the visitor on this device: the next chat starts as a new,
    /// anonymous visitor. Call it when a user signs out of your app, and at
    /// a start where your app finds its user's session gone. Only then: it
    /// also deletes the chat of a visitor who never signed in.
    public static func logout() {
        guard MainThread.check("logout") else {
            DispatchQueue.main.async { logout() }
            return
        }
        pendingUser = nil
        tapGeneration += 1
        guard let session else {
            wipeStoredVisitors(nil) { tokens in forgetNotifications(of: tokens) }
            return
        }
        session.logout()
        // The stored visitors of the app's other inboxes are the same
        // person's: they go too, with their delivered notifications.
        wipeStoredVisitors(session.widgetToken) { tokens in forgetNotifications(of: tokens) }
    }

    /// The delivered Deskwoot notifications of widget tokens whose stored
    /// visitor a logout ended.
    private static func forgetNotifications(of widgetTokens: [String]) {
        for token in widgetTokens { DeliveredNotifications.remove(widgetToken: token) }
    }

    /// The chat's language as a BCP 47 tag (`"de"`, `"pt-BR"`), in place of
    /// the language your app runs in (nil). The inbox's fixed language
    /// always wins over both. Kept for the life of the process, never
    /// written to disk, untouched by `logout()`.
    public static var language: String? {
        get { languageOverride }
        set {
            guard MainThread.check("language") else {
                DispatchQueue.main.async { Deskwoot.language = newValue }
                return
            }
            let clean = newValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            languageOverride = (clean?.isEmpty ?? true) ? nil : clean
            if let session {
                let tag = languageOverride
                Task { await session.setLanguage(tag) }
            }
        }
    }

    #if canImport(UIKit)
    /// Light or dark for the messenger.
    public enum Theme: Sendable {
        /// Follows your app: the appearance of the screen the chat opens
        /// over (the default), so the chat matches the app around it.
        case system
        case light
        case dark
        /// The inbox's own setting, as on the website.
        case inbox
    }

    private static var themeValue: Theme = .system

    /// Light or dark for the messenger, the launcher and the in app card.
    /// Takes effect at once, also on a messenger that is open.
    public static var theme: Theme {
        get { themeValue }
        set {
            guard MainThread.check("theme") else {
                DispatchQueue.main.async { Deskwoot.theme = newValue }
                return
            }
            themeValue = newValue
            messenger?.themeChanged()
        }
    }

    /// Whether a reply that arrives while the messenger is closed shows a
    /// small card at the bottom of your app. On by default; a tap opens
    /// that conversation. It never shows over the messenger itself.
    @available(iOSApplicationExtension, unavailable)
    public static var inAppNotificationsEnabled: Bool {
        get { Overlay.shared.notificationsEnabled }
        set {
            guard MainThread.check("inAppNotificationsEnabled") else {
                DispatchQueue.main.async { Deskwoot.inAppNotificationsEnabled = newValue }
                return
            }
            Overlay.shared.notificationsEnabled = newValue
        }
    }

    /// Lifts the launcher by `points` above its place (20 over the bottom
    /// safe area), for example over your app's tab bar. The launcher also
    /// steps aside while your app presents a sheet or an alert.
    @available(iOSApplicationExtension, unavailable)
    public static func setLauncherBottomPadding(_ points: CGFloat) {
        guard MainThread.check("setLauncherBottomPadding") else {
            DispatchQueue.main.async { setLauncherBottomPadding(points) }
            return
        }
        Overlay.shared.launcherBottomPadding = max(0, points)
    }

    /// Shows or hides the round chat button with the unread badge over your
    /// app's content (hidden by default). A tap opens the messenger.
    @available(iOSApplicationExtension, unavailable)
    public static func setLauncherVisible(_ visible: Bool) {
        guard MainThread.check("setLauncherVisible") else {
            DispatchQueue.main.async { setLauncherVisible(visible) }
            return
        }
        Overlay.shared.launcherVisible = visible
    }

    /// Opens the messenger on its start page, over `viewController` or the
    /// app's top screen. Works right after `setup`: until the inbox's
    /// settings arrive the messenger shows a quiet loading state.
    @available(iOSApplicationExtension, unavailable)
    public static func present(from viewController: UIViewController? = nil) {
        guard MainThread.check("present") else {
            DispatchQueue.main.async { present(from: viewController) }
            return
        }
        show(.start, from: viewController)
    }

    /// Opens the visitor's newest running conversation, or a new one.
    @available(iOSApplicationExtension, unavailable)
    public static func presentConversation(from viewController: UIViewController? = nil) {
        guard MainThread.check("presentConversation") else {
            DispatchQueue.main.async { presentConversation(from: viewController) }
            return
        }
        show(.conversation, from: viewController)
    }

    /// Opens a new conversation with `text` in the composer, ready to edit
    /// and send; nothing is sent for the visitor.
    @available(iOSApplicationExtension, unavailable)
    public static func presentNewConversation(text: String? = nil, from viewController: UIViewController? = nil) {
        guard MainThread.check("presentNewConversation") else {
            DispatchQueue.main.async { presentNewConversation(text: text, from: viewController) }
            return
        }
        show(.newConversation(draft: text), from: viewController)
    }

    /// Opens the help center (the start page when the inbox has none).
    @available(iOSApplicationExtension, unavailable)
    public static func presentHelpCenter(from viewController: UIViewController? = nil) {
        guard MainThread.check("presentHelpCenter") else {
            DispatchQueue.main.async { presentHelpCenter(from: viewController) }
            return
        }
        show(.help, from: viewController)
    }

    /// Opens one conversation (a tap on the in app card or a notification):
    /// it opens once the visitor has settled, if it is theirs.
    @available(iOSApplicationExtension, unavailable)
    static func presentConversation(id: String, source: OpenRequest = .card) {
        show(.conversationId(id, source: source), from: nil)
    }

    /// Closes the messenger if it is shown.
    public static func dismiss() {
        guard MainThread.check("dismiss") else {
            DispatchQueue.main.async { dismiss() }
            return
        }
        if let messenger {
            messenger.presentingViewController?.dismiss(animated: true)
        } else {
            session?.setVisible(threadOnScreen: false)
        }
    }

    @available(iOSApplicationExtension, unavailable)
    private static func show(_ entry: MessengerEntry, from viewController: UIViewController?) {
        guard let session else {
            Log.error("present called before setup(widgetToken:): nothing to show.")
            return
        }
        // Every present asks for the config again (an owner's change shows
        // at the next open); the messenger's own refresh as it appears is
        // answered by this one.
        Task { await session.refresh() }
        if let messenger, messenger.presentingViewController != nil, !messenger.isBeingDismissed {
            messenger.open(entry)
            return
        }
        // The screen that can present now: the given one or the app's top,
        // up its presented screens; it must be in a window and not on its
        // way in or out. The overlay hears of the
        // messenger only once it appears.
        var presenter = viewController ?? topViewController()
        while let next = presenter?.presentedViewController, !next.isBeingDismissed { presenter = next }
        guard let presenter, presenter.view.window != nil, !presenter.isBeingPresented, !presenter.isBeingDismissed else {
            Log.error("present found no screen that can show the chat now. Pass a view controller that is on screen.")
            return
        }
        let controller = MessengerViewController(session: session, entry: entry, hostStyle: hostStyle(of: presenter))
        messenger = controller
        presenter.present(controller, animated: true)
    }

    /// The app's top screen in its active window.
    @available(iOSApplicationExtension, unavailable)
    private static func topViewController() -> UIViewController? {
        HostScreens.top()
    }

    /// The light or dark choice of the screen the chat opens over: an
    /// override on it, its parents or its window; else none (follow the app).
    private static func hostStyle(of presenter: UIViewController) -> UIUserInterfaceStyle {
        var current: UIViewController? = presenter
        while let controller = current {
            if controller.overrideUserInterfaceStyle != .unspecified { return controller.overrideUserInterfaceStyle }
            current = controller.parent ?? controller.presentingViewController
        }
        return presenter.view.window?.overrideUserInterfaceStyle ?? .unspecified
    }
    #endif

    // MARK: - Push notifications

    /// Hands the app's APNs device token to Deskwoot, so replies reach the
    /// visitor as push notifications while the app is closed. Call it from
    /// `application(_:didRegisterForRemoteNotificationsWithDeviceToken:)`
    /// on every start (the token is kept in memory only). Deskwoot never
    /// asks for the notification permission and never registers with Apple
    /// itself: your app does both, when it wants to. An empty `Data()`
    /// (after your app called `unregisterForRemoteNotifications()`) removes
    /// this phone's registration for the current visitor.
    public static func setPushToken(_ deviceToken: Data) {
        guard MainThread.check("setPushToken") else {
            DispatchQueue.main.async { setPushToken(deviceToken) }
            return
        }
        let hex = PushPayload.hex(deviceToken)
        pushToken = hex.isEmpty ? nil : hex
        session?.setPushToken(pushToken)
    }

    /// Whether a notification is a Deskwoot reply (pass
    /// `notification.request.content.userInfo`): it carries the `deskwoot`
    /// object, and after `setup` it is for the inbox given there. Your own
    /// pushes and those of another inbox answer false. Callable from any
    /// thread and in a notification service extension, where no `setup`
    /// runs and only the payload's shape is checked.
    public nonisolated static func isDeskwootNotification(_ userInfo: [AnyHashable: Any]) -> Bool {
        guard let push = PushPayload(userInfo: userInfo) else { return false }
        guard let token = SetupToken.shared.value else { return true }
        return push.widgetToken == token
    }

    /// For a notification that arrives while your app is in front (from
    /// `userNotificationCenter(_:willPresent:withCompletionHandler:)`): nil
    /// when it is not Deskwoot's, else how to show it. No banner while the
    /// visitor looks at that conversation, nor for a reply the in app card
    /// already showed, nor for a visitor this device forgot (a logout, another
    /// user); else a banner with sound.
    @available(iOSApplicationExtension, unavailable)
    public static func presentationOptions(for notification: UNNotification) -> UNNotificationPresentationOptions? {
        presentationOptions(userInfo: notification.request.content.userInfo)
    }

    @available(iOSApplicationExtension, unavailable)
    static func presentationOptions(userInfo: [AnyHashable: Any]) -> UNNotificationPresentationOptions? {
        guard let push = ownPush(userInfo), let session else { return nil }
        switch session.pushOwner(visitorKey: push.visitor) {
        case .current, .dormant:
            break
        case .forgotten:
            // Nothing of a visitor this device forgot shows; their phone
            // registration goes now.
            session.forgottenPushArrived(visitorKey: push.visitor)
            return []
        case .unknown:
            // The store is not read yet (moments after the start): nothing
            // shows rather than a reply that may be someone else's.
            return []
        }
        // The reply reaches the thread and the unread count at once.
        Task { await session.refresh() }
        if session.isOnScreen(conversationId: push.conversationId) { return [] }
        #if canImport(UIKit)
        if Overlay.shared.pushArrived(messageId: push.messageId) { return [.list] }
        #endif
        return [.banner, .list, .sound]
    }

    #if canImport(UIKit)
    /// For a tap on a notification (from
    /// `userNotificationCenter(_:didReceive:withCompletionHandler:)`): true
    /// when it is Deskwoot's, else false and the notification is yours to
    /// handle. A tap (the default action) opens the messenger: on that
    /// conversation once the visitor is loaded, if the push is for them,
    /// else on the start page; it shows its loading state meanwhile. A push
    /// for the user stored on this device waits for your `identify`, at
    /// most 10 s. Dismissing the notification or a custom action opens
    /// nothing.
    @available(iOSApplicationExtension, unavailable)
    public static func handleNotificationResponse(_ response: UNNotificationResponse) -> Bool {
        handleNotification(userInfo: response.notification.request.content.userInfo, action: response.actionIdentifier)
    }

    @available(iOSApplicationExtension, unavailable)
    static func handleNotification(userInfo: [AnyHashable: Any], action: String = UNNotificationDefaultActionIdentifier) -> Bool {
        guard let push = PushPayload(userInfo: userInfo) else { return false }
        if let session, push.widgetToken != session.widgetToken { return false }
        guard action == UNNotificationDefaultActionIdentifier else { return true }
        openWhenReady(push, generation: tapGeneration, tries: 20)
        return true
    }

    /// A tap that launched the app may come before `setup` or before its
    /// first screen is up: the messenger opens as soon as both are there,
    /// unless a logout came meanwhile.
    @available(iOSApplicationExtension, unavailable)
    private static func openWhenReady(_ push: PushPayload, generation: Int, tries: Int) {
        guard generation == tapGeneration else { return }
        if let session, messenger?.presentingViewController != nil || topViewController() != nil {
            guard push.widgetToken == session.widgetToken else { return }
            presentConversation(id: push.conversationId, source: .push(visitorKey: push.visitor))
            return
        }
        guard tries > 0 else {
            Log.error("a notification was tapped, but there was no screen to open the chat on.")
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            openWhenReady(push, generation: generation, tries: tries - 1)
        }
    }
    #endif

    /// The payload when the push is Deskwoot's and for this inbox.
    private static func ownPush(_ userInfo: [AnyHashable: Any]) -> PushPayload? {
        guard let push = PushPayload(userInfo: userInfo), let session, push.widgetToken == session.widgetToken else { return nil }
        return push
    }

    /// Team replies the visitor has not seen yet, across their conversations.
    /// `unreadCountDidChange` tells about changes only; read this for the
    /// first value. Readable from any thread.
    public nonisolated static var unreadCount: Int {
        UnreadCount.shared.value
    }

    // MARK: - Internals

    /// A visitor ended. The one on screen: their unsent texts, images and
    /// file copies go, and an open messenger starts over on its start page
    /// (the image viewer, the in app browser and every screen of theirs
    /// go). A stored user who never showed: their images and file copies
    /// on disk go. Runs before the app's next call is handled.
    #if canImport(UIKit)
    @available(iOSApplicationExtension, unavailable)
    #endif
    static func visitorEnded(_ end: VisitorEnd) {
        // No notification of a visitor who ended stays in the shade.
        if let token = session?.widgetToken { DeliveredNotifications.remove(widgetToken: token) }
        #if canImport(UIKit)
        switch end {
        case .shown:
            DraftStore.clearAll()
            ThreadMemory.clearAll()
            MediaLoader.purgeAll()
            Overlay.shared.visitorWiped()
            messenger?.visitorWiped()
        case .stored:
            MediaLoader.purgeStoredFiles()
        }
        #endif
    }

    private static func unreadChanged(_ count: Int) {
        UnreadCount.shared.value = count
        guard count != postedUnread else { return }
        postedUnread = count
        NotificationCenter.default.post(name: unreadCountDidChange, object: nil, userInfo: ["count": count])
    }

    #if canImport(UIKit)
    @available(iOSApplicationExtension, unavailable)
    #endif
    private static func tearDown() {
        #if canImport(UIKit)
        messenger?.presentingViewController?.dismiss(animated: false)
        messenger = nil
        Overlay.shared.reset()
        #endif
        observation?.cancel()
        observation = nil
        session?.onVisitorEnded = nil
        session?.onConversationOnScreen = nil
        session?.stop()
        session = nil
        SetupToken.shared.value = nil
        if postedUnread != 0 { unreadChanged(0) }
    }

    /// Poll and realtime run only while the app is in front (spec 5.4).
    private static func installLifecycleObservers() {
        #if canImport(UIKit)
        guard lifecycleObservers.isEmpty else { return }
        let center = NotificationCenter.default
        lifecycleObservers = [
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
                Task { @MainActor in await Deskwoot.session?.setForeground(false) }
            },
            center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in
                Task { @MainActor in await Deskwoot.session?.setForeground(true) }
            },
        ]
        #endif
    }

    /// Ends everything (tests).
    #if canImport(UIKit)
    @available(iOSApplicationExtension, unavailable)
    #endif
    static func resetForTesting() {
        tearDown()
        pendingUser = nil
        languageOverride = nil
        postedUnread = 0
        UnreadCount.shared.value = 0
        pushToken = nil
        tapGeneration += 1
        #if canImport(UIKit)
        themeValue = .system
        #endif
        appIsInFront = nil
    }
}

/// The widget token given to `setup`, for the payload check on any thread.
final class SetupToken: @unchecked Sendable {
    static let shared = SetupToken()
    private let lock = NSLock()
    private var stored: String?

    var value: String? {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
}

/// The unread count for readers on any thread.
final class UnreadCount: @unchecked Sendable {
    static let shared = UnreadCount()
    private let lock = NSLock()
    private var stored = 0

    var value: Int {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
}

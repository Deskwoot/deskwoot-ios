#if canImport(UIKit)
import UIKit

/// A window over the app that only catches touches on its own controls:
/// the launcher and the card. The app's views are never touched.
final class PassthroughWindow: UIWindow {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self || hit === rootViewController?.view ? nil : hit
    }
}

/// The root of the overlay window. UIKit takes the status bar, the
/// orientation, the home indicator and the edge gestures from the topmost
/// window, so this root answers with the app's own top screen's wishes:
/// the launcher never changes how the app looks or turns.
@available(iOSApplicationExtension, unavailable)
final class OverlayRootViewController: UIViewController {
    /// The app's top screen; tests set their own.
    var hostTop: () -> UIViewController? = { HostScreens.top() }

    override func loadView() {
        view = UIView()
        view.backgroundColor = .clear
    }

    /// The screen that decides, following the app's own `childFor...` chain.
    private func deciding(_ next: (UIViewController) -> UIViewController?) -> UIViewController? {
        guard var current = hostTop() else { return nil }
        var steps = 0
        while let child = next(current), child !== current, steps < 20 {
            current = child
            steps += 1
        }
        return current
    }

    /// The app's own style. `.default` would resolve against this window's
    /// light or dark, which follows `Deskwoot.theme`, not the app's screen:
    /// it is resolved here against the app's top screen instead.
    override var preferredStatusBarStyle: UIStatusBarStyle {
        let screen = deciding { $0.childForStatusBarStyle }
        let style = screen?.preferredStatusBarStyle ?? .default
        guard style == .default else { return style }
        let dark = (screen ?? hostTop())?.traitCollection.userInterfaceStyle == .dark
        return dark ? .lightContent : .darkContent
    }

    override var prefersStatusBarHidden: Bool {
        deciding { $0.childForStatusBarHidden }?.prefersStatusBarHidden ?? false
    }

    override var prefersHomeIndicatorAutoHidden: Bool {
        deciding { $0.childForHomeIndicatorAutoHidden }?.prefersHomeIndicatorAutoHidden ?? false
    }

    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge {
        deciding { $0.childForScreenEdgesDeferringSystemGestures }?.preferredScreenEdgesDeferringSystemGestures ?? []
    }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        hostTop()?.supportedInterfaceOrientations ?? .all
    }

    override var shouldAutorotate: Bool {
        hostTop()?.shouldAutorotate ?? true
    }

    /// Asks UIKit to read the wishes again (the window showed, the app's top changed).
    func refreshAppearance() {
        setNeedsStatusBarAppearanceUpdate()
        setNeedsUpdateOfHomeIndicatorAutoHidden()
        setNeedsUpdateOfScreenEdgesDeferringSystemGestures()
        if #available(iOS 16.0, *) { setNeedsUpdateOfSupportedInterfaceOrientations() }
    }
}

/// The app's own windows and screens (never the SDK's overlay).
@MainActor
@available(iOSApplicationExtension, unavailable)
enum HostScreens {
    /// The app's key window in its active scene.
    static func window() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        let windows = scene?.windows.filter { !($0 is PassthroughWindow) } ?? []
        return windows.first { $0.isKeyWindow } ?? windows.first
    }

    /// The app's top screen: the root, or what it presents (not one on its way out).
    static func top() -> UIViewController? {
        var top = window()?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }

    /// The app shows something over its root (a sheet, an alert) that is not the messenger.
    static func presentsSomething() -> Bool {
        guard let presented = window()?.rootViewController?.presentedViewController else { return false }
        return !(presented is MessengerViewController) && !presented.isBeingDismissed
    }
}

/// The launcher button and the card for a reply that arrives while the
/// messenger is closed. Neither ever shows over the messenger itself.
@MainActor
@available(iOSApplicationExtension, unavailable)
final class Overlay {
    static let shared = Overlay()

    var launcherVisible = false { didSet { update() } }
    /// Lifts the launcher (and the card above it) over the app's own bottom
    /// bar (`Deskwoot.setLauncherBottomPadding`).
    var launcherBottomPadding: CGFloat = 0 { didSet { layoutLauncher(); positionCard() } }
    var notificationsEnabled = true { didSet { if !notificationsEnabled { hideCard(animated: true) } } }
    private(set) var messengerShown = false

    private var window: PassthroughWindow?
    private var launcher: LauncherButton?
    private var card: MessageCardView?
    private var cardTimer: Task<Void, Never>?
    private var knownReplies: Set<String> = []
    /// Replies the card showed (a push for one of them brings no banner).
    private var announced: Set<String> = []
    private var primed = false
    /// The server time of the newest reply known: a reply that turns up
    /// later but is older (the history of a thread loading after the
    /// list) is no news.
    private var newestKnown: Date?
    private var lastState: SessionState?
    private var dismissObserver: NSObjectProtocol?
    /// While the overlay shows: follows the app's top screen (its status bar
    /// wishes, a sheet or alert it presents) at the end of every turn of the
    /// main run loop, so the launcher steps aside in the same frame the app
    /// presents something.
    private var watch: CFRunLoopObserver?
    /// How often the app's top screen was looked at (tests).
    private(set) var hostChecks = 0
    private weak var watchedTop: UIViewController?
    private var lastWishes = ""
    private var hostPresents = false

    private var appearObserver: NSObjectProtocol?

    private init() {
        dismissObserver = NotificationCenter.default.addObserver(forName: MessengerViewController.didDismiss, object: nil, queue: .main) { _ in
            Task { @MainActor in Overlay.shared.messengerClosed() }
        }
        appearObserver = NotificationCenter.default.addObserver(forName: MessengerViewController.willAppear, object: nil, queue: .main) { _ in
            Task { @MainActor in Overlay.shared.messengerOpened() }
        }
    }

    /// The messenger is on screen (its `viewWillAppear`: a presentation
    /// that failed never switches the overlay off).
    func messengerOpened() {
        messengerShown = true
        hideCard(animated: false)
        update()
    }

    func messengerClosed() {
        messengerShown = false
        // What the visitor saw in the messenger never pops up as a card.
        if let state = lastState { know(replies(state)) }
        update()
    }

    /// The visitor was wiped (a logout, a switch of user): a showing card
    /// with the previous visitor's reply goes.
    func visitorWiped() {
        hideCard(animated: false)
        knownReplies = []
        newestKnown = nil
        announced = []
        primed = false
        update()
    }

    /// A push for this reply arrived while the app is in front. True when
    /// the in app card already told the visitor about it (the system banner
    /// then stays away); else the reply counts as told, so no card follows
    /// the banner.
    func pushArrived(messageId: String?) -> Bool {
        guard let messageId else { return false }
        let told = announced.contains(messageId)
        knownReplies.insert(messageId)
        return told
    }

    func reset() {
        stopWatching()
        hostPresents = false
        hideCard(animated: false)
        knownReplies = []
        newestKnown = nil
        announced = []
        primed = false
        lastState = nil
        update()
    }

    /// Every change of the session: the launcher's badge and new replies.
    func sessionChanged(_ state: SessionState) {
        lastState = state
        launcher?.configure(state: state)
        let replies = replies(state)
        guard primed, state.visitorLoaded else {
            // Replies already there when the visitor's conversations load
            // (the app's start, an identify, a logout) are no news.
            knownReplies = Set(replies.keys)
            newestKnown = replies.values.max()
            primed = state.phase == .ready && state.visitorLoaded
            update()
            return
        }
        let fresh = Self.news(replies, known: knownReplies, newestKnown: newestKnown)
        know(replies)
        // Never over a screen the app does not own (a sheet, an alert it
        // presents) nor while a system alert makes the app inactive (the
        // notification permission).
        guard !fresh.isEmpty, !messengerShown, notificationsEnabled, state.unreadCount > 0, !HostScreens.presentsSomething(),
              UIApplication.shared.applicationState == .active else {
            update()
            return
        }
        if let newest = newestReply(state, among: fresh) {
            showCard(newest.message, conversationId: newest.conversationId, state: state)
        }
        update()
    }

    /// The visible replies of the thread and the newest of each conversation, with their server time.
    private func replies(_ state: SessionState) -> [String: Date] {
        var replies: [String: Date] = [:]
        for message in state.thread?.messages ?? [] where message.isVisibleReply { replies[message.id] = message.createdAt }
        for conversation in state.conversations {
            if let last = conversation.lastMessage, last.isVisibleReply { replies[last.id] = last.createdAt }
        }
        return replies
    }

    /// The replies that are news: not known yet and newer than the newest known one.
    static func news(_ replies: [String: Date], known: Set<String>, newestKnown: Date?) -> Set<String> {
        Set(replies.filter { id, at in !known.contains(id) && newestKnown.map { at > $0 } ?? true }.keys)
    }

    private func know(_ replies: [String: Date]) {
        knownReplies.formUnion(replies.keys)
        if let newest = replies.values.max(), newest > (newestKnown ?? .distantPast) { newestKnown = newest }
    }

    private func newestReply(_ state: SessionState, among ids: Set<String>) -> (message: Message, conversationId: String?)? {
        var best: (Message, String?)?
        for message in state.thread?.messages ?? [] where ids.contains(message.id) {
            if best == nil || message.createdAt > best!.0.createdAt { best = (message, state.thread?.conversationId) }
        }
        for conversation in state.conversations where conversation.unread > 0 {
            if let last = conversation.lastMessage, ids.contains(last.id), best == nil || last.createdAt > best!.0.createdAt {
                best = (last, conversation.id)
            }
        }
        return best.map { (message: $0.0, conversationId: $0.1) }
    }

    // MARK: - Window

    private func ensureWindow() -> PassthroughWindow? {
        if let window { return window }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else { return nil }
        let window = PassthroughWindow(windowScene: scene)
        window.windowLevel = .normal + 1
        window.backgroundColor = .clear
        window.rootViewController = OverlayRootViewController()
        window.isHidden = false
        window.accessibilityViewIsModal = false
        self.window = window
        (window.rootViewController as? OverlayRootViewController)?.refreshAppearance()
        startWatching()
        return window
    }

    /// Before the main run loop waits, while the overlay shows: the app's
    /// top screen may have changed its status bar, or present a sheet or
    /// an alert. No timer, no delay.
    func startWatching() {
        guard watch == nil else { return }
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { _, _ in
            MainActor.assumeIsolated { Overlay.shared.hostChanged() }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        watch = observer
    }

    func stopWatching() {
        if let watch { CFRunLoopObserverInvalidate(watch) }
        watch = nil
    }

    func hostChanged() {
        hostChecks += 1
        let top = HostScreens.top()
        if let root = window?.rootViewController as? OverlayRootViewController {
            // The app's top changed, or it changed its own wishes.
            let wishes = "\(root.prefersStatusBarHidden)|\(root.preferredStatusBarStyle.rawValue)|\(root.prefersHomeIndicatorAutoHidden)"
            if top !== watchedTop || wishes != lastWishes {
                watchedTop = top
                lastWishes = wishes
                root.refreshAppearance()
            }
        }
        let presents = HostScreens.presentsSomething()
        if presents != hostPresents {
            hostPresents = presents
            if presents { hideCard(animated: false) }
            update()
        }
    }

    /// The app's own light or dark: an override on its window or top screen, else the system's.
    private var hostStyle: UIUserInterfaceStyle {
        if let top = HostScreens.top(), top.overrideUserInterfaceStyle != .unspecified { return top.overrideUserInterfaceStyle }
        if let window = HostScreens.window(), window.overrideUserInterfaceStyle != .unspecified { return window.overrideUserInterfaceStyle }
        return .unspecified
    }

    private func update() {
        // The launcher steps aside while the app presents something over its root.
        let wantsLauncher = launcherVisible && !messengerShown && lastState?.config != nil && !hostPresents
        let wantsCard = card != nil && !messengerShown
        guard wantsLauncher || wantsCard else {
            launcher?.isHidden = true
            if card == nil {
                window?.isHidden = true
                window = nil
                launcher = nil
                // Still watching for the app's sheet to go while the launcher waits.
                if !(launcherVisible && !messengerShown && hostPresents) { stopWatching() }
            }
            return
        }
        guard let window = ensureWindow(), let root = window.rootViewController?.view else { return }
        window.isHidden = false
        // The card and the launcher follow the app's own light or dark.
        window.overrideUserInterfaceStyle = MessengerViewController.style(for: lastState?.config, host: hostStyle)
        if wantsLauncher {
            let button = launcher ?? makeLauncher(in: root)
            button.isHidden = false
            if let state = lastState { button.configure(state: state) }
        } else {
            launcher?.isHidden = true
        }
        positionCard()
    }

    private func makeLauncher(in root: UIView) -> LauncherButton {
        let button = LauncherButton()
        button.onTap = { Deskwoot.present() }
        root.addSubview(button)
        launcher = button
        layoutLauncher()
        return button
    }

    private func layoutLauncher() {
        guard let launcher, let root = launcher.superview else { return }
        launcher.translatesAutoresizingMaskIntoConstraints = false
        let left = lastState?.config?.widgetPosition == "left"
        NSLayoutConstraint.deactivate(root.constraints.filter { $0.firstItem === launcher || $0.secondItem === launcher })
        NSLayoutConstraint.activate([
            launcher.bottomAnchor.constraint(equalTo: root.safeAreaLayoutGuide.bottomAnchor, constant: -20 - launcherBottomPadding),
            left
                ? launcher.leftAnchor.constraint(equalTo: root.safeAreaLayoutGuide.leftAnchor, constant: 20)
                : launcher.rightAnchor.constraint(equalTo: root.safeAreaLayoutGuide.rightAnchor, constant: -20),
        ])
    }

    // MARK: - The card

    private func showCard(_ message: Message, conversationId: String?, state: SessionState) {
        guard let config = state.config, let window = ensureWindow(), let root = window.rootViewController?.view else { return }
        hideCard(animated: false)
        announced.insert(message.id)
        let strings = Strings(locale: state.locale, formOfAddress: config.formOfAddress)
        let theme = MessengerTheme(brandColor: config.brandColor)
        let author = People(config: config, fallbackName: strings(.support)).author(of: message)
        let view = MessageCardView()
        view.configure(
            author: author,
            text: MessageText.preview(message, strings: strings),
            age: DateFormatting(strings: strings).cardAge(message.createdAt, now: Date()),
            theme: theme, strings: strings, media: MediaLoader.shared(for: Deskwoot.baseURL)
        )
        view.onOpen = { [weak self] in
            self?.hideCard(animated: false)
            if let conversationId {
                Deskwoot.presentConversation(id: conversationId)
            } else {
                Deskwoot.presentConversation()
            }
        }
        view.onHide = { [weak self] in self?.hideCard(animated: true) }
        // The card speaks the messenger's language, also its direction.
        forceDirection(view, rightToLeft: strings.isRightToLeft)
        root.addSubview(view)
        card = view
        positionCard()
        view.layoutIfNeeded()
        if !UIAccessibility.isReduceMotionEnabled {
            view.alpha = 0
            view.transform = CGAffineTransform(translationX: 0, y: 8).scaledBy(x: 0.96, y: 0.96)
            UIView.animate(withDuration: 0.24, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
                view.alpha = 1
                view.transform = .identity
            }
        }
        Speech.announce(view.accessibilityLabel ?? "")
        cardTimer?.cancel()
        cardTimer = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            guard !Task.isCancelled else { return }
            self?.hideCard(animated: true)
        }
    }

    private func positionCard() {
        guard let card, let root = card.superview else { return }
        card.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.deactivate(root.constraints.filter { $0.firstItem === card || $0.secondItem === card })
        let bottom: NSLayoutConstraint
        if let launcher, !launcher.isHidden {
            bottom = card.bottomAnchor.constraint(equalTo: launcher.topAnchor, constant: -16)
        } else {
            bottom = card.bottomAnchor.constraint(equalTo: root.safeAreaLayoutGuide.bottomAnchor, constant: -12 - launcherBottomPadding)
        }
        let width = card.widthAnchor.constraint(equalToConstant: 400)
        width.priority = .defaultHigh
        NSLayoutConstraint.activate([
            bottom,
            card.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            card.leadingAnchor.constraint(greaterThanOrEqualTo: root.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            card.trailingAnchor.constraint(lessThanOrEqualTo: root.safeAreaLayoutGuide.trailingAnchor, constant: -12),
            width,
        ])
    }

    private func hideCard(animated: Bool) {
        cardTimer?.cancel()
        guard let card else { return }
        self.card = nil
        if animated && !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: 0.2, animations: {
                card.alpha = 0
                card.transform = CGAffineTransform(translationX: 0, y: 8)
            }, completion: { _ in
                card.removeFromSuperview()
                self.update()
            })
        } else {
            card.removeFromSuperview()
            update()
        }
    }
}

/// The web widget's round chat button (design 1.2, 2.16): the brand
/// gradient, the white launcher glyph, a red unread badge.
final class LauncherButton: PressableControl {
    private let gradient = CAGradientLayer()
    private let glyph = IconView(.launcherLogo)
    private let badge = UILabel()
    private let side: CGFloat = 48

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.addSublayer(gradient)
        addSubview(glyph)
        addSubview(badge)
        glyph.tintColor = .white
        badge.textAlignment = .center
        badge.textColor = .white
        badge.font = .systemFont(ofSize: 11, weight: .bold)
        badge.backgroundColor = UIColor(red: 0xef / 255, green: 0x44 / 255, blue: 0x44 / 255, alpha: 1)
        badge.layer.borderColor = UIColor.white.cgColor
        badge.layer.borderWidth = 2
        badge.clipsToBounds = true
        badge.isAccessibilityElement = false
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.18
        layer.shadowRadius = 10
        layer.shadowOffset = CGSize(width: 0, height: 4)
        accessibilityIdentifier = "deskwoot.launcher"
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: side),
            heightAnchor.constraint(equalToConstant: side),
        ])
    }

    func configure(state: SessionState) {
        guard let config = state.config else { return }
        let palette = Palette.brandPalette(config.brandColor, isDark: false)
        gradient.colors = [RGBA(hex: palette.brand).uiColor.cgColor, RGBA(hex: palette.deep).uiColor.cgColor]
        gradient.startPoint = CGPoint(x: 0, y: 0)
        gradient.endPoint = CGPoint(x: 1, y: 1)
        let strings = Strings(locale: state.locale, formOfAddress: config.formOfAddress)
        // The badge sits at the top end corner of the messenger's language.
        semanticContentAttribute = strings.isRightToLeft ? .forceRightToLeft : .forceLeftToRight
        accessibilityLabel = config.launcherTitle ?? strings(.launcherDefault)
        let count = state.unreadCount
        badge.isHidden = count == 0
        badge.text = count > 99 ? "99+" : String(count)
        // "1 new message", "3 new messages", in the language's own order
        // and plural form.
        accessibilityValue = count == 0 ? nil : strings.unreadCount(count)
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        gradient.frame = bounds
        gradient.cornerRadius = bounds.width / 2
        let glyphSide = bounds.width * 0.47
        glyph.frame = CGRect(x: (bounds.width - glyphSide) / 2, y: (bounds.height - glyphSide) / 2, width: glyphSide, height: glyphSide)
        let size = badge.sizeThatFits(.zero)
        let width = max(20, size.width + 10)
        let rightToLeft = effectiveUserInterfaceLayoutDirection == .rightToLeft
        badge.frame = CGRect(x: rightToLeft ? -4 : bounds.width - width + 4, y: -4, width: width, height: 20)
        badge.layer.cornerRadius = 10
        layer.shadowPath = UIBezierPath(ovalIn: bounds).cgPath
    }

    override func applyPressed(_ pressed: Bool) {
        UIView.animate(withDuration: 0.134) {
            self.transform = pressed ? CGAffineTransform(scaleX: 0.85, y: 0.85) : .identity
        }
    }
}

/// The card above the app for a reply the visitor has not seen (design 2.16):
/// face, name and age, 2 lines of the message, a hide button.
final class MessageCardView: UIView {
    var onOpen: (() -> Void)?
    var onHide: (() -> Void)?
    private let face = FaceView()
    private let text = UILabel()
    private let meta = UILabel()
    private let hide = IconButton(.close, size: 28, iconSize: 12, stroke: 2.6)

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 20
        layer.cornerCurve = .continuous
        layer.borderWidth = 1
        text.numberOfLines = 2
        let column = UIStackView(arrangedSubviews: [text, meta])
        column.axis = .vertical
        column.spacing = 2
        let row = HitStack(arrangedSubviews: [face, column, hide])
        row.axis = .horizontal
        row.spacing = 12
        row.alignment = .center
        addSubview(row)
        for view in [row, face] { view.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([
            face.widthAnchor.constraint(equalToConstant: 32),
            face.heightAnchor.constraint(equalToConstant: 32),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
        ])
        hide.accessibilityIdentifier = "deskwoot.inAppCard.hide"
        hide.onTap = { [weak self] in self?.onHide?() }
        let tap = UITapGestureRecognizer(target: self, action: #selector(open))
        addGestureRecognizer(tap)
        let swipe = UISwipeGestureRecognizer(target: self, action: #selector(swiped))
        swipe.direction = .down
        addGestureRecognizer(swipe)
        isAccessibilityElement = false
        accessibilityIdentifier = "deskwoot.inAppCard"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private var theme: MessengerTheme?

    func configure(author: Author, text value: String, age: String, theme: MessengerTheme, strings: Strings, media: MediaLoader) {
        self.theme = theme
        backgroundColor = theme.bg
        restyle()
        face.configure(author.face, theme: theme, media: media)
        text.attributedText = .styled(value, font: MessengerFont.font(14, maxScale: MessengerFont.chromeScale), color: theme.ink, lineHeight: 1.43, lineBreak: .byTruncatingTail, direction: strings.isRightToLeft ? .rightToLeft : .natural)
        meta.attributedText = .styled(strings(.cardMeta, author.name, age), font: MessengerFont.font(12, maxScale: MessengerFont.chromeScale), color: theme.ink3, direction: strings.isRightToLeft ? .rightToLeft : .natural)
        hide.apply(theme)
        hide.accessibilityLabel = strings(.hideMessage)
        let open = ActionElement(accessibilityContainer: self)
        open.action = { [weak self] in self?.onOpen?() }
        open.accessibilityLabel = "\(strings(.newMessages)): \(author.name), \(age). \(value)"
        open.accessibilityTraits = .button
        open.accessibilityIdentifier = "deskwoot.inAppCard.open"
        open.accessibilityFrameInContainerSpace = bounds
        accessibilityElements = [open, hide]
        accessibilityLabel = open.accessibilityLabel
    }

    /// Border and shadow resolved with the card's own light or dark, again
    /// when it changes.
    private func restyle() {
        guard let theme else { return }
        layer.borderColor = theme.line.resolvedColor(with: traitCollection).cgColor
        layer.shadowColor = UIColor(red: 15 / 255, green: 23 / 255, blue: 42 / 255, alpha: 1).cgColor
        layer.shadowOpacity = traitCollection.userInterfaceStyle == .dark ? 0.4 : 0.14
        layer.shadowRadius = 14
        layer.shadowOffset = CGSize(width: 0, height: 4)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        restyle()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        restyle()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: 20).cgPath
        if let open = accessibilityElements?.first as? UIAccessibilityElement { open.accessibilityFrameInContainerSpace = bounds }
    }

    @objc private func open() { onOpen?() }
    @objc private func swiped() { onHide?() }
}

/// Forces a direction on a view and everything in it (the overlay window
/// follows the app's direction, the card the messenger's language).
@MainActor
func forceDirection(_ view: UIView, rightToLeft: Bool) {
    view.semanticContentAttribute = rightToLeft ? .forceRightToLeft : .forceLeftToRight
    for subview in view.subviews { forceDirection(subview, rightToLeft: rightToLeft) }
}

/// An accessibility element that runs an action when activated.
final class ActionElement: UIAccessibilityElement {
    var action: (() -> Void)?

    override func accessibilityActivate() -> Bool {
        action?()
        return action != nil
    }
}
#endif

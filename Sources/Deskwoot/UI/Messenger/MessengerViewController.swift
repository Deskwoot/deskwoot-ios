#if canImport(UIKit)
import SafariServices
import UIKit

/// How the messenger opens (`Deskwoot.present...`).
enum MessengerEntry: Equatable {
    /// The start page (design 3.2).
    case start
    /// The newest running conversation, or a new one.
    case conversation
    /// A specific conversation (a notification or the in app card): it
    /// opens once the visitor has settled, if it is theirs, else the start
    /// page shows; the loading state shows meanwhile.
    case conversationId(String, source: OpenRequest = .card)
    /// A new conversation with this text in the composer, not sent.
    case newConversation(draft: String?)
    case help
}

/// Moves between the messenger's screens by the web's rules (design 3.1):
/// the start page and the help are top level and start a new trail, a form
/// replaces itself with the thread, back goes to the parent when the trail
/// is empty.
@MainActor
protocol MessengerNavigator: AnyObject {
    func show(_ route: MessengerRoute, animated: Bool)
    func back()
    func close()
    /// Back from this screen: inside Direkt's sheet it steps back in the sheet.
    func back(from screen: UIViewController)
    /// Close on this screen: Direkt's sheet goes back to the chat, else the messenger closes.
    func close(from screen: UIViewController)
    /// "Write to us", "New conversation", "Ask Fynn": a new conversation through the steps before a chat.
    /// `article`: the help center article the question comes from (its card waits above the field).
    func startConversation(draft: String?, article: HelpArticleRef?)
    func openConversation(id: String)
    /// The form or email step is done: the thread takes its place.
    func finishGate()
    /// Opens a link: web links in the in app browser, others by the system.
    func open(_ url: URL)
    func present(_ controller: UIViewController)
}

/// The messenger: a container that sets the look (light or dark, left to
/// right or right to left) on its child, a navigation controller with a
/// hidden bar and the system swipe back. One per open; closing it releases
/// every view while the session keeps running.
@MainActor
final class MessengerViewController: UIViewController, MessengerNavigator, UINavigationControllerDelegate, UIGestureRecognizerDelegate {
    let context: MessengerContext
    /// How it opened; used once, by the first build. A later build (the
    /// look changed) keeps the screens the visitor is on instead.
    private var entry: MessengerEntry?
    /// This messenger asked the session for a conversation and shows its
    /// loading state until the session decided.
    private var waitsForOpen = false
    /// A tapped conversation on screen that the server has not shown a row
    /// of yet: when it shows none, the start page takes its place.
    private var unconfirmedTap: String?
    /// The screens the messenger showed when a tap made it wait: they come
    /// back when the tap's wait for `identify` runs out.
    private var trailBeforeTap: [MessengerRoute]?
    private let navigation = UINavigationController()
    private var observation: SessionObservation?
    private var built = false
    private let loading = UILabel()
    /// Close in every state before the chat is built.
    private let stateClose = IconButton(.close, iconSize: 20, stroke: 1.8)
    private var failureView: UIView?
    private var failureReason: SessionFailure?
    /// Direkt's sheet over the chat, while it shows.
    private var sheet: SheetHost?
    /// The control VoiceOver was on when the sheet opened: focus goes back
    /// to it when the sheet closes.
    private weak var sheetOpener: UIView?
    /// The light or dark choice before the inbox's setting is known.
    private let hostStyle: UIUserInterfaceStyle
    static let didDismiss = Notification.Name("DeskwootMessengerDidDismiss")
    static let willAppear = Notification.Name("DeskwootMessengerWillAppear")

    init(session: ChatSession, entry: MessengerEntry, hostStyle: UIUserInterfaceStyle) {
        context = MessengerContext(session: session, design: designFor(session.state.config))
        self.entry = entry
        self.hostStyle = hostStyle
        super.init(nibName: nil, bundle: nil)
        if case .conversationId(let id, let source) = entry {
            session.requestOpen(id: id, source: source)
            waitsForOpen = true
        } else {
            // The newest request wins over a tap that still waits.
            session.cancelOpen()
        }
        context.navigator = self
        if UIDevice.current.userInterfaceIdiom == .pad {
            modalPresentationStyle = .formSheet
            preferredContentSize = CGSize(width: 440, height: 760)
        } else {
            modalPresentationStyle = .pageSheet
        }
        if let sheet = sheetPresentationController {
            sheet.detents = [.large()]
            sheet.prefersGrabberVisible = false
        }
        overrideUserInterfaceStyle = Self.style(for: session.state.config, host: hostStyle)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// `Deskwoot.theme`: system follows the app around the chat, inbox the
    /// inbox's own setting (as on the website).
    static func style(for config: WidgetConfig?, host: UIUserInterfaceStyle) -> UIUserInterfaceStyle {
        switch Deskwoot.theme {
        case .system: return host
        case .light: return .light
        case .dark: return .dark
        case .inbox: return config?.widgetTheme == "dark" ? .dark : .light
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityIdentifier = "deskwoot.messenger"
        navigation.setNavigationBarHidden(true, animated: false)
        navigation.delegate = self
        navigation.interactivePopGestureRecognizer?.delegate = self
        addChild(navigation)
        view.addSubview(navigation.view)
        navigation.view.frame = view.bounds
        navigation.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        navigation.didMove(toParent: self)

        // Before the config is known: "Loading..." in the app's own light or
        // dark (a dark app never flashes a white sheet).
        loading.textAlignment = .center
        loading.font = MessengerFont.font(14)
        loading.adjustsFontForContentSizeCategory = true
        view.addSubview(loading)
        loading.translatesAutoresizingMaskIntoConstraints = false
        stateClose.accessibilityIdentifier = "deskwoot.close"
        stateClose.onTap = { [weak self] in self?.close() }
        view.addSubview(stateClose)
        NSLayoutConstraint.activate([
            loading.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            loading.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            stateClose.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            stateClose.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
        ])

        context.onLookChange = { [weak self] in self?.applyLook() }
        applyLook()
        observation = context.observe { [weak self] state in self?.sessionChanged(state) }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // Only a messenger that really appears switches the launcher and the card off.
        NotificationCenter.default.post(name: Self.willAppear, object: nil)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        let session = context.session
        Task { await session.refresh() }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || presentingViewController == nil {
            context.session.setVisible(threadOnScreen: false)
            // The copies of files the visitor opened were only for the
            // messenger's screens; a preview that closes with the messenger
            // does not delete its own.
            MediaLoader.removeFileCopies()
            NotificationCenter.default.post(name: Self.didDismiss, object: nil)
        }
    }

    deinit {
        Log.debug("messenger released")
    }

    private func sessionChanged(_ state: SessionState) {
        overrideUserInterfaceStyle = Self.style(for: state.config, host: hostStyle)
        if !built, state.config != nil, !(waitsForOpen && state.pendingOpen != nil) {
            build()
        } else if built, DesignKind(config: state.config) != context.design.kind {
            // The inbox's look changed while the messenger shows (the fresh
            // config after the cached one it opened with, or a change in
            // Deskwoot): the screens the visitor is on are built anew in the
            // new look, never the way it was first opened.
            rebuildInNewLook()
        }
        if built { followTap(state) }
        let strings = context.strings
        let theme = context.theme
        if !built {
            loading.text = state.phase == .failed ? nil : strings(.loading)
            loading.textColor = theme.ink3
            view.backgroundColor = theme.bg
        }
        stateClose.apply(theme)
        stateClose.accessibilityLabel = strings(.close)
        // The failed state shows whenever the session failed, also over the
        // screens of a messenger already built (an identity check without
        // an answer, a widget the server refuses).
        let failed = state.phase == .failed
        if failed, let shown = failureReason, shown != state.failure {
            // Another reason: word it anew.
            showFailure(false)
        }
        failureReason = state.failure
        showFailure(failed)
        if built {
            stateClose.isHidden = !failed
            // VoiceOver reaches the failed state alone while it shows.
            navigation.view.accessibilityElementsHidden = failed || sheet != nil
            sheet?.view.accessibilityElementsHidden = failed
            if failed { view.endEditing(true) }
        }
    }

    /// A tapped conversation opened on the strength of its visitor key: once
    /// the server showed a row of it, it is the visitor's; when it showed
    /// none, it is not, and the start page shows.
    private func followTap(_ state: SessionState) {
        guard let id = unconfirmedTap else { return }
        if context.session.tapRefused(id) {
            unconfirmedTap = nil
            show(.start, animated: false)
        } else if state.thread?.conversationId != id || !context.session.tapUnconfirmed(id) {
            unconfirmedTap = nil
        }
    }

    /// The language and the brand: the layout direction and the colors.
    private func applyLook() {
        applyDirection(to: navigation)
        if let sheet { applyDirection(to: sheet) }
        navigation.view.backgroundColor = context.theme.bg
        if built { view.backgroundColor = context.theme.bg }
    }

    /// The language's direction on a child: the navigation and Direkt's
    /// sheet are siblings, each gets it.
    private func applyDirection(to child: UIViewController) {
        let rtl = context.strings.isRightToLeft
        let direction: UITraitEnvironmentLayoutDirection = rtl ? .rightToLeft : .leftToRight
        if #available(iOS 17.0, *) {
            child.traitOverrides.layoutDirection = direction
        } else {
            setOverrideTraitCollection(UITraitCollection(layoutDirection: direction), forChild: child)
        }
        child.view.semanticContentAttribute = rtl ? .forceRightToLeft : .forceLeftToRight
    }

    private func build() {
        built = true
        loading.isHidden = true
        stateClose.isHidden = true
        failureView?.removeFromSuperview()
        failureView = nil
        // The inbox's look, now that its config is known (the messenger may
        // have opened before it).
        context.design = designFor(context.config)
        view.backgroundColor = context.theme.bg
        navigation.setViewControllers([context.design.makeStartScreen(context)], animated: false)
        let first = entry
        let before = trailBeforeTap
        // An app's text and an entry are used once.
        entry = nil
        trailBeforeTap = nil
        waitsForOpen = false
        if case .conversationId(let id, _)? = first, let before, context.session.tapWaitRanOut(id) {
            // The tap's wait for identify ran out: the screens of before it.
            for route in before { show(route, animated: false) }
        } else if let first {
            open(first, animated: false)
        }
    }

    /// Back to the loading state: a notification tap waits for the visitor
    /// to settle, the messenger shows no other conversation meanwhile.
    private func unbuild() {
        guard built else { return }
        built = false
        unconfirmedTap = nil
        closeSheet(animated: false)
        for screen in navigation.viewControllers { (screen as? GateViewController)?.replacedWithoutLeaving() }
        navigation.setViewControllers([], animated: false)
        loading.isHidden = false
        stateClose.isHidden = false
        view.bringSubviewToFront(loading)
        view.bringSubviewToFront(stateClose)
        sessionChanged(context.state)
    }

    /// The look changed while the messenger shows: the same screens in the
    /// new look (the same conversation and draft, the same list, help,
    /// collection or article).
    private func rebuildInNewLook() {
        let trail = currentTrail()
        let replaced = navigation.viewControllers + (sheet?.navigation.viewControllers ?? [])
        for screen in replaced { (screen as? GateViewController)?.replacedWithoutLeaving() }
        closeSheet(animated: false)
        context.design = designFor(context.config)
        view.backgroundColor = context.theme.bg
        navigation.setViewControllers([context.design.makeStartScreen(context)], animated: false)
        for route in trail { show(route, animated: false) }
    }

    /// The routes of the screens on the stack and in Direkt's sheet, from
    /// the bottom; start pages give none (Direkt's chat is the thread).
    func currentTrail() -> [MessengerRoute] {
        let screens = navigation.viewControllers + (sheet?.navigation.viewControllers ?? [])
        return screens.compactMap { screen -> MessengerRoute? in
            switch screen {
            case is ThreadViewController: return .thread
            case is GateViewController: return .gate
            case is ConversationListViewController: return .conversations
            case is HelpViewController: return .help(focusSearch: false)
            case let collection as CollectionViewController: return .collection(collection.collection)
            case let article as ArticleViewController: return .article(slug: article.slug, title: article.initialTitle)
            default: return nil
            }
        }
    }

    private var style: DesignStyle { context.design.style }

    /// The visitor was wiped while the messenger is open: whatever it
    /// presents goes, and it starts over on the start page.
    func visitorWiped() {
        unconfirmedTap = nil
        trailBeforeTap = nil
        // Everything presented over the messenger goes, not only the top one.
        if presentedViewController != nil { dismiss(animated: false) }
        closeSheet(animated: false)
        guard built else { return }
        for screen in navigation.viewControllers { (screen as? GateViewController)?.replacedWithoutLeaving() }
        navigation.setViewControllers([context.design.makeStartScreen(context)], animated: false)
    }

    /// Light or dark again (`Deskwoot.theme` changed).
    func themeChanged() {
        overrideUserInterfaceStyle = Self.style(for: context.config, host: hostStyle)
    }

    /// Opens an entry on a messenger that is already shown. While it still
    /// loads, the newest entry waits for the build; a conversation of a tap
    /// waits for the visitor to settle in the loading state.
    func open(_ entry: MessengerEntry) {
        if case .conversationId(let id, let source) = entry {
            context.session.requestOpen(id: id, source: source)
            waitsForOpen = true
        } else {
            context.session.cancelOpen()
            waitsForOpen = false
        }
        guard built, !(waitsForOpen && context.state.pendingOpen != nil) else {
            if built { trailBeforeTap = currentTrail() }
            self.entry = entry
            unbuild()
            return
        }
        waitsForOpen = false
        open(entry, animated: true)
    }

    private func open(_ entry: MessengerEntry, animated: Bool) {
        switch entry {
        case .start:
            if sheet != nil || navigation.viewControllers.count > 1 || !(navigation.topViewController is StartScreen) {
                show(.start, animated: animated)
            }
        case .help:
            // An inbox without a help center: the start page.
            if context.config?.helpCenterEnabled == true {
                show(.help(focusSearch: false), animated: animated)
            } else {
                open(.start, animated: animated)
            }
        case .conversation:
            let thread = context.thread
            if thread.conversationId != nil && !thread.inEndState {
                pushThread(animated: animated)
            } else if let running = ScreenModels.runningConversation(context.state.conversations) {
                openConversation(id: running.id, animated: animated)
            } else {
                // Before the visitor's conversations are known, an empty
                // thread is entered as it is: the restore may still bring
                // the running one.
                startConversation(draft: nil, animated: animated, markNew: context.state.visitorLoaded)
            }
        case .conversationId(let id, _):
            // The session decided: the visitor's own conversation is open
            // now (in continuous chat, the one thread that holds it); any
            // other id shows the start page.
            let thread = context.thread
            let continuous = context.config?.continuousChat ?? false
            if thread.conversationId == id || (continuous && thread.segments.contains { $0.id == id }) {
                closeSheet(animated: false)
                pushThread(animated: animated)
                unconfirmedTap = context.session.tapUnconfirmed(id) ? id : nil
            } else {
                // Texts held for a step the tap took away go back into the field.
                if thread.hasHeldMessages { context.leaveGate() }
                show(.start, animated: animated)
            }
        case .newConversation(let draft):
            startConversation(draft: draft, animated: animated)
        }
    }

    private func showFailure(_ failed: Bool) {
        guard failed else {
            failureView?.removeFromSuperview()
            failureView = nil
            return
        }
        guard failureView == nil else { return }
        let strings = context.strings
        let theme = context.theme
        let text = UILabel()
        let failure = context.failure(context.state)
        text.text = failure.text
        text.numberOfLines = 0
        text.textAlignment = .center
        text.font = MessengerFont.font(14)
        text.textColor = theme.ink
        let retry = UIButton.padded(NSDirectionalEdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
        retry.setAttributedTitle(.styled(strings(.tryAgain), font: MessengerFont.font(14, .medium), color: theme.ink, alignment: .center), for: .normal)
        retry.accessibilityLabel = strings(.tryAgain)
        retry.layer.cornerRadius = 22
        retry.layer.borderWidth = 1
        retry.layer.borderColor = theme.line2.resolvedColor(with: traitCollection).cgColor
        retry.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        retry.accessibilityIdentifier = "deskwoot.retry"
        retry.addAction(UIAction { [weak self] _ in
            guard let session = self?.context.session else { return }
            Task { await session.refresh() }
        }, for: .touchUpInside)
        retry.isHidden = !failure.retry
        let column = UIStackView(arrangedSubviews: [text, retry])
        column.axis = .vertical
        column.spacing = 12
        column.alignment = .center
        column.accessibilityElements = [text, retry]
        text.accessibilityTraits = .staticText
        let container = UIView()
        // Opaque: it also covers screens the messenger built before.
        container.backgroundColor = theme.bg
        container.addSubview(column)
        column.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            column.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            column.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            text.widthAnchor.constraint(lessThanOrEqualToConstant: 280),
        ])
        view.addSubview(container)
        view.bringSubviewToFront(stateClose)
        container.frame = view.bounds
        container.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        failureView = container
        UIAccessibility.post(notification: .screenChanged, argument: text)
    }

    // MARK: - Navigator

    func show(_ route: MessengerRoute, animated: Bool) {
        let design = context.design
        if style.sheets {
            showDirekt(route, animated: animated)
            return
        }
        switch route {
        case .start:
            replaceRoot(design.makeStartScreen(context))
        case .help(let focus):
            replaceRoot(design.makeHelpScreen(context, focusSearch: focus))
        case .thread:
            pushThread(animated: animated)
        case .gate:
            navigation.pushViewController(GateViewController(context: context), animated: animated)
        case .conversations:
            navigation.pushViewController(ConversationListViewController(context: context), animated: animated)
        case .collection(let collection):
            navigation.pushViewController(CollectionViewController(context: context, collection: collection), animated: animated)
        case .article(let slug, let title):
            navigation.pushViewController(ArticleViewController(context: context, slug: slug, title: title), animated: animated)
        }
    }

    /// Direkt (design 2.15, 3.1): the chat is the start; the list and the
    /// help start a sheet's trail, a collection and an article step into it
    /// (or open the sheet on their own, from the tray); the steps before a
    /// chat go over the chat itself.
    private func showDirekt(_ route: MessengerRoute, animated: Bool) {
        switch route {
        case .start, .thread:
            closeSheet(animated: animated)
            pushThread(animated: animated)
        case .gate:
            closeSheet(animated: false)
            navigation.pushViewController(GateViewController(context: context), animated: animated)
        case .help(let focus):
            presentSheet(context.design.makeHelpScreen(context, focusSearch: focus), root: true)
        case .conversations:
            presentSheet(ConversationListViewController(context: context), root: true)
        case .collection(let collection):
            presentSheet(CollectionViewController(context: context, collection: collection), root: sheet == nil)
        case .article(let slug, let title):
            presentSheet(ArticleViewController(context: context, slug: slug, title: title), root: sheet == nil)
        }
    }

    private func presentSheet(_ controller: UIViewController, root: Bool) {
        if let sheet {
            if root {
                sheet.navigation.setViewControllers([controller], animated: false)
            } else {
                (controller as? MessengerScreen)?.accessibilityOpener = AccessibilityFocus.current
                sheet.navigation.pushViewController(controller, animated: false)
            }
            focusSheetTitle()
            return
        }
        sheetOpener = AccessibilityFocus.current
        view.endEditing(true)
        let host = SheetHost(theme: context.theme)
        host.onDismiss = { [weak self] in self?.closeSheet(animated: true) }
        host.navigation.setViewControllers([controller], animated: false)
        addChild(host)
        applyDirection(to: host)
        view.addSubview(host.view)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.didMove(toParent: self)
        sheet = host
        // The chat under the sheet is not what the visitor sees now (no
        // seen=1), and VoiceOver does not reach it.
        (navigation.viewControllers.first as? ThreadViewController)?.setCovered(true)
        navigation.view.accessibilityElementsHidden = true
        host.animateIn()
        focusSheetTitle()
    }

    /// VoiceOver's focus goes to the title of the screen on top of Direkt's
    /// sheet.
    private func focusSheetTitle() {
        guard let sheet, let screen = sheet.navigation.topViewController else { return }
        screen.loadViewIfNeeded()
        sheet.view.layoutIfNeeded()
        AccessibilityFocus.moveTo((screen as? MessengerScreen)?.header.flatMap { Self.headerTitle(in: $0) })
    }

    /// The title element of a header (`deskwoot.header.title`).
    private static func headerTitle(in view: UIView) -> UIView? {
        if view.accessibilityIdentifier == "deskwoot.header.title" { return view }
        for subview in view.subviews {
            if let title = headerTitle(in: subview) { return title }
        }
        return nil
    }

    private func closeSheet(animated: Bool) {
        guard let host = sheet else { return }
        sheet = nil
        let finish = { [weak self] in
            host.willMove(toParent: nil)
            host.view.removeFromSuperview()
            host.removeFromParent()
            (self?.navigation.viewControllers.first as? ThreadViewController)?.setCovered(false)
            self?.navigation.view.accessibilityElementsHidden = false
            AccessibilityFocus.moveTo(self?.sheetOpener)
            self?.sheetOpener = nil
        }
        if animated { host.animateOut(completion: finish) } else { finish() }
    }

    /// Top level views replace the trail with a quick cross fade (the
    /// header stays where it is).
    private func replaceRoot(_ controller: UIViewController) {
        let transition = CATransition()
        transition.duration = UIAccessibility.isReduceMotionEnabled ? 0 : 0.18
        transition.type = .fade
        navigation.view.layer.add(transition, forKey: kCATransition)
        navigation.setViewControllers([controller], animated: false)
    }

    func back() {
        if navigation.viewControllers.count > 1 {
            navigation.popViewController(animated: true)
        } else if !(navigation.topViewController is StartScreen) {
            // An empty trail: collection and article go to the help, the rest home.
            show(.start, animated: true)
        }
    }

    func back(from screen: UIViewController) {
        guard let sheet, screen.navigationController === sheet.navigation else {
            back()
            return
        }
        if sheet.navigation.viewControllers.count > 1 {
            let opener = (sheet.navigation.topViewController as? MessengerScreen)?.accessibilityOpener
            sheet.navigation.popViewController(animated: false)
            // Focus goes back to the row in the screen below that opened
            // the one that left.
            if let opener, let below = sheet.navigation.topViewController?.view, opener.isDescendant(of: below) {
                AccessibilityFocus.moveTo(opener)
            } else {
                focusSheetTitle()
            }
        } else if screen is CollectionViewController || screen is ArticleViewController {
            // An empty trail: a collection and an article go to the help (design 3.1).
            sheet.navigation.setViewControllers([context.design.makeHelpScreen(context, focusSearch: false)], animated: false)
            focusSheetTitle()
        } else {
            closeSheet(animated: true)
        }
    }

    func close(from screen: UIViewController) {
        if let sheet, screen.navigationController === sheet.navigation {
            closeSheet(animated: true)
        } else {
            close()
        }
    }

    func close() {
        dismiss(animated: true)
    }

    func startConversation(draft: String?, article: HelpArticleRef?) {
        startConversation(draft: draft, article: article, animated: true)
    }

    private func startConversation(draft: String?, article: HelpArticleRef? = nil, animated: Bool, markNew: Bool = true) {
        closeSheet(animated: false)
        let session = context.session
        let thread = context.thread
        let continuous = context.config?.continuousChat ?? false
        let empty = thread.conversationId == nil && !thread.messages.contains { $0.role == .visitor } && thread.pending.isEmpty
        // A new conversation starts next to the others. An empty thread is
        // entered as it is, only marked new, so a late restore never pulls
        // the visitor back into the open one.
        if !continuous && (markNew || !empty) {
            session.startNewConversation()
        }
        let key = DraftStore.key(widgetToken: session.widgetToken, conversationId: continuous ? context.thread.conversationId : nil)
        if let draft, !draft.isEmpty {
            DraftStore.save(draft, for: key)
        }
        // The article of the ask waits above the field; a new conversation
        // started elsewhere takes an earlier one off.
        ThreadMemory.setArticle(article, for: key)
        if context.thread.gate != .none {
            if style.sheets { pushThread(animated: false) }
            navigation.pushViewController(GateViewController(context: context), animated: animated)
        } else {
            pushThread(animated: animated)
        }
    }

    func openConversation(id: String) {
        openConversation(id: id, animated: true)
    }

    private func openConversation(id: String, animated: Bool) {
        closeSheet(animated: false)
        context.session.openConversation(id: id)
        pushThread(animated: animated)
    }

    private func pushThread(animated: Bool) {
        // Direkt: the chat is the start screen; it shows the session's thread anew.
        if style.sheets, let root = navigation.viewControllers.first as? ThreadViewController {
            if navigation.viewControllers.count > 1 { navigation.popToRootViewController(animated: animated) }
            if root.isViewLoaded { root.reload() }
            return
        }
        if let top = navigation.topViewController as? ThreadViewController, top.isViewLoaded {
            top.reload()
            return
        }
        navigation.pushViewController(ThreadViewController(context: context), animated: animated)
    }

    func finishGate() {
        var stack = navigation.viewControllers
        if let index = stack.lastIndex(where: { $0 is GateViewController }) {
            if index > 0, stack[index - 1] is ThreadViewController {
                // The gate came up over the thread: back to it.
                navigation.popToViewController(stack[index - 1], animated: true)
                return
            }
            stack[index] = ThreadViewController(context: context)
            navigation.setViewControllers(stack, animated: true)
        }
    }

    /// Every link of the messenger (bubbles, link, tracking and help cards,
    /// articles): web links in the in app browser, mail and phone by the
    /// system, any other scheme (`file:`, an app's deep link) not at all.
    func open(_ url: URL) {
        switch ArticleLinks.route(url, helpCenterBaseUrl: nil) {
        case .web, .article:
            let safari = SFSafariViewController(url: url)
            safari.preferredControlTintColor = context.theme.brandText
            safari.modalPresentationStyle = .pageSheet
            present(safari, animated: true)
        case .system:
            openExternally(url, from: view)
        case .ignore:
            Log.debug("a link with the scheme \(url.scheme ?? "none") is not opened")
        }
    }

    func present(_ controller: UIViewController) {
        (presentedViewController ?? self).present(controller, animated: true)
    }

    // MARK: - Swipe back

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        navigation.viewControllers.count > 1
    }

    func navigationController(_ navigationController: UINavigationController, didShow viewController: UIViewController, animated: Bool) {
        UIAccessibility.post(notification: .screenChanged, argument: nil)
    }
}

/// The start page of a design (back on it closes nothing and goes nowhere).
@MainActor
protocol StartScreen: UIViewController {}

/// Opens a non web link (mail, phone) with the system, through the scene
/// the view is on.
@MainActor
func openExternally(_ url: URL, from view: UIView?) {
    view?.window?.windowScene?.open(url, options: nil, completionHandler: nil)
}
#endif
